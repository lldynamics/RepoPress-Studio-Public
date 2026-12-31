import Foundation

extension WorkbenchAIStore {
  @discardableResult
  public func sendAIChatMessage(
    _ text: String,
    draft: ArticleDraft? = nil,
    imageAttachments: [AIChatImageAttachment] = [],
    contextReferences: [AIContextReference] = [],
    ownerToken: UUID? = nil,
    expectedContextMode: AIPublishingChatContextMode? = nil,
    expectedDraftConversation: AIChatDraftConversationExpectation? = nil,
    originatingWindowID: UUID? = nil
  ) async -> AIPublishingChatMessage? {

    let trimmed = text.trimmedForPublishing
    guard !trimmed.isEmpty || !imageAttachments.isEmpty else {
      store.setAIChatMessage(CoreL10n.text("请先输入要发送给 AI 的内容。"))
      return nil
    }
    guard expectedContextMode == nil || expectedContextMode == aiChatContextMode else {
      store.setAIChatMessage(
        CoreL10n.text("AI 对话上下文已变化，本次未发送，请重试。")
      )
      return nil
    }
    if let expectedDraftConversation {
      let expectedConversation = expectedDraftConversation.conversation
      guard
        aiChatContextMode != .general,
        let candidateDraft = draft ?? store.selectedDraft,
        candidateDraft.id == expectedDraftConversation.draftID,
        expectedConversation?.draftID == candidateDraft.id
          || expectedConversation == nil,
        activeAIChatConversation(for: candidateDraft.id) == expectedConversation
      else {
        store.setAIChatMessage(
          CoreL10n.text("AI 对话上下文已变化，本次未发送，请重试。")
        )
        return nil
      }
    }
    if aiChatContextMode == .general {
      return await sendGeneralAIChatMessage(
        trimmed,
        imageAttachments: imageAttachments,
        contextReferences: contextReferences,
        ownerToken: ownerToken
      )
    }
    let selectedImageAttachments = Array(
      imageAttachments.prefix(AIPublishingChatImageAttachmentPresentation.maxSelectedImageCount)
    )
    guard
      selectedImageAttachments.allSatisfy({ attachment in
        AIPublishingChatImageAttachmentPresentation.isSupportedAttachment(
          mimeType: attachment.mimeType,
          byteSize: Int64(attachment.data.count)
        )
      })
    else {
      store.setAIChatMessage(
        CoreL10n.format(
          "图片附件仅支持 PNG、JPEG、GIF 或 WebP，且每张不能超过 %@。",
          AIPublishingChatImageAttachmentPresentation.attachmentSizeLimitText()
        )
      )
      return nil
    }
    guard let chatDraft = draft ?? store.selectedDraft else {
      store.setAIChatMessage(CoreL10n.text("请先选择一篇文章。"))
      return nil
    }
    let profile = store.profile(for: chatDraft)
    let privacyService = AIOutboundPayloadPrivacyService()
    let config = privacyService.sanitizedProviderConfig(
      store.aiProviderConfig(for: profile)
    )
    guard allowsChatHistory(activeAIChatConversation(for: chatDraft.id), config: config) else {
      return nil
    }
    guard
      !chatDraft.isPrivate || config.isLocalEndpoint,
      contextReferences.allSatisfy({
        permitsChatReference($0, localEndpoint: config.isLocalEndpoint)
      })
    else {
      store.setAIChatMessage(
        PrivateRemoteAIError.privateDraftRequiresLocalModel.localizedDescription)
      return nil
    }
    guard imageAttachments.isEmpty || config.supportsImageInput else {
      store.setAIChatMessage(
        CoreL10n.format(
          "%@ 当前接口不支持图片输入，请切换到支持视觉输入的模型。",
          config.normalizedDisplayName
        )
      )
      return nil
    }

    do {
      _ = try aiChatAvailableAPIKey(for: profile)
    } catch {
      store.setAIChatFailureMessage(CoreL10n.format("AI 讨论失败：%@", error.localizedDescription))
      return nil
    }
    guard
      let operationID = beginAIChatOperation(
        statusMessage: CoreL10n.text("AI 正在结合当前文章回复..."),
        ownerToken: ownerToken,
        target: articleAIChatOperationTarget(for: chatDraft.id)
      )
    else {
      return nil
    }

    prepareAIChat(for: chatDraft)

    let userMessage = AIPublishingChatMessage(
      role: .user,
      content: trimmed,
      contextMode: store.aiChatContextMode,
      imageAttachments: selectedImageAttachments,
      contextReferences: approvedAIChatContextReferences(
        contextReferences,
        for: chatDraft, localEndpoint: config.isLocalEndpoint
      )
    )
    var updatedMessages = aiChatMessages
    updatedMessages.append(userMessage)
    aiChatMessages = updatedMessages
    cacheCurrentAIChatSessionForAIStore()
    guard let conversationIdentity = aiChatConversationIdentity(for: chatDraft.id) else {
      finishAIChatOperation(operationID)
      store.setAIChatMessage(CoreL10n.text("无法保存当前 AI 对话，请重试。"))
      return nil
    }

    if config.isLocalEndpoint,
      chatDraft.isPrivate
        || userMessage.contextReferences.contains(where: {
          !permitsChatReference($0, localEndpoint: false)
        })
    {
      markChatHistoryLocal(conversationIdentity.conversationID)
    }
    return await runAIChatRequestTask(operationID: operationID) { [weak self] in
      guard let self else { return nil }
      return await self.generateAIChatReply(
        for: chatDraft,
        conversationIdentity: conversationIdentity,
        operationID: operationID,
        originatingWindowID: originatingWindowID
      )
    }
  }

  @discardableResult
  func generateAIChatReply(
    for chatDraft: ArticleDraft,
    conversationIdentity: AIChatConversationIdentity,
    operationID: UUID,
    originatingWindowID: UUID? = nil
  ) async -> AIPublishingChatMessage? {
    defer { finishAIChatOperation(operationID) }
    let profile = store.profile(for: chatDraft)
    let config = AIOutboundPayloadPrivacyService().sanitizedProviderConfig(
      store.aiProviderConfig(for: profile)
    )
    bindAIChatAuthorization(
      operationID: operationID, config: config, connectionID: profile.aiConnectionProfileID
    )
    do {
      // Preflight availability without retaining a credential across authorization.
      _ = try aiChatAvailableAPIKey(for: profile)
    } catch {
      store.setAIChatFailureMessage(CoreL10n.format("AI 讨论失败：%@", error.localizedDescription))
      return nil
    }
    // Refresh locally derived request context before preview. There must be no
    // await that can change request state after authorization is prepared.
    await store.refreshSiteMaintenanceSnapshot()

    // Writing chat uses the text transport; protected editing remains a fixed postprocessor.
    let writingRequest = await assembledAIChatRequest(
      for: chatDraft,
      conversationIdentity: conversationIdentity,
      privacyService: AIOutboundPayloadPrivacyService(),
      originatingWindowID: originatingWindowID
    )

    let attempt: AIAuthorizedPublishingChatAttempt
    do {
      attempt = try await aiChatRequest(
        for: chatDraft,
        conversationIdentity: conversationIdentity,
        transportConfig: config,
        initialRequest: writingRequest,
        originatingWindowID: originatingWindowID
      )
    } catch is CancellationError {
      store.setAIChatMessage("AI 回复已停止。")
      return nil
    } catch let error as AIOutboundPayloadConfirmationError where error == .drifted {
      discardUnsentAIChatUserMessage(for: conversationIdentity)
      store.setAIChatMessage(
        CoreL10n.text("AI 连接配置已变化，本次未发送；输入已保留，请重新确认后发送。")
      )
      return nil
    } catch {
      store.setAIChatFailureMessage(error.localizedDescription)
      return nil
    }
    do {
      try checkAIChatOperation(operationID)
    } catch {
      store.setAIChatMessage("AI 回复已停止。")
      return nil
    }
    do {
      // Re-check consent and read the current credential only after authorization.
      // The next call sends the exact automatically sanitized body; no fallback
      // or normalization is allowed to reuse this one-shot authorization.
      try await requireValidAIKnowledgeAuthorization(
        attempt.knowledgeAuthorizationBindings,
        policy: attempt.knowledgePolicy
      )
      // Knowledge authorization is bound to the approved payload and must be
      // checked before any later connection-state error can mask a revoked
      // explicit reference. Both checks remain before authorization consume
      // and before the transport boundary.
      // Knowledge validation above can suspend. Immediately before consuming
      // authorization, confirm that this is still the approved connection.
      try checkAIChatOperation(operationID)
      let token = try aiChatAvailableAPIKey(
        for: profile,
        matching: attempt.providerConfig,
        connectionProfileID: attempt.connectionProfileID
      )
      try checkAIChatOperation(operationID)
      try validateModelBudgetCredential(
        for: attempt.transport, connectionID: attempt.connectionProfileID, apiKey: token
      )
      try attempt.authorization.consume()
      switch attempt.transport.preparedRequest.mode {
      case .streaming:
        return try await generateStreamingAIChatReply(
          attempt: attempt,
          conversationIdentity: conversationIdentity,
          operationID: operationID,
          apiKey: token
        )
      case .nonStreaming:
        return try await generateCompleteAIChatReply(
          attempt: attempt,
          conversationIdentity: conversationIdentity,
          operationID: operationID,
          apiKey: token
        )
      }
    } catch is CancellationError {
      store.setAIChatMessage("AI 回复已停止。")
      return aiChatSessionState(for: conversationIdentity)?
        .messages.last { $0.role == .assistant }
    } catch let error as AIChatCompletionClientError {
      configureManualRetry(for: error, conversationIdentity: conversationIdentity)
      if error == .requestAuthorizationChanged {
        discardUnsentAIChatUserMessage(for: conversationIdentity)
      }
      store.setAIChatFailureMessage(CoreL10n.format("AI 讨论失败：%@", error.localizedDescription))
      if error.didReceivePartialContent {
        return aiChatSessionState(for: conversationIdentity)?
          .messages.last { $0.role == .assistant }
      }
      return nil
    } catch let error as AIOutboundPayloadConfirmationError where error == .drifted {
      discardUnsentAIChatUserMessage(for: conversationIdentity)
      store.setAIChatMessage(
        CoreL10n.text("AI 连接配置已变化，本次未发送；输入已保留，请重新确认后发送。")
      )
      return nil
    } catch {
      store.setAIChatFailureMessage(CoreL10n.format("AI 讨论失败：%@", error.localizedDescription))
      return nil
    }
  }

  private func discardUnsentAIChatUserMessage(for conversationIdentity: AIChatConversationIdentity)
  {
    updateAIChatSession(for: conversationIdentity) { messages in
      guard messages.last?.role == .user else { return }
      messages.removeLast()
    }
  }

  /// Both the chat surface and the task center stop through this registered
  /// child task, including while its transport waits for a first response.
  func runAIChatRequestTask(
    operationID: UUID,
    operation: @escaping @MainActor () async -> AIPublishingChatMessage?
  ) async -> AIPublishingChatMessage? {
    let task = Task { @MainActor in await operation() }
    aiChatOperationCoordinator.registerCancellation(for: operationID) {
      task.cancel()
    }
    return await withTaskCancellationHandler(
      operation: {
        await task.value
      },
      onCancel: {
        // The surface owns a parent Task. Propagate its cancellation to the
        // registered request even when a caller cannot also reach the facade.
        task.cancel()
      }
    )
  }

  private func generateStreamingAIChatReply(
    attempt: AIAuthorizedPublishingChatAttempt,
    conversationIdentity: AIChatConversationIdentity,
    operationID: UUID,
    apiKey: String?
  ) async throws -> AIPublishingChatMessage {
    let transport = attempt.transport
    guard let request = transport.publishingRequest else {
      throw AIOutboundPayloadConfirmationError.drifted
    }
    let providerConfig = attempt.providerConfig
    let connectionID = attempt.connectionProfileID
    let assistant = authorizedChatAssistant(
      historyAccess: attempt.historyAccess,
      operationID: operationID,
      config: providerConfig,
      connectionID: connectionID,
      knowledgeBindings: attempt.knowledgeAuthorizationBindings,
      knowledgePolicy: attempt.knowledgePolicy,
      apiKey: apiKey
    ) { [weak self] in
      guard let self else { throw CancellationError() }
      return try self.aiChatAvailableAPIKey(
        for: request.profile,
        matching: providerConfig,
        connectionProfileID: connectionID
      )
    }
    let replyStream = try await assistant.streamPrepared(
      transport,
      apiKey: apiKey
    )
    try checkAIChatOperation(operationID)
    var assistantMessage = replyStream.initialMessage
    let liveReply = beginStreamingReply(
      operationID: operationID, conversationID: conversationIdentity.conversationID,
      message: assistantMessage
    )
    defer { finishStreamingReply(liveReply) }
    updateAIChatSession(for: conversationIdentity) { messages in
      messages.append(assistantMessage)
    }
    var buffer = ChatStreamBuffer(interval: aiChatStreamPublishInterval)

    func flushPendingStreamUpdate(force: Bool = false) {
      guard buffer.flush(into: &assistantMessage, force: force) else { return }
      if !workspace.replaceStreamingTail(
        assistantMessage, conversationID: conversationIdentity.conversationID,
        scope: .draft(conversationIdentity.draftID)
      ) {
        updateAIChatSession(for: conversationIdentity, streaming: true) { messages in
          if let index = messages.firstIndex(where: { $0.id == assistantMessage.id }) {
            messages[index] = assistantMessage
          }
        }
      }
      liveReply.update(assistantMessage)
      buffer.didPublish()
    }

    func commitStreamedReply() {
      updateAIChatSession(for: conversationIdentity) { messages in
        if let index = messages.firstIndex(where: { $0.id == assistantMessage.id }) {
          messages[index] = assistantMessage
        }
      }
      // The final structured reply is ready even if backlink recording suspends.
      finishStreamingReply(liveReply)
    }

    do {
      for try await update in replyStream.updates {
        try checkAIChatOperation(operationID)
        buffer.append(update, to: &assistantMessage)
        flushPendingStreamUpdate(force: update.isFinished)
      }

      try checkAIChatOperation(operationID)

      flushPendingStreamUpdate(force: true)
      try ChatStreamBuffer.finish(&assistantMessage)
      assistantMessage = preparingTruncationAwareChatContent(
        assistantMessage, draft: request.draft)
      assistantMessage = aiPublishingAssistantService.preparingProtectedEdit(
        in: assistantMessage,
        request: request
      )
      commitStreamedReply()
      await recordAIResponseBacklinks(message: assistantMessage, request: request)
      store.setAIChatMessage(
        assistantMessage.isTruncated ? AIPublishingTruncationNotice.marker : "AI 已回复。")
      return assistantMessage
    } catch is CancellationError {
      flushPendingStreamUpdate(force: true)
      let finalContent = assistantMessage.content.trimmedForPublishing
      guard !finalContent.isEmpty else {
        updateAIChatSession(for: conversationIdentity) { messages in
          messages.removeAll { $0.id == assistantMessage.id }
        }
        throw CancellationError()
      }
      assistantMessage.content = finalContent
      commitStreamedReply()
      await recordAIResponseBacklinks(message: assistantMessage, request: request)
      store.setAIChatMessage("AI 回复已停止。")
      return assistantMessage
    } catch let error as AIChatCompletionClientError where error.didReceivePartialContent {
      flushPendingStreamUpdate(force: true)
      let finalContent = assistantMessage.content.trimmedForPublishing
      guard !finalContent.isEmpty else {
        updateAIChatSession(for: conversationIdentity) { messages in
          messages.removeAll { $0.id == assistantMessage.id }
        }
        throw error
      }
      assistantMessage.content = finalContent
      commitStreamedReply()
      await recordAIResponseBacklinks(message: assistantMessage, request: request)
      throw error
    } catch {
      updateAIChatSession(for: conversationIdentity) { messages in
        messages.removeAll { $0.id == assistantMessage.id }
      }
      throw error
    }
  }

  private func generateCompleteAIChatReply(
    attempt: AIAuthorizedPublishingChatAttempt,
    conversationIdentity: AIChatConversationIdentity,
    operationID: UUID,
    apiKey: String?
  ) async throws -> AIPublishingChatMessage {
    let transport = attempt.transport
    guard let request = transport.publishingRequest else {
      throw AIOutboundPayloadConfirmationError.drifted
    }
    let config = attempt.providerConfig
    let connectionID = attempt.connectionProfileID
    let assistant = authorizedChatAssistant(
      historyAccess: attempt.historyAccess,
      operationID: operationID, config: config, connectionID: connectionID,
      knowledgeBindings: attempt.knowledgeAuthorizationBindings,
      knowledgePolicy: attempt.knowledgePolicy, apiKey: apiKey
    ) { [weak self] in
      guard let self else { throw CancellationError() }
      return try self.aiChatAvailableAPIKey(
        for: request.profile, matching: config, connectionProfileID: connectionID
      )
    }
    var assistantMessage = try await assistant.completePrepared(
      transport,
      apiKey: apiKey
    )
    try checkAIChatOperation(operationID)
    assistantMessage = preparingTruncationAwareChatContent(
      assistantMessage, draft: request.draft)
    assistantMessage = aiPublishingAssistantService.preparingProtectedEdit(
      in: assistantMessage,
      request: request
    )
    updateAIChatSession(for: conversationIdentity) { messages in
      messages.append(assistantMessage)
    }
    await recordAIResponseBacklinks(message: assistantMessage, request: request)
    store.setAIChatMessage(
      assistantMessage.isTruncated ? AIPublishingTruncationNotice.marker : "AI 已回复。")
    return assistantMessage
  }

  private func preparingTruncationAwareChatContent(
    _ message: AIPublishingChatMessage,
    draft: ArticleDraft
  ) -> AIPublishingChatMessage {
    guard !message.isTruncated else { return message.blockingTruncatedApplications }
    let extraction = AIChatFollowUpSuggestionService.extractOrInferSuggestions(
      content: message.content, draft: draft, hasAutomationPlan: message.automationPlan != nil)
    var prepared = message
    prepared.content = extraction.displayContent
    prepared.followUpSuggestions = extraction.suggestions
    return prepared
  }

  func recordAIResponseBacklinks(
    message: AIPublishingChatMessage,
    request: AIPublishingChatRequest
  ) async {
    guard !message.knowledgeCitations.isEmpty else { return }
    await store.recordKnowledgeBacklinks(
      citations: message.knowledgeCitations,
      target: KnowledgeBacklinkTarget(
        kind: .aiResponse,
        id: message.id.uuidString,
        title: "AI 回复：\(request.draft.title)",
        location: message.createdAt.formatted(date: .abbreviated, time: .shortened)
      )
    )
  }

  private func configureManualRetry(
    for error: AIChatCompletionClientError,
    conversationIdentity: AIChatConversationIdentity
  ) {
    guard error.supportsManualRetry else {
      aiChatManualRetryState = nil
      return
    }
    aiChatManualRetryState = AIChatManualRetryState(
      draftID: conversationIdentity.draftID,
      conversationID: conversationIdentity.conversationID,
      requiresDuplicateChargeConfirmation: error.requiresDuplicateChargeConfirmation,
      retryAfter: error.retryAfterSeconds.map { Date().addingTimeInterval($0) }
    )
  }

  public func hideAIPublishingAssistant() {
    guard isAIPublishingAssistantPresented else { return }
    isAIPublishingAssistantPresented = false
  }
}
