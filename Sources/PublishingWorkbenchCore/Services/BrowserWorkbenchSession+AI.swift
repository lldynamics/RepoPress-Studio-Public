import Foundation
import PublishingAICore
import PublishingDomainContracts
import PublishingKnowledgeCore

extension BrowserWorkbenchSession {
  func handleAI(path: String, payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    switch path {
    case "/api/ai/status":
      return aiStatusResponse(store: store)
    case "/api/ai/history":
      let draft = try currentDraft(
        id(payload), store: store, includeLocal: allowsLocalDraft(payload))
      guard optionalBoolean(payload["confirmed"]) == true else { throw Self.invalid }
      // The browser can submit history as plain text without its provenance.
      // Re-evaluate eligibility after the Mac permission prompt as well.
      func shareableHistory() -> [AIConversation] {
        store.aiStore.aiChatConversations(for: draft.id).filter {
          !store.aiStore.requiresLocalHistory($0)
        }
      }
      guard !shareableHistory().isEmpty else { return ["items": []] }
      guard await authorizeSiteAction("允许此浏览器读取文章的 AI 对话？", draft.title) else {
        throw BrowserWorkbenchFailure(status: 403, message: "Mac 未允许读取对话。")
      }
      try requireActiveSite(store)
      try requireEnabled("writing")
      _ = try currentDraft(draft.id, store: store, includeLocal: allowsLocalDraft(payload))
      return [
        "items": shareableHistory().prefix(8).map { chat in
          [
            "id": chat.id.uuidString, "title": chat.title ?? draft.title,
            "messages": chat.messages.suffix(20).map {
              ["role": $0.role.rawValue, "content": String($0.content.prefix(4000))]
            },
          ] as [String: Any]
        }
      ]
    case "/api/ai/chat":
      return try await handleAIChat(payload: payload, store: store)
    case "/api/ai/action":
      return try await handleAIAction(payload: payload, store: store)
    case "/api/ai/budget":
      return try await handleAIBudget(payload: payload, store: store)
    case "/api/ai/templates":
      return try handleAITemplates(payload: payload, store: store)
    default:
      throw BrowserWorkbenchFailure(status: 404, message: "没有这项 AI 工作区操作。")
    }
  }

  private func aiStatusResponse(store: WorkbenchStore) -> [String: Any] {
    let profile = store.activeProfile
    let config = store.aiProviderConfig(for: profile)
    let consent = store.aiStore.aiDataSharingConsentPresentation(for: config)
    let connection = store.activeAIConnectionProfile
    let keyAvailability = store.aiStore.chatKeyAvailability(forConnectionProfileID: connection.id)
    let hasKey = !config.requiresAPIKey || keyAvailability.hasToken
    let configured = !config.isRetiredAccountConnection && !config.normalizedModel.isEmpty && hasKey
    let enabled = configured && consent.isGranted
    return [
      "configured": configured,
      "enabled": enabled,
      "consentGranted": consent.isGranted,
      "requiresConsent": consent.requiresConsent,
      "hasDestinationGrant": consent.hasDestinationGrant,
      "isRemoteAIEnabled": consent.isRemoteAIEnabled,
      "destinationState": consentStateName(consent.destinationState),
      "provider": config.normalizedDisplayName,
      "model": config.normalizedModel,
      "isLocal": config.isLocalEndpoint,
      "requiresAPIKey": config.requiresAPIKey,
      "hasAPIKey": keyAvailability.hasToken,
      "busy": store.isAIChatRunning || store.isAIActionRunning,
      "chatRunning": store.isAIChatRunning,
      "actionRunning": store.isAIActionRunning,
      "message": store.aiActionMessage ?? store.aiChatMessage ?? "",
    ]
  }

  private func handleAIChat(payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    guard
      let prompt = (payload["prompt"] as? String ?? payload["message"] as? String)?
        .trimmedForPublishing.nilIfEmpty,
      prompt.utf8.count <= 32_768
    else { throw Self.invalid }
    let streamFlag = optionalBoolean(payload["stream"])
    if payload["stream"] != nil && streamFlag == nil { throw Self.invalid }
    let stream = streamFlag == true
    if let rawStreamID = payload["streamID"], !(rawStreamID is NSNull) {
      guard let candidate = rawStreamID as? String, candidate.utf8.count <= 128 else {
        throw Self.invalid
      }
    }
    let streamID =
      (payload["streamID"] as? String)?.trimmedForPublishing.nilIfEmpty ?? UUID().uuidString

    let profile = store.activeProfile
    let privacy = AIOutboundPayloadPrivacyService()
    var config = privacy.sanitizedProviderConfig(store.aiProviderConfig(for: profile))
    if let raw = payload["grade"] as? String {
      guard let grade = AIChatModelGrade(rawValue: raw), grade != .custom else {
        throw Self.invalid
      }
      config.model = AIChatModelCatalog.model(
        for: grade, config: config, currentModel: config.normalizedModel)
    }
    let apiKey = try authorizedAIKey(profile: profile, store: store)

    var historyMessages = parseHistoryMessages(payload["messages"])
    let rawSelectedText = payload["selectedText"] as? String
    let selectedText = rawSelectedText?.trimmedForPublishing.nilIfEmpty
    let selectionBounds = try parseSelectionBounds(payload)
    let bodyOverride = payload["bodyMarkdown"] as? String ?? payload["body"] as? String
    if let bodyOverride { try checkBodySize(bodyOverride) }
    let knowledgePolicy = try parseKnowledgePolicy(payload["knowledgePolicy"])
    if knowledgePolicy != .off { try requireEnabled("library") }

    let rawDraftID = payload["draftID"] as? String ?? payload["id"] as? String
    if let rawDraftID, !rawDraftID.isEmpty {
      guard let draftID = UUID(uuidString: rawDraftID) else { throw Self.invalid }
      let allowLocal = allowsLocalDraft(payload)
      var draft = try currentDraft(draftID, store: store, includeLocal: allowLocal)
      guard !draft.isPrivate || config.isLocalEndpoint else {
        throw BrowserWorkbenchFailure(
          status: 403,
          message: PrivateRemoteAIError.privateDraftRequiresLocalModel.localizedDescription)
      }
      draft.bodyMarkdown = bodyOverride ?? store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
      let selectionRange = resolvedSelectionRange(
        rawSelectedText: rawSelectedText,
        trimmedSelectedText: selectedText,
        bounds: selectionBounds,
        in: draft.bodyMarkdown
      )
      let selection = makeSelection(
        selectedText: selectedText, range: selectionRange, in: draft)
      let explicitPrompt =
        selection == nil
        ? selectedText.map { "用户当前选中的文本：\n\(String($0.prefix(4_000)))" }
        : nil
      let knowledgeContext = await resolvedBrowserKnowledgeContext(
        policy: knowledgePolicy,
        query: [
          prompt,
          draft.title.trimmedForPublishing.nilIfEmpty,
          draft.summary.trimmedForPublishing.nilIfEmpty,
          selectedText.map { String($0.prefix(1_500)) },
          String(draft.bodyMarkdown.prefix(1_500)).trimmedForPublishing.nilIfEmpty,
        ].compactMap { $0 }.joined(separator: "\n"),
        skipAutomatic: AIPublishingAssistantService.isProtectedChatEdit(latestUserText: prompt),
        privacy: privacy,
        store: store
      )
      historyMessages.append(
        AIPublishingChatMessage(role: .user, content: prompt, contextMode: .site))
      let request = AIPublishingChatRequest(
        draft: draft,
        profile: profile,
        messages: historyMessages,
        contextMode: .site,
        knowledgePolicy: knowledgePolicy,
        knowledgeContext: knowledgeContext,
        editorSelection: selection,
        explicitContextPrompt: explicitPrompt
      )
      if stream {
        return try await streamAIChat(
          request: request,
          config: config,
          apiKey: apiKey,
          draft: draft,
          selectedText: selectedText,
          selectionRange: selectionRange,
          streamID: streamID,
          store: store
        )
      }
      let reply: AIPublishingChatMessage
      do {
        reply = try await store.aiStore.aiPublishingAssistantService.reply(
          to: request, config: config, apiKey: apiKey)
      } catch {
        throw mapAIError(error)
      }
      try requireActiveSite(store)
      return chatResponsePayload(
        reply: reply,
        provider: config.normalizedDisplayName,
        draft: draft,
        selectedText: selectedText,
        selectionRange: selectionRange
      )
    }

    var contextSections: [String] = []
    if let bodyOverride, !bodyOverride.trimmedForPublishing.isEmpty {
      contextSections.append("当前编辑正文：\n\(String(bodyOverride.prefix(12_000)))")
    }
    if let selectedText {
      contextSections.append("当前选中文本：\n\(String(selectedText.prefix(4_000)))")
    }
    let explicitPrompt = contextSections.isEmpty ? nil : contextSections.joined(separator: "\n\n")
    let knowledgeContext = await resolvedBrowserKnowledgeContext(
      policy: knowledgePolicy,
      query: prompt,
      skipAutomatic: false,
      privacy: privacy,
      store: store
    )
    historyMessages.append(
      AIPublishingChatMessage(role: .user, content: prompt, contextMode: .general))
    let generalRequest = AIChatRequest(
      messages: historyMessages,
      context: .general(
        knowledgePolicy: knowledgePolicy,
        explicitContextPrompt: explicitPrompt,
        knowledgeContext: knowledgeContext
      )
    )
    if stream {
      return try await streamAIChat(
        request: generalRequest,
        config: config,
        apiKey: apiKey,
        selectedText: selectedText,
        streamID: streamID,
        store: store
      )
    }
    let reply: AIPublishingChatMessage
    do {
      reply = try await store.aiStore.aiPublishingAssistantService.reply(
        to: generalRequest, config: config, apiKey: apiKey)
    } catch {
      throw mapAIError(error)
    }
    try requireActiveSite(store)
    return chatResponsePayload(
      reply: reply,
      provider: config.normalizedDisplayName,
      draft: nil,
      selectedText: selectedText
    )
  }

  private func handleAIAction(payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    guard let rawAction = (payload["action"] as? String)?.trimmedForPublishing.nilIfEmpty else {
      throw Self.invalid
    }
    let profile = store.activeProfile
    let privacy = AIOutboundPayloadPrivacyService()
    let config = privacy.sanitizedProviderConfig(store.aiProviderConfig(for: profile))
    let apiKey = try authorizedAIKey(profile: profile, store: store)

    let rawSelectedText = payload["selectedText"] as? String
    let selectedText = rawSelectedText?.trimmedForPublishing.nilIfEmpty
    let selectionBounds = try parseSelectionBounds(payload)
    guard let actionKind = resolvedActionKind(for: rawAction, hasSelection: selectedText != nil)
    else {
      throw Self.invalid
    }
    let bodyOverride = payload["bodyMarkdown"] as? String ?? payload["body"] as? String
    if let bodyOverride { try checkBodySize(bodyOverride) }

    var draft: ArticleDraft
    let rawDraftID = payload["draftID"] as? String ?? payload["id"] as? String
    if let rawDraftID, !rawDraftID.isEmpty {
      guard let draftID = UUID(uuidString: rawDraftID) else { throw Self.invalid }
      let loaded = try currentDraft(draftID, store: store, includeLocal: allowsLocalDraft(payload))
      guard !loaded.isPrivate || config.isLocalEndpoint else {
        throw BrowserWorkbenchFailure(
          status: 403,
          message: PrivateRemoteAIError.privateDraftRequiresLocalModel.localizedDescription)
      }
      draft = loaded
      draft.bodyMarkdown = bodyOverride ?? store.draftBodyEditorBuffer(for: loaded.id).bodyMarkdown
    } else if let bodyOverride {
      draft = ArticleDraft.empty(profile: profile)
      draft.bodyMarkdown = bodyOverride
    } else {
      throw Self.invalid
    }
    if let title = (payload["title"] as? String)?.trimmedForPublishing.nilIfEmpty {
      guard title.utf8.count <= 2048 else { throw Self.invalid }
      draft.title = title
    }

    let selectionRange = resolvedSelectionRange(
      rawSelectedText: rawSelectedText,
      trimmedSelectedText: selectedText,
      bounds: selectionBounds,
      in: draft.bodyMarkdown
    )
    let request = AIPublishingActionRequest(
      kind: actionKind,
      draft: draft,
      profile: profile,
      selectedText: selectedText
    )
    let result: AIPublishingActionResult
    do {
      result = try await store.aiStore.aiPublishingAssistantService.perform(
        request, config: config, apiKey: apiKey)
    } catch {
      throw mapAIError(error)
    }
    try requireActiveSite(store)
    return actionResponsePayload(
      rawAction: rawAction,
      actionKind: actionKind,
      result: result,
      draft: draft,
      selectedText: selectedText,
      selectionRange: selectionRange
    )
  }

  private func authorizedAIKey(profile: SiteProfile, store: WorkbenchStore) throws -> String? {
    do {
      return try store.aiStore.aiChatAvailableAPIKey(for: profile)
    } catch {
      throw mapAIError(error)
    }
  }

  func parseHistoryMessages(_ raw: Any?) -> [AIPublishingChatMessage] {
    guard let items = raw as? [[String: Any]] else { return [] }
    return items.suffix(10).compactMap { item in
      guard let roleRaw = item["role"] as? String,
        let content = (item["content"] as? String)?.trimmedForPublishing.nilIfEmpty
      else { return nil }
      let role: AIPublishingChatRole = roleRaw == "assistant" ? .assistant : .user
      return AIPublishingChatMessage(role: role, content: String(content.prefix(8_000)))
    }
  }

  private func parseSelectionBounds(_ payload: [String: Any]) throws -> (start: Int, end: Int)? {
    let hasStart = payload["selectionStart"] != nil && !(payload["selectionStart"] is NSNull)
    let hasEnd = payload["selectionEnd"] != nil && !(payload["selectionEnd"] is NSNull)
    guard hasStart || hasEnd else { return nil }
    guard hasStart, hasEnd,
      let start = payload["selectionStart"] as? Int,
      let end = payload["selectionEnd"] as? Int,
      start >= 0, start < end
    else { throw Self.invalid }
    return (start, end)
  }

  private func resolvedSelectionRange(
    rawSelectedText: String?,
    trimmedSelectedText: String?,
    bounds: (start: Int, end: Int)?,
    in body: String
  ) -> NSRange? {
    guard let trimmedSelectedText else { return nil }
    let nsBody = body as NSString
    if let bounds {
      let candidate = NSRange(location: bounds.start, length: bounds.end - bounds.start)
      guard NSMaxRange(candidate) <= nsBody.length else { return nil }
      let slice = nsBody.substring(with: candidate)
      if slice == rawSelectedText || slice.trimmedForPublishing == trimmedSelectedText {
        return candidate
      }
      return nil
    }
    let first = nsBody.range(of: trimmedSelectedText)
    guard first.location != NSNotFound else { return nil }
    let last = nsBody.range(of: trimmedSelectedText, options: .backwards)
    guard first == last else { return nil }
    return first
  }

  private func makeSelection(
    selectedText: String?, range: NSRange?, in draft: ArticleDraft
  ) -> ActiveEditorSelection? {
    guard let selectedText, let range else { return nil }
    let nsBody = draft.bodyMarkdown as NSString
    return ActiveEditorSelection(
      draftID: draft.id, range: range, selectedText: selectedText, bodyUTF16Count: nsBody.length)
  }

  private func resolvedActionKind(for rawAction: String, hasSelection: Bool)
    -> AIPublishingActionKind?
  {
    switch rawAction.lowercased() {
    case "summarize", "summary":
      return hasSelection ? .summarizeSelection : .suggestSummary
    case "proofread":
      return hasSelection ? .fixSelectionGrammar : .reviewReaderClarity
    case "seo":
      return .reviewSEOReadability
    case "tags":
      return .suggestTags
    case "title":
      return .suggestTitles
    case "slug":
      return .suggestSlug
    case "metadata":
      return .titleSummaryTags
    case "polish":
      return hasSelection ? .polishSelection : .reorganizeStructure
    case "outline":
      return .suggestArticleOutline
    case "continue":
      return hasSelection ? .continueAfterSelection : .continueArticle
    case "condense":
      return .condenseSelection
    case "readiness", "preflight":
      return .publishingReadiness
    case "privacy":
      return .privacyReview
    case "translate_zh", "translate-zh":
      return .translateSelectionToChinese
    case "translate_en", "translate-en":
      return .translateSelectionToEnglish
    default:
      return AIPublishingActionKind(rawValue: rawAction)
    }
  }

  func chatResponsePayload(
    reply: AIPublishingChatMessage,
    provider: String,
    draft: ArticleDraft?,
    selectedText: String?,
    selectionRange: NSRange? = nil
  ) -> [String: Any] {
    var payload: [String: Any] = [
      "reply": reply.content,
      "content": reply.content,
      "provider": provider,
      "model": reply.model ?? "",
      "isTruncated": reply.isTruncated,
    ]
    let parsed = AIPublishingMetadataSuggestionParser.parse(reply.content)
    if let title = parsed.titles.first { payload["proposedTitle"] = title }
    if let summary = parsed.summary { payload["proposedSummary"] = summary }
    if !parsed.tags.isEmpty { payload["proposedTags"] = parsed.tags }
    if let draft, let edit = reply.structuredEditPayload {
      do {
        let review = AIStructuredEditReviewService.acceptingAll(
          in: AIStructuredEditReviewService.initialReview(for: edit.document))
        let applied = try AIStructuredEditReviewService.apply(review, to: draft.bodyMarkdown)
        payload["proposedBodyMarkdown"] = applied.finalBody
        payload["summaryNote"] = "已生成 \(edit.document.changes.count) 处结构化修改建议"
      } catch {
        // Ignore stale structured edits when draft body drifted.
      }
    } else if let draft, selectedText != nil, !reply.isTruncated, let selectionRange {
      payload["proposedBodyMarkdown"] = (draft.bodyMarkdown as NSString).replacingCharacters(
        in: selectionRange, with: reply.content)
      payload["summaryNote"] = "基于选中文本生成了替换建议"
    }
    if !reply.knowledgeCitations.isEmpty {
      payload["citations"] = reply.knowledgeCitations.map { citation -> [String: Any] in
        var item: [String: Any] = [
          "id": citation.id,
          "documentID": citation.documentID.uuidString,
          "title": citation.title,
          "locator": citation.locator ?? "",
          "excerpt": String(citation.excerpt.prefix(320)),
        ]
        if let publicURL = citation.publicSourceURL {
          item["sourceURL"] = publicURL.absoluteString
        }
        return item
      }
    }
    return payload
  }

  func parseKnowledgePolicy(_ rawValue: Any?) throws -> KnowledgeRetrievalPolicy {
    guard let rawValue, !(rawValue is NSNull) else { return .off }
    guard let text = rawValue as? String else { throw Self.invalid }
    switch text.trimmedForPublishing {
    case "", "off": return .off
    case "auto", "automatic": return .automatic
    case "pinnedOnly", "core": return .pinnedOnly
    default: throw Self.invalid
    }
  }

  private func resolvedBrowserKnowledgeContext(
    policy: KnowledgeRetrievalPolicy,
    query: String,
    skipAutomatic: Bool,
    privacy: AIOutboundPayloadPrivacyService,
    store: WorkbenchStore
  ) async -> KnowledgeContextSnapshot? {
    guard policy != .off, !skipAutomatic else { return nil }
    let trimmed = query.trimmedForPublishing
    guard !trimmed.isEmpty else { return nil }
    let raw = await store.knowledge.context(query: trimmed, policy: policy)
    return privacy.sanitizedKnowledgeContext(raw)
  }

  private func actionResponsePayload(
    rawAction: String,
    actionKind: AIPublishingActionKind,
    result: AIPublishingActionResult,
    draft: ArticleDraft,
    selectedText: String?,
    selectionRange: NSRange?
  ) -> [String: Any] {
    var payload: [String: Any] = [
      "action": rawAction,
      "actionKind": actionKind.rawValue,
      "title": actionKind.displayName,
      "content": result.content,
      "reply": result.content,
      "provider": result.providerName,
      "model": result.model,
      "isTruncated": result.isTruncated,
    ]
    let suggestion =
      AIPublishingMetadataActionSuggestionFactory.suggestion(from: result)
      ?? {
        let parsed = AIPublishingMetadataSuggestionParser.parse(result.content)
        return parsed.hasSuggestions ? parsed : nil
      }()
    if let suggestion {
      if let title = suggestion.titles.first { payload["proposedTitle"] = title }
      if !suggestion.titles.isEmpty { payload["proposedTitles"] = suggestion.titles }
      if let slug = suggestion.slugs.first { payload["proposedSlug"] = slug }
      if let summary = suggestion.summary { payload["proposedSummary"] = summary }
      if !suggestion.tags.isEmpty { payload["proposedTags"] = suggestion.tags }
    }
    if !result.isTruncated {
      if selectedText != nil {
        if let selectionRange {
          payload["proposedBodyMarkdown"] = (draft.bodyMarkdown as NSString).replacingCharacters(
            in: selectionRange, with: result.content)
          payload["summaryNote"] = "可应用选区修改建议"
        }
      } else if actionKind.resultDestination == .bodyEdit {
        payload["proposedBodyMarkdown"] = result.content
        payload["summaryNote"] = actionKind.displayName
      }
    }
    return payload
  }

  private func consentStateName(_ state: AIDataSharingDestinationState) -> String {
    switch state {
    case .unconfigured: return "unconfigured"
    case .local: return "local"
    case .remote: return "remote"
    }
  }

  func mapAIError(_ error: Error) -> BrowserWorkbenchFailure {
    if let failure = error as? BrowserWorkbenchFailure { return failure }
    if let assistantError = error as? AIPublishingAssistantError {
      let status: Int
      switch assistantError {
      case .dataSharingConsentRequired: status = 403
      case .missingAPIKey: status = 409
      case .emptyChatMessage, .unsupportedImageAttachments: status = 400
      case .emptyMetadataSuggestion: status = 409
      }
      return BrowserWorkbenchFailure(status: status, message: assistantError.localizedDescription)
    }
    if error is PrivateRemoteAIError {
      return BrowserWorkbenchFailure(status: 403, message: error.localizedDescription)
    }
    return BrowserWorkbenchFailure(status: 409, message: error.localizedDescription)
  }
}
