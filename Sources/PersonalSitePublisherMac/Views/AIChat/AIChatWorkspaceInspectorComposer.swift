import Foundation
import PublishingAICore
import PublishingDomainContracts
import PublishingWorkbenchCore
import SwiftUI

enum AIChatDataSharingConsentPolicy {
  static func requiresConfirmation(
    _ presentation: AIDataSharingConsentPresentation
  ) -> Bool {
    presentation.requiresConsent && !presentation.isGranted
  }

}

extension AIChatContextInspectorView {

  var messageComposer: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let status = inspectorStatusText {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(status)
            .font(.workbenchSupporting)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(4)
            .accessibilityLabel("AI 状态")
            .accessibilityValue(status)

          Spacer(minLength: 0)

          if let requiresDuplicateChargeConfirmation =
            activeRetryRequiresDuplicateChargeConfirmation
          {
            if requiresDuplicateChargeConfirmation {
              Button(String(localized: "重新生成")) {
                isPartialRetryConfirmationPresented = true
              }
              .controlSize(.regular)
              .disabled(isChatBusy)
              .help(String(localized: "部分回复已保留；确认后才会重新发起请求"))
            } else {
              Button(String(localized: "手动重试")) {
                retryLastFailedReply(confirmingPossibleDuplicateCharge: false)
              }
              .controlSize(.regular)
              .disabled(isChatBusy)
              .help(String(localized: "由你确认后重新发起上一次请求"))
            }
          }
        }
      }

      if isSending {
        HStack(spacing: 6) {
          Image(systemName: "sparkles")
            .font(.workbenchMetadata)
            .foregroundStyle(WorkbenchTheme.progress)
          Text("AI 思考中…")
            .font(.workbenchMetadata.weight(.medium))
            .foregroundStyle(WorkbenchTheme.progress)
          Spacer()
        }
        .padding(.horizontal, WorkbenchSpacing.control)
        .padding(.vertical, WorkbenchSpacing.tight)
        .background(
          WorkbenchTheme.progress.opacity(0.1),
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
      }

      VStack(alignment: .leading, spacing: 8) {
        if !selectedContextReferences.isEmpty {
          VStack(alignment: .leading, spacing: 5) {
            ScrollView(.horizontal, showsIndicators: true) {
              HStack(spacing: 6) {
                ForEach(selectedContextReferences) { reference in
                  selectedContextReferenceChip(reference)
                }
              }
            }
          }
          .accessibilityElement(children: .contain)
          .accessibilityLabel("本次 AI 上下文")
          .accessibilityValue(
            AIChatContextReferencePresentation.summary(for: selectedContextReferences)
          )
        }

        if !selectedChatImageAttachments.isEmpty {
          ScrollView(.horizontal, showsIndicators: true) {
            HStack(spacing: 6) {
              ForEach(selectedChatImageAttachments) { attachment in
                selectedImageAttachmentChip(attachment)
              }
            }
          }
          .accessibilityLabel("待发送图片")
        }

        ZStack(alignment: .topLeading) {
          if inputText.isEmpty {
            Text(
              ai.chatContextMode == .general
                ? String(localized: "开始通用聊天…")
                : String(localized: "询问上方写作草稿…")
            )
            .font(.workbenchBody)
            .foregroundStyle(.workbenchSecondary)
            .padding(.top, WorkbenchSpacing.control)
            .padding(.leading, WorkbenchSpacing.tight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
          }

          TextEditor(text: inspectorComposerTextBinding)
            .accessibilityLabel("AI 消息")
            .accessibilityIdentifier("ai-assistant-input")
            .accessibilityHint("输入问题；⌘Return 发送")
            .scrollContentBackground(.hidden)
            .font(.workbenchBody)
            .disabled(isComposerInputUnavailable)
            .focused($isComposerFocused)
        }
        .frame(
          height: min(
            122,
            48 + CGFloat(
              inputText.prefix(400).split(
                separator: "\n", omittingEmptySubsequences: false
              ).reduce(0) { $0 + 1 + $1.count / 20 }) * 15))

        HStack(spacing: 8) {
          contextReferenceMenu
          writingPresetButton

          let isGeneralMode = ai.chatContextMode == .general
          AIChatImageAttachmentPicker(
            attachments: availableChatImageAttachments,
            selectedIDs: selectedChatImageAttachmentIDs,
            onToggle: toggleChatImageAttachment,
            onClear: { setSelectedImageAttachmentIDs([]) }
          )
          .disabled(
            isGeneralMode
              || inspectorDraft == nil
              || !currentAIProviderConfig.supportsImageInput
              || isChatBusy
          )
          .help(
            isGeneralMode
              ? String(localized: "通用对话不包含文章图片；切换到当前文章模式后可发送图片")
              : (currentAIProviderConfig.supportsImageInput
                ? String(localized: "选择当前文章图片并发送给视觉模型")
                : String(localized: "当前 AI 服务不支持图片输入"))
          )

          Spacer(minLength: 8)

          if !inputText.isEmpty && !isSending {
            Button {
              setInputText("")
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.workbenchSecondary)
                .padding(2)
            }
            .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
            .help(String(localized: "清空输入内容"))
            .accessibilityLabel(String(localized: "清空输入内容"))
            .accessibilityIdentifier("ai-assistant-clear-input")
          }

          Button(action: handleSendButton) {
            Label(
              isSending ? String(localized: "停止") : String(localized: "发送"),
              systemImage: isSending ? "stop.fill" : "arrow.up"
            )
            .frame(minWidth: 58)
          }
          .controlSize(.regular)
          .workbenchProminentActionStyle(
            tint: isSending ? WorkbenchTheme.risk : nil
          )
          .keyboardShortcut(.return, modifiers: [.command])
          .disabled(!isSending && (!canSubmitMessage || isChatBusyElsewhere))
          .help(
            isSending
              ? String(localized: "停止生成")
              : String(localized: "发送当前输入；也可以按 Command-Return")
          )
          .accessibilityLabel(
            isSending
              ? String(localized: "停止 AI 回复")
              : String(localized: "发送 AI 消息")
          )
          .accessibilityIdentifier("ai-assistant-send-button")
        }
      }
      .padding(WorkbenchSpacing.control)
      .background(
        Color(nsColor: .textBackgroundColor).opacity(0.72),
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel, style: .continuous)
          .strokeBorder(
            isComposerFocused
              ? workbenchAccentColor
              : Color(nsColor: .separatorColor).opacity(0.65),
            lineWidth: isComposerFocused ? 1.5 : 1
          )
          .allowsHitTesting(false)
      }

      contextBudgetFooterBar
    }
    .padding(WorkbenchSpacing.card)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ai-assistant-composer")
  }

  var trimmedInput: String {
    inputText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var primaryChatContextReferences: [AIContextReference] {
    availableChatContextReferences.filter {
      $0.kind != .specifiedArticle && $0.kind != .knowledgeEntry && $0.kind != .rssArticle
    }
  }

  var articleChatContextReferences: [AIContextReference] {
    availableChatContextReferences.filter { $0.kind == .specifiedArticle }
  }

  var knowledgeChatContextReferences: [AIContextReference] {
    availableChatContextReferences.filter { $0.kind == .knowledgeEntry }
  }

  func contextReferenceButton(
    _ reference: AIContextReference
  ) -> some View {
    Button {
      toggleContextReference(reference)
    } label: {
      Label(
        contextReferenceLabel(reference),
        systemImage: containsContextReference(reference)
          ? "checkmark.circle.fill"
          : "circle"
      )
    }
  }

  func toggleContextReference(_ reference: AIContextReference) {
    var references = selectedContextReferences
    if let index = references.firstIndex(where: {
      sameContextReferenceTarget($0, reference)
    }) {
      references.remove(at: index)
      setSelectedContextReferences(references)
      return
    }
    guard references.count < 8 else {
      ai.setChatMessage("每次最多选择 8 项 @ 上下文。")
      return
    }
    references.append(reference)
    setSelectedContextReferences(references)
  }

  func removeContextReference(_ reference: AIContextReference) {
    var references = selectedContextReferences
    references.removeAll {
      sameContextReferenceTarget($0, reference)
    }
    setSelectedContextReferences(references)
  }

  func containsContextReference(_ reference: AIContextReference) -> Bool {
    selectedContextReferences.contains {
      sameContextReferenceTarget($0, reference)
    }
  }

  func sameContextReferenceTarget(
    _ lhs: AIContextReference,
    _ rhs: AIContextReference
  ) -> Bool {
    lhs.kind == rhs.kind
      && lhs.resourceID == rhs.resourceID
      && lhs.sourceRange == rhs.sourceRange
  }

  func contextReferenceLabel(_ reference: AIContextReference) -> String {
    AIChatContextReferencePresentation.label(for: reference)
  }

  @ViewBuilder
  func selectedContextReferenceChip(_ reference: AIContextReference) -> some View {
    let label = contextReferenceLabel(reference)
    HStack(spacing: 4) {
      Image(systemName: "at")
      Text(label)
        .lineLimit(1)
      Button {
        removeContextReference(reference)
      } label: {
        Image(systemName: "xmark.circle.fill")
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
      .accessibilityLabel("移除上下文 \(label)")
    }
    .font(.workbenchMetadata)
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.tight)
    .background(Color.primary.opacity(0.07), in: Capsule())
  }

  var availableChatImageAttachments: [DraftAttachment] {
    guard ai.chatContextMode == .site, let draft = inspectorDraft else { return [] }
    return draft.attachments.filter { $0.mediaKind == .image }
  }

  var selectedChatImageAttachments: [DraftAttachment] {
    availableChatImageAttachments.filter {
      selectedChatImageAttachmentIDs.contains($0.id)
    }
  }

  var selectedChatImageAttachmentIDs: Set<UUID> {
    AIChatImageAttachmentSelectionPolicy.validSelection(
      selectedImageAttachmentIDs,
      availableAttachmentIDs: Set(availableChatImageAttachments.map(\.id))
    )
  }

  @ViewBuilder
  func selectedImageAttachmentChip(_ attachment: DraftAttachment) -> some View {
    HStack(spacing: 4) {
      Image(systemName: "photo")
      Text(attachment.originalFilename)
        .lineLimit(1)
      Button {
        removeSelectedImageAttachment(attachment.id)
      } label: {
        Image(systemName: "xmark.circle.fill")
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
      .accessibilityLabel("移除图片 \(attachment.originalFilename)")
    }
    .font(.workbenchMetadata)
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.tight)
    .background(Color.primary.opacity(0.07), in: Capsule())
  }

  func removeSelectedImageAttachment(_ attachmentID: UUID) {
    var attachmentIDs = selectedImageAttachmentIDs
    attachmentIDs.remove(attachmentID)
    setSelectedImageAttachmentIDs(attachmentIDs)
  }

  var isComposerInputUnavailable: Bool {
    if ai.chatContextMode == .general {
      return ai.generalChatConversation(withID: inspectorSurfaceConversationID)?.isArchived == true
        || isChatBusy
    }
    return inspectorDraft == nil || isChatBusy
  }

  var canSubmitMessage: Bool {
    (!trimmedInput.isEmpty || !selectedChatImageAttachmentIDs.isEmpty)
      && !isComposerInputUnavailable
      && connectionReadiness.isReady
  }

  func submitMessage() {
    let draft = ai.chatContextMode == .site ? inspectorDraft : nil
    guard ai.chatContextMode == .general || draft != nil else { return }
    let message = trimmedInput
    guard canSubmitMessage else { return }
    let config = currentAIProviderConfig
    let consent = ai.dataSharingConsent(for: config)
    if AIChatDataSharingConsentPolicy.requiresConfirmation(consent) {
      pendingDataSharingConsentConfig = config
      pendingDataSharingConsentPresentation = consent
      isDataSharingConsentConfirmationPresented = true
      return
    }
    startSending(message, draft: draft, clearsComposerOnAccept: true)
  }

  func grantPendingDataSharingConsentAndSubmit() {
    guard let config = pendingDataSharingConsentConfig else { return }
    guard !config.isRetiredAccountConnection else {
      clearPendingDataSharingConsent()
      return
    }
    ai.grantDataSharingConsent(for: config, enablingRemoteAI: true)
    clearPendingDataSharingConsent()
    submitMessage()
  }

  func clearPendingDataSharingConsent() {
    pendingDataSharingConsentConfig = nil
    pendingDataSharingConsentPresentation = nil
    isDataSharingConsentConfirmationPresented = false
  }

  func toggleChatImageAttachment(_ attachmentID: UUID) {
    var attachmentIDs = selectedChatImageAttachmentIDs
    if attachmentIDs.remove(attachmentID) != nil {
      setSelectedImageAttachmentIDs(attachmentIDs)
      return
    }
    guard
      attachmentIDs.count
        < AIPublishingChatImageAttachmentPresentation.maxSelectedImageCount
    else {
      ai.setChatMessage(
        "每次最多发送 \(AIPublishingChatImageAttachmentPresentation.maxSelectedImageCount) 张图片。"
      )
      return
    }
    attachmentIDs.insert(attachmentID)
    setSelectedImageAttachmentIDs(attachmentIDs)
  }

  func saveCurrentInputAsCustomPrompt() {
    let prompt = trimmedInput
    guard !prompt.isEmpty else { return }
    let title =
      prompt
      .split(whereSeparator: \.isNewline)
      .first
      .map(String.init)?
      .prefix(28) ?? Substring(String(localized: "自定义指令"))
    _ = ai.saveChatCustomPrompt(title: String(title), prompt: prompt)
  }

  var ownsInspectorOperation: Bool {
    AIChatSurfaceOperationOwnershipPolicy.ownsLocalTask(
      localTaskExists: operationSession.hasActiveTask,
      ownerToken: operationSession.activeOwnerToken
    )
  }

  var isSending: Bool {
    ownsInspectorOperation
  }

  var isChatBusy: Bool {
    operationSession.hasActiveTask || ai.isChatRunning
  }

  var isChatBusyElsewhere: Bool {
    isChatBusy && !ownsInspectorOperation
  }

  var inspectorStatusText: String? {
    if isChatBusyElsewhere {
      return String(localized: "AI 正在其他界面处理，本界面暂时不能发送。")
    }
    return ai.chatMessage?.nilIfEmpty
  }

  var activeManualRetryState: AIChatManualRetryState? {
    guard ai.chatContextMode != .general else { return nil }
    guard let draftID = inspectorDraft?.id,
      let retryState = ai.chatManualRetryState,
      retryState.draftID == draftID,
      retryState.conversationID == ai.activeChatConversationID(for: draftID)
    else {
      return nil
    }
    return retryState
  }

  var activeGeneralManualRetryState: AIGeneralChatManualRetryState? {
    guard ai.chatContextMode == .general,
      let retryState = ai.generalChatManualRetryState,
      retryState.conversationID == inspectorSurfaceConversationID
    else {
      return nil
    }
    return retryState
  }

  var activeRetryRequiresDuplicateChargeConfirmation: Bool? {
    activeManualRetryState?.requiresDuplicateChargeConfirmation
      ?? activeGeneralManualRetryState?.requiresDuplicateChargeConfirmation
  }

  func handleSendButton() {
    if isSending {
      stopSending()
    } else if !isChatBusyElsewhere {
      submitMessage()
    }
  }

}

extension AIChatContextInspectorView {
  var inspectorSurfaceConversationID: UUID {
    if let selectedConversationID = surfaceState.selectedConversationID {
      return selectedConversationID
    }
    if ai.chatContextMode == .general,
      let activeConversationID = ai.activeGeneralChatConversationID
    {
      return activeConversationID
    }
    if let draftID = inspectorDraft?.id,
      let activeConversationID = ai.activeChatConversationID(for: draftID)
    {
      return activeConversationID
    }
    return inspectorDraft?.id ?? inspectorTransientConversationID
  }

  var inputText: String {
    surfaceState.composerText(for: inspectorSurfaceConversationID)
  }

  var inspectorComposerTextBinding: Binding<String> {
    Binding(
      get: { inputText },
      set: { setInputText($0) }
    )
  }

  var selectedContextReferences: [AIContextReference] {
    surfaceState.contextReferences(for: inspectorSurfaceConversationID)
  }

  var selectedImageAttachmentIDs: Set<UUID> {
    surfaceState.imageAttachmentIDs(for: imageAttachmentSelectionConversationID)
  }

  var imageAttachmentSelectionConversationID: UUID {
    guard ai.chatContextMode == .site, let draft = inspectorDraft else {
      return inspectorSurfaceConversationID
    }
    let fallbackConversationID = ai.activeChatConversationID(for: draft.id) ?? draft.id
    return AIChatImageAttachmentSelectionPolicy.conversationID(
      selectedConversationID: surfaceState.selectedConversationID,
      currentDraftConversationIDs: Set(ai.chatConversations(for: draft.id).map(\.id)),
      fallbackConversationID: fallbackConversationID
    )
  }

  func updateInspectorSurfaceState(
    _ update: (inout AIChatSurfaceState) -> Void
  ) {
    var updatedState = $surfaceState.wrappedValue
    update(&updatedState)
    $surfaceState.wrappedValue = updatedState
  }

  func setInputText(_ text: String) {
    let conversationID = inspectorSurfaceConversationID
    updateInspectorSurfaceState { state in
      state.setComposerText(text, for: conversationID)
    }
  }

  func setSelectedContextReferences(_ references: [AIContextReference]) {
    let conversationID = inspectorSurfaceConversationID
    updateInspectorSurfaceState { state in
      state.setContextReferences(references, for: conversationID)
    }
  }

  func setSelectedImageAttachmentIDs(_ attachmentIDs: Set<UUID>) {
    let conversationID = imageAttachmentSelectionConversationID
    let validAttachmentIDs = Set(availableChatImageAttachments.map(\.id))
    let validatedAttachmentIDs = AIChatImageAttachmentSelectionPolicy.validSelection(
      attachmentIDs,
      availableAttachmentIDs: validAttachmentIDs
    )
    updateInspectorSurfaceState { state in
      state.setImageAttachmentIDs(validatedAttachmentIDs, for: conversationID)
    }
  }

  func pruneInvalidChatImageAttachmentSelection() {
    guard ai.chatContextMode == .site, inspectorDraft != nil else { return }
    let conversationID = imageAttachmentSelectionConversationID
    let selectedIDs = surfaceState.imageAttachmentIDs(for: conversationID)
    let validIDs = AIChatImageAttachmentSelectionPolicy.validSelection(
      selectedIDs,
      availableAttachmentIDs: Set(availableChatImageAttachments.map(\.id))
    )
    guard selectedIDs != validIDs else { return }
    updateInspectorSurfaceState { state in
      state.setImageAttachmentIDs(validIDs, for: conversationID)
    }
  }
}
