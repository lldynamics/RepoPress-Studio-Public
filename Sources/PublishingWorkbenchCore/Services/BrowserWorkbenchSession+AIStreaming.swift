import Foundation
import PublishingAICore
import PublishingDomainContracts
import PublishingKnowledgeCore

extension BrowserWorkbenchSession {
  func streamAIChat(
    request: AIPublishingChatRequest,
    config: AIProviderConfig,
    apiKey: String?,
    draft: ArticleDraft,
    selectedText: String?,
    selectionRange: NSRange? = nil,
    streamID: String,
    store: WorkbenchStore
  ) async throws -> [String: Any] {
    let assistant = store.aiStore.aiPublishingAssistantService
    return try await executeStreamAIChat(
      startStream: {
        try await assistant.streamReply(to: request, config: config, apiKey: apiKey)
      },
      fallbackReply: {
        try await assistant.reply(to: request, config: config, apiKey: apiKey)
      },
      finalizeReply: { message in
        assistant.preparingProtectedEdit(in: message, request: request)
      },
      config: config,
      draft: draft,
      selectedText: selectedText,
      selectionRange: selectionRange,
      streamID: streamID,
      store: store
    )
  }

  func streamAIChat(
    request: AIChatRequest,
    config: AIProviderConfig,
    apiKey: String?,
    selectedText: String?,
    streamID: String,
    store: WorkbenchStore
  ) async throws -> [String: Any] {
    let assistant = store.aiStore.aiPublishingAssistantService
    return try await executeStreamAIChat(
      startStream: {
        try await assistant.streamReply(to: request, config: config, apiKey: apiKey)
      },
      fallbackReply: {
        try await assistant.reply(to: request, config: config, apiKey: apiKey)
      },
      finalizeReply: { $0 },
      config: config,
      draft: nil,
      selectedText: selectedText,
      selectionRange: nil,
      streamID: streamID,
      store: store
    )
  }

  private func executeStreamAIChat(
    startStream: () async throws -> AIPublishingChatReplyStream,
    fallbackReply: () async throws -> AIPublishingChatMessage,
    finalizeReply: (AIPublishingChatMessage) -> AIPublishingChatMessage,
    config: AIProviderConfig,
    draft: ArticleDraft?,
    selectedText: String?,
    selectionRange: NSRange?,
    streamID: String,
    store: WorkbenchStore
  ) async throws -> [String: Any] {
    var accumulated = ""
    var pendingDelta = ""
    let clock = ContinuousClock()
    let throttleInterval = Duration.milliseconds(35)
    var nextEmitAt = clock.now
    var isTruncated = false
    var tokenUsage: AIChatTokenUsage?

    func flushPendingDelta() {
      guard !pendingDelta.isEmpty else { return }
      emitEvent?(
        "ai-stream",
        [
          "streamID": streamID,
          "kind": "delta",
          "delta": pendingDelta,
        ])
      pendingDelta = ""
    }

    do {
      let replyStream = try await startStream()
      for try await update in replyStream.updates {
        try Task.checkCancellation()
        if !update.contentDelta.isEmpty {
          pendingDelta += update.contentDelta
          accumulated += update.contentDelta
        }
        if let usage = update.tokenUsage {
          tokenUsage = usage
        }
        if update.isTruncated {
          isTruncated = true
        }
        if !pendingDelta.isEmpty && (update.isFinished || clock.now >= nextEmitAt) {
          flushPendingDelta()
          nextEmitAt = clock.now.advanced(by: throttleInterval)
        }
      }
      flushPendingDelta()
      let finalContent = accumulated.trimmedForPublishing
      guard !finalContent.isEmpty else {
        throw isTruncated
          ? AIChatCompletionClientError.outputLimitReachedBeforeContent
          : AIChatCompletionClientError.emptyContent
      }
      var reply = replyStream.initialMessage
      reply.content = finalContent
      reply.tokenUsage = tokenUsage
      reply.isTruncated = isTruncated
      reply.allowsDraftAppend = !isTruncated
      reply = finalizeReply(reply)
      try requireActiveSite(store)
      var response = chatResponsePayload(
        reply: reply,
        provider: config.normalizedDisplayName,
        draft: draft,
        selectedText: selectedText,
        selectionRange: selectionRange
      )
      var doneEvent = response
      doneEvent["streamID"] = streamID
      doneEvent["kind"] = "done"
      emitEvent?("ai-stream", doneEvent)
      response["streamID"] = streamID
      response["streamed"] = true
      return response
    } catch let error as AIChatCompletionClientError
      where error == .streamingUnsupported && accumulated.isEmpty
    {
      let reply: AIPublishingChatMessage
      do {
        reply = try await fallbackReply()
      } catch {
        let mapped = mapAIError(error)
        emitEvent?(
          "ai-stream",
          [
            "streamID": streamID,
            "kind": "error",
            "message": mapped.message,
            "content": "",
          ])
        throw mapped
      }
      try requireActiveSite(store)
      var response = chatResponsePayload(
        reply: reply,
        provider: config.normalizedDisplayName,
        draft: draft,
        selectedText: selectedText,
        selectionRange: selectionRange
      )
      var doneEvent = response
      doneEvent["streamID"] = streamID
      doneEvent["kind"] = "done"
      doneEvent["fallback"] = true
      emitEvent?("ai-stream", doneEvent)
      response["streamID"] = streamID
      response["streamed"] = false
      return response
    } catch {
      let mapped = mapAIError(error)
      emitEvent?(
        "ai-stream",
        [
          "streamID": streamID,
          "kind": "error",
          "message": mapped.message,
          "content": accumulated,
        ])
      throw mapped
    }
  }

  func handleAIBudget(payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    let profile = store.activeProfile
    let privacy = AIOutboundPayloadPrivacyService()
    var config = privacy.sanitizedProviderConfig(store.aiProviderConfig(for: profile))
    var gradeName = AIChatModelGrade.standard.rawValue
    if let rawGrade = payload["grade"], !(rawGrade is NSNull) {
      guard let raw = rawGrade as? String,
        let grade = AIChatModelGrade(rawValue: raw), grade != .custom
      else { throw Self.invalid }
      gradeName = grade.rawValue
      config.model = AIChatModelCatalog.model(
        for: grade, config: config, currentModel: config.normalizedModel)
    }

    let bodyOverride = payload["bodyMarkdown"] as? String ?? payload["body"] as? String
    if let bodyOverride { try checkBodySize(bodyOverride) }
    _ = try parseKnowledgePolicy(payload["knowledgePolicy"])
    let selectedText = (payload["selectedText"] as? String)?.trimmedForPublishing.nilIfEmpty
    let prompt =
      (payload["prompt"] as? String ?? payload["message"] as? String)?
      .trimmedForPublishing.nilIfEmpty
    let historyMessages = parseHistoryMessages(payload["messages"])

    var bodyText = bodyOverride ?? ""
    let rawDraftID = payload["draftID"] as? String ?? payload["id"] as? String
    if let rawDraftID, !rawDraftID.isEmpty {
      guard let draftID = UUID(uuidString: rawDraftID) else { throw Self.invalid }
      let draft = try currentDraft(draftID, store: store, includeLocal: allowsLocalDraft(payload))
      if bodyOverride == nil {
        bodyText = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
      }
    }

    let apiKey: String?
    do {
      apiKey = try store.aiStore.aiChatAvailableAPIKey(for: profile)
    } catch {
      apiKey = nil
    }

    let assistant = store.aiStore.aiPublishingAssistantService
    let modelBudget = await assistant.client.cachedModelBudgetSnapshot(for: config, apiKey: apiKey)
    try requireActiveSite(store)

    let requestBudget = assistant.client.requestTokenBudget(for: config, modelBudget: modelBudget)
    let promptBudget = AIPublishingPromptBudget(
      client: assistant.client,
      config: config,
      purpose: .interactiveChat,
      modelBudget: modelBudget
    )

    var countedMessages: [AIChatMessage] = []
    if !bodyText.isEmpty {
      countedMessages.append(AIChatMessage(role: "system", content: bodyText))
    }
    if let selectedText {
      countedMessages.append(AIChatMessage(role: "system", content: selectedText))
    }
    countedMessages.append(
      contentsOf: historyMessages.map {
        AIChatMessage(role: $0.role.rawValue, content: $0.content)
      })
    if let prompt {
      countedMessages.append(AIChatMessage(role: "user", content: prompt))
    }

    let characterCount =
      bodyText.count
      + (selectedText?.count ?? 0)
      + (prompt?.count ?? 0)
      + historyMessages.reduce(0) { $0 + $1.content.count }
    let estimatedTokens = requestBudget.tokenCount(of: countedMessages)
    let maxContextTokens = max(1, promptBudget.promptTokenLimit)
    let rawRatio = Double(estimatedTokens) / Double(maxContextTokens)
    let usageRatio = (rawRatio * 10_000).rounded() / 10_000

    return [
      "model": config.normalizedModel,
      "grade": gradeName,
      "characterCount": characterCount,
      "estimatedTokens": estimatedTokens,
      "maxContextTokens": maxContextTokens,
      "usageRatio": usageRatio,
      "warning": rawRatio >= 0.8,
    ]
  }

  func handleAITemplates(payload: [String: Any], store _: WorkbenchStore) throws -> [String: Any] {
    var scope: AIPublishingPromptLibraryScope = .all
    if let rawScope = payload["scope"], !(rawScope is NSNull) {
      guard let raw = rawScope as? String,
        let parsed = AIPublishingPromptLibraryScope(rawValue: raw)
      else { throw Self.invalid }
      scope = parsed
    }

    var query = ""
    if let rawQuery = payload["query"], !(rawQuery is NSNull) {
      guard let text = rawQuery as? String, text.utf8.count <= 512 else { throw Self.invalid }
      query = text.trimmedForPublishing
    }

    let snapshot = AIPublishingPromptLibraryService.snapshot(
      selectedScope: scope,
      searchText: query
    )

    let promptSections: [[String: Any]] = snapshot.promptSections.map { section in
      [
        "id": section.group.id,
        "title": section.group.displayName,
        "detail": section.group.detail,
        "prompts": section.prompts.map { prompt -> [String: Any] in
          let summary =
            prompt.prompt.count > 72
            ? String(prompt.prompt.prefix(72)) + "…"
            : prompt.prompt
          return [
            "id": prompt.id,
            "title": prompt.displayName,
            "summary": summary,
            "promptText": prompt.prompt,
            "actionKind": "",
          ]
        },
      ]
    }

    let spotlightActions: [[String: Any]] = snapshot.spotlightActionSections.flatMap { section in
      section.actions.map { action -> [String: Any] in
        [
          "id": action.id,
          "title": action.displayName,
          "summary": action.promptLibraryDescription,
          "promptText": action.promptLibraryDescription,
          "actionKind": action.rawValue,
          "group": section.group.id,
          "groupTitle": section.group.displayName,
        ]
      }
    }

    return [
      "scope": scope.rawValue,
      "query": query,
      "promptSections": promptSections,
      "spotlightActions": spotlightActions,
    ]
  }
}
