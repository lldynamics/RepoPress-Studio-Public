import AppKit
import Foundation
import PublishingWorkbenchCore
import SwiftUI

extension AIChatContextInspectorView {

  struct AIChatCitationBacklinkRetry: Identifiable {
    let id = UUID()
    let draftID: UUID
    let conversationID: UUID?
    let citations: [KnowledgeCitation]
    let target: KnowledgeBacklinkTarget

    func matches(draftID: UUID?, conversationID: UUID?) -> Bool {
      self.draftID == draftID && self.conversationID == conversationID
    }
  }

  var state: AIChatContextInspectorState {
    let isGeneralConversation = ai.chatContextMode == .general
    let draft = isGeneralConversation ? nil : inspectorDraft
    guard
      AIChatInspectorContextPresentationPolicy.canPresentConversation(
        mode: ai.chatContextMode,
        hasDraft: draft != nil
      )
    else {
      return AIChatContextInspectorState(conversation: nil)
    }

    let displayedGeneralConversation =
      ai.chatContextMode == .general
      ? ai.generalChatConversation(withID: inspectorSurfaceConversationID)
      : nil
    let displayedDraftConversation = draft.flatMap { draft in
      ai.chatConversations(for: draft.id).first(where: {
        $0.id == ai.activeChatConversationID(for: draft.id)
      })
    }
    let displayedMessages =
      isGeneralConversation
      ? (displayedGeneralConversation?.messages ?? [])
      : (displayedDraftConversation?.messages ?? [])
    let displayedConversationID =
      isGeneralConversation
      ? displayedGeneralConversation?.id
      : draft.flatMap { ai.activeChatConversationID(for: $0.id) }
    let firstUserMessage = displayedMessages.first(where: { $0.role == .user })
    let conversationTitle =
      isGeneralConversation
      ? displayedGeneralConversation?.title
      : displayedDraftConversation?.title
    let staticProjection = staticProjectionCache.resolve(
      key: .init(
        draftID: draft?.id,
        draftUpdatedAt: draft?.updatedAt,
        conversationID: displayedConversationID,
        contextMode: ai.chatContextMode,
        conversationTitle: conversationTitle,
        firstUserMessageID: firstUserMessage?.id,
        lifecycleRevision: chatState.chatSessionLifecycleRevision,
        siteMaintenanceSnapshotVersion: chatState.siteMaintenanceSnapshotVersion
      )
    ) {
      let profile = isGeneralConversation ? nil : draft.map(ai.chatProfile(for:))
      let relationSuggestions =
        draft.map { ai.relatedChatArticleSuggestions(for: $0, limit: 5) } ?? []
      let displayedConversationTitle: String
      if isGeneralConversation {
        if let title = conversationTitle?.trimmedForPublishing.nilIfEmpty {
          displayedConversationTitle = title
        } else if let firstUserMessage {
          displayedConversationTitle = AIPublishingChatConversationPresentation.title(
            fromUserText: AIPublishingChatMessageCompositionService.displayContent(
              for: firstUserMessage),
            fallbackTitle: String(localized: "通用 AI 对话")
          )
        } else {
          displayedConversationTitle = String(localized: "通用 AI 对话")
        }
      } else if let draft {
        displayedConversationTitle = AIPublishingChatConversationPresentation.displayTitle(
          conversationTitle: conversationTitle,
          messages: displayedMessages,
          draft: draft,
          emptyTitle: String(localized: "AI 对话")
        )
      } else {
        displayedConversationTitle = String(localized: "AI 对话")
      }
      return AIChatInspectorStaticProjectionCache.Projection(
        draft: draft,
        conversationID: displayedConversationID,
        conversationTitle: displayedConversationTitle,
        relatedSuggestions: relationSuggestions.prefix(4).map { suggestion in
          let prompt: String
          if let profile, let draft {
            prompt = AIPublishingChatPromptTemplateService.relatedArticleSuggestionPrompt(
              for: suggestion, draft: draft, profile: profile)
          } else {
            prompt = ""
          }
          return AIChatRelatedSuggestionPresentation(
            id: suggestion.id,
            targetTitle: suggestion.targetTitle,
            reason: suggestion.reason,
            targetPath: suggestion.targetPath,
            targetDraftID: suggestion.targetDraftID,
            prompt: prompt
          )
        }
      )
    }

    return AIChatContextInspectorState(
      conversation: AIChatInspectorConversationContext(
        draft: staticProjection.draft,
        conversationID: staticProjection.conversationID,
        conversationTitle: staticProjection.conversationTitle,
        messages: Array(displayedMessages.suffix(visibleMessageLimit)),
        totalMessageCount: displayedMessages.count,
        relatedSuggestions: staticProjection.relatedSuggestions,
        isChatRunning: ai.isChatRunning,
        isAutomationRunning: ai.isAutomationRunning,
        automationRunRecords: ai.automationRunRecords
      )
    )
  }

  func sendMessage(_ message: String, draft: ArticleDraft) {
    startSending(message, draft: draft, clearsComposerOnAccept: false)
  }

  var latestMessageID: AIPublishingChatMessage.ID? {
    state.conversation?.messages.last?.id
  }

  var latestMessageContent: String {
    state.conversation?.messages.last?.content ?? ""
  }

  func startSending(
    _ message: String,
    draft: ArticleDraft?,
    clearsComposerOnAccept: Bool
  ) {
    guard
      connectionReadiness.isReady,
      AIChatSurfaceOperationOwnershipPolicy.canStartLocalOperation(
        localTaskExists: operationSession.hasActiveTask,
        globalOperationRunning: ai.isChatRunning
      )
    else { return }
    let ownerToken = UUID()
    let submittedWindowID = workspaceWindowSession?.windowID
    let submittedSurfaceConversationID = inspectorSurfaceConversationID
    let submittedContextMode = ai.chatContextMode
    let submittedGeneralConversation =
      submittedContextMode == .general
      ? ai.generalChatConversation(withID: submittedSurfaceConversationID)
      : nil
    let submittedGeneralConversationExpectation =
      submittedContextMode == .general
      ? AIChatGeneralConversationExpectation(
        conversation: submittedGeneralConversation
      )
      : nil
    let submittedGeneralConnectionProfileID =
      submittedContextMode == .general
      ? submittedGeneralConversation?.connectionProfileID
        ?? ai.activeGeneralChatConnectionProfile.id
      : nil
    let submittedDraftConversation: AIChatDraftConversationExpectation?
    if submittedContextMode == .site, let draft {
      submittedDraftConversation = AIChatDraftConversationExpectation(
        draftID: draft.id,
        conversation: ai.chatConversations(for: draft.id).first(where: {
          $0.id == ai.activeChatConversationID(for: draft.id)
        })
      )
    } else {
      submittedDraftConversation = nil
    }
    let existingMessageIDs = Set(
      (submittedContextMode == .general
        ? submittedGeneralConversation?.messages ?? []
        : ai.chatMessages).map(\.id)
    )
    let submittedImageAttachmentSelectionConversationID = imageAttachmentSelectionConversationID
    let requestedImageAttachmentIDs = selectedChatImageAttachmentIDs
    let requestedContextReferences = selectedContextReferences
    _ = operationSession.start(ownerToken: ownerToken) {
      let imageAttachments: [AIChatImageAttachment]
      if submittedContextMode == .general {
        imageAttachments = []
      } else if let draft {
        let imageLoadResult = await ai.chatImageAttachmentLoadResult(
          for: draft,
          attachmentIDs: requestedImageAttachmentIDs
        )
        if let message = imageLoadResult.submissionFailureMessage {
          ai.setChatMessage(message)
          return
        }
        imageAttachments = imageLoadResult.images
      } else {
        return
      }
      guard !Task.isCancelled else {
        return
      }
      let reply: AIPublishingChatMessage?
      if submittedContextMode == .general {
        reply = await ai.sendGeneralChatMessage(
          message,
          conversationID: submittedGeneralConversation?.id,
          connectionProfileID: submittedGeneralConnectionProfileID,
          imageAttachments: imageAttachments,
          contextReferences: requestedContextReferences,
          ownerToken: ownerToken,
          expectedConversation: submittedGeneralConversationExpectation
        )
      } else if let draft {
        reply = await ai.sendChatMessage(
          message,
          draft: draft,
          imageAttachments: imageAttachments,
          contextReferences: requestedContextReferences,
          ownerToken: ownerToken,
          expectedContextMode: submittedContextMode,
          expectedDraftConversation: submittedDraftConversation,
          originatingWindowID: submittedWindowID
        )
      } else {
        return
      }
      let currentMessages: [AIPublishingChatMessage]
      if submittedContextMode == .general {
        currentMessages =
          ai.generalChatConversation(
            withID: submittedSurfaceConversationID
          )?.messages
          ?? ai.activeGeneralChatConversation?.messages
          ?? []
      } else if let draft {
        currentMessages =
          ai.chatConversations(for: draft.id).first(where: {
            $0.id == ai.activeChatConversationID(for: draft.id)
          })?.messages ?? []
      } else {
        currentMessages = []
      }
      let didAcceptUserMessage = currentMessages.contains {
        !existingMessageIDs.contains($0.id) && $0.role == .user
      }
      updateInspectorSurfaceState { state in
        state.completeSubmission(
          conversationID: submittedSurfaceConversationID,
          message: message,
          imageAttachmentConversationID: submittedImageAttachmentSelectionConversationID,
          submittedImageAttachmentIDs: requestedImageAttachmentIDs,
          submittedContextReferences: requestedContextReferences,
          clearsComposerOnAccept: clearsComposerOnAccept,
          wasAccepted: reply != nil || didAcceptUserMessage
        )
      }
      if submittedContextMode == .general,
        ai.chatContextMode == .general,
        let activeConversationID = ai.activeGeneralChatConversationID
      {
        setInspectorSurfaceConversationID(activeConversationID)
      }
    }
  }

  func stopSending() {
    guard
      AIChatSurfaceOperationOwnershipPolicy.canCancelLocalOperation(
        localTaskExists: operationSession.hasActiveTask,
        ownerToken: operationSession.activeOwnerToken
      )
    else {
      return
    }
    guard let ownerToken = operationSession.activeOwnerToken,
      operationSession.handle(
        .explicitStop(ownerToken: ownerToken),
        forwardingTo: { token in
          ai.cancelChatReply(expectedOwnerToken: token)
        }
      )
    else { return }
  }

  func retryLastFailedReply(confirmingPossibleDuplicateCharge: Bool) {
    guard
      AIChatSurfaceOperationOwnershipPolicy.canStartLocalOperation(
        localTaskExists: operationSession.hasActiveTask,
        globalOperationRunning: ai.isChatRunning
      )
    else { return }
    let ownerToken = UUID()
    let submittedContextMode = ai.chatContextMode
    let submittedConversationID = inspectorSurfaceConversationID
    let submittedDraft = inspectorDraft
    _ = operationSession.start(ownerToken: ownerToken) {
      if submittedContextMode == .general {
        _ = await ai.retryLastFailedGeneralChatReply(
          confirmingPossibleDuplicateCharge: confirmingPossibleDuplicateCharge,
          conversationID: submittedConversationID,
          ownerToken: ownerToken
        )
      } else if let draft = submittedDraft {
        _ = await ai.retryLastFailedChatReply(
          confirmingPossibleDuplicateCharge: confirmingPossibleDuplicateCharge,
          draft: draft,
          ownerToken: ownerToken,
          expectedContextMode: submittedContextMode
        )
      }
    }
  }

  func loadEarlierMessages() {
    guard let context = state.conversation,
      context.totalMessageCount > context.messages.count
    else { return }
    messageAnchorToPreserve = context.messages.first?.id
    visibleMessageLimit = min(context.totalMessageCount, visibleMessageLimit + 8)
  }

  func applyPendingQuickPrompt() {
    guard let draft = inspectorDraft,
      let context = state.conversation,
      context.draft?.id == draft.id,
      AIChatQuickPromptDeliveryPolicy.isArticleComposerReady(
        contextMode: ai.chatContextMode,
        draftID: draft.id,
        conversationID: context.conversationID,
        surfaceConversationID: inspectorSurfaceConversationID
      ),
      let prompt = ai.consumePendingQuickPrompt(
        ownerWindowID: workspaceWindowSession?.windowID,
        draftID: draft.id,
        conversationID: context.conversationID
      )
    else { return }
    if trimmedInput.isEmpty {
      setInputText(prompt.prompt)
    } else if trimmedInput != prompt.prompt {
      setInputText("\(inputText)\n\n\(prompt.prompt)")
    }
    focusComposerIfAvailable()
  }

  func focusComposerIfAvailable() {
    guard
      ai.chatContextMode == .general || inspectorDraft != nil,
      !isChatBusy,
      !isAIKeyMissing
    else {
      return
    }
    DispatchQueue.main.async {
      isComposerFocused = true
    }
  }

  func synchronizeChatDraftWithSelection() {
    guard !usesWindowDraftSelection else { return }
    guard let draft = inspectorDraft,
      ai.chatDraftID != draft.id
    else { return }
    ai.prepareChat(for: draft)
  }

  func scrollToLatestMessage(
    using proxy: ScrollViewProxy
  ) {
    guard let latestMessageID else { return }
    DispatchQueue.main.async {
      proxy.scrollTo(latestMessageID, anchor: .bottom)
      isPinnedToLatestMessage = AIChatScrollPinningPolicy.isPinnedAfterReturnToLatest()
    }
  }

  func scheduleLatestMessageScroll(
    using proxy: ScrollViewProxy
  ) {
    // A stream can publish every 50 ms. Keep one scheduled scroll in flight
    // rather than cancelling/reissuing a scroll for every token publication.
    // This is a throttle (not a debounce), so a continuous reply still keeps
    // moving at a readable cadence.
    guard isPinnedToLatestMessage, latestMessageScrollTask == nil else { return }
    latestMessageScrollGeneration &+= 1
    let scheduledGeneration = latestMessageScrollGeneration
    latestMessageScrollTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(90))
      guard !Task.isCancelled,
        let targetID = latestMessageID,
        AIChatScrollPinningPolicy.shouldFollowScheduledScroll(
          isPinnedToLatest: isPinnedToLatestMessage,
          scheduledGeneration: scheduledGeneration,
          currentGeneration: latestMessageScrollGeneration
        )
      else {
        if scheduledGeneration == latestMessageScrollGeneration {
          latestMessageScrollTask = nil
        }
        return
      }
      proxy.scrollTo(targetID, anchor: .bottom)
      isPinnedToLatestMessage = AIChatScrollPinningPolicy.isPinnedAfterReturnToLatest()
      if scheduledGeneration == latestMessageScrollGeneration {
        latestMessageScrollTask = nil
      }
    }
  }

  func append(_ message: AIPublishingChatMessage, to draft: ArticleDraft) {
    guard !ai.isChatRunning, message.allowsDraftAppend else { return }
    guard !message.isTruncated else {
      ai.setChatMessage(AIPublishingTruncationNotice.blockedEdit)
      return
    }
    let appliedCitations = KnowledgeCitationMarkdownService.referencedCitations(
      in: message.content,
      candidates: message.knowledgeCitations
    )
    let content = KnowledgeCitationMarkdownService.appendingCitations(
      to: message.content,
      citations: appliedCitations,
      existingMarkdown: draft.bodyMarkdown
    )
    guard
      let result = AIPublishingChatDraftApplicationService.applyAssistantMessage(
        message,
        content: content,
        to: draft,
        mode: .appendToBody
      )
    else {
      ai.setChatMessage(String(localized: "AI 回复为空，未应用。"))
      return
    }

    draftDiffPreview = AIChatDraftDiffPreview(
      originalDraft: draft,
      updatedDraft: result.draft,
      citations: appliedCitations
    )
    ai.setChatMessage(
      String(localized: "AI 修改预览已打开，接受后才会写入文章。")
    )
  }

  func applyDraftDiffPreview(_ preview: AIChatDraftDiffPreview) {
    guard !ai.isChatRunning else { return }
    guard let selected = inspectorDraft,
      selected.id == preview.originalDraft.id,
      let applied = AIChatDraftDiffApplicationPolicy.appliedDraft(
        in: ai,
        draftID: selected.id,
        preview: preview
      )
    else {
      ai.setChatMessage(
        String(localized: "文章已变化，这份 AI 修改预览未应用；请重新预览。")
      )
      return
    }
    let isUndoable = applyThroughMountedEditor(applied)
    if !isUndoable {
      ai.updateChatDraft(applied)
    }
    ai.saveChatDraftChanges()
    let retry = AIChatCitationBacklinkRetry(
      draftID: applied.id,
      conversationID: state.conversation?.conversationID,
      citations: preview.citations,
      target: KnowledgeBacklinkTarget(
        kind: .articleDraft,
        id: applied.id.uuidString,
        title: applied.title,
        location: String(localized: "正文")
      )
    )
    let successMessage = applicationSuccessMessage(for: preview, isUndoable: isUndoable)
    guard !retry.citations.isEmpty else {
      ai.setChatMessage(successMessage)
      return
    }
    ai.setChatMessage(String(localized: "正文已更新，正在保存资料引用…"))
    retryCitationBacklinks(retry, successMessage: successMessage)
  }

  /// A body-only change goes through this window's mounted editor so it joins
  /// the native Undo stack. A store write would instead arrive as an external
  /// replacement, which clears the editor's whole Undo history.
  private func applyThroughMountedEditor(_ applied: ArticleDraft) -> Bool {
    guard let current = ai.chatDraftForDiffApplication(applied.id),
      let editor = MarkdownEditorCommandTarget.mountedTarget(
        for: applied.id, in: NSApp.keyWindow)
    else { return false }
    var bodyOnlyChange = current
    bodyOnlyChange.bodyMarkdown = applied.bodyMarkdown
    guard bodyOnlyChange == applied else { return false }
    return editor.applyUndoableBodyReplacement(
      documentID: applied.id,
      expectedBody: current.bodyMarkdown,
      updatedBody: applied.bodyMarkdown,
      actionName: String(localized: "应用 AI 修改")
    )
  }

  func retryCitationBacklinks(_ retry: AIChatCitationBacklinkRetry) {
    retryCitationBacklinks(retry, successMessage: String(localized: "资料引用已保存。"))
  }

  private func retryCitationBacklinks(
    _ retry: AIChatCitationBacklinkRetry,
    successMessage: String
  ) {
    Task { @MainActor in
      let result = await ai.recordKnowledgeBacklinks(retry.citations, target: retry.target)
      guard
        retry.matches(
          draftID: inspectorDraft?.id,
          conversationID: state.conversation?.conversationID
        )
      else { return }
      switch result {
      case .recorded:
        if pendingCitationBacklinkRetry?.id == retry.id {
          pendingCitationBacklinkRetry = nil
        }
        ai.setChatMessage(successMessage)
      case .failed:
        pendingCitationBacklinkRetry = retry
        ai.setChatMessage(String(localized: "正文已更新，但资料引用记录未保存；可在上方重试。"))
      }
    }
  }

  func applicationSuccessMessage(
    for preview: AIChatDraftDiffPreview,
    isUndoable: Bool = false
  ) -> String {
    if preview.citationCount > 0 {
      return isUndoable
        ? String(localized: "已追加 AI 回复并插入资料库脚注；可按 ⌘Z 撤销。")
        : String(localized: "已追加 AI 回复并插入资料库脚注。")
    }
    switch preview.applicationKind {
    case .appendedReply:
      return isUndoable
        ? String(localized: "已接受 AI 修改并追加到文章末尾；可按 ⌘Z 撤销。")
        : String(localized: "已接受 AI 修改并追加到文章末尾。")
    case .structuredEdit:
      return isUndoable
        ? String(localized: "已接受所选 AI 修改；可按 ⌘Z 撤销。")
        : String(localized: "已接受所选 AI 修改。")
    }
  }
}
