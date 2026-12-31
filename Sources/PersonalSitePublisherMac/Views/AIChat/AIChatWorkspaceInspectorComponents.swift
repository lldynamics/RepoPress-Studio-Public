import AppKit
import Foundation
import PublishingAICore
import PublishingDomainContracts
import PublishingWorkbenchCore
import SwiftUI

/// Keeps the composer selection tied to attachments that still belong to the
/// current draft. The caller owns the conversation scope; this policy must not
/// decide which other conversation's ephemeral selection to discard.
enum AIChatImageAttachmentSelectionPolicy {
  static func validSelection(
    _ selectedIDs: Set<UUID>,
    availableAttachmentIDs: Set<UUID>
  ) -> Set<UUID> {
    selectedIDs.intersection(availableAttachmentIDs)
  }

  static func conversationID(
    selectedConversationID: UUID?,
    currentDraftConversationIDs: Set<UUID>,
    fallbackConversationID: UUID
  ) -> UUID {
    guard
      let selectedConversationID,
      currentDraftConversationIDs.contains(selectedConversationID)
    else {
      return fallbackConversationID
    }
    return selectedConversationID
  }

  /// Uses attachment metadata only so opening the menu never synchronously
  /// reads a large local file. The send path still verifies the file itself.
  static func knownFailureReason(for attachment: DraftAttachment) -> String? {
    let filename = attachment.sourceFilePath ?? attachment.originalFilename
    let mimeType: String
    switch URL(fileURLWithPath: filename).pathExtension.lowercased() {
    case "jpg", "jpeg": mimeType = "image/jpeg"
    case "png": mimeType = "image/png"
    case "webp": mimeType = "image/webp"
    case "gif": mimeType = "image/gif"
    default: mimeType = "application/octet-stream"
    }
    guard AIPublishingChatImageAttachmentPresentation.supportedMIMETypes.contains(mimeType) else {
      return String(localized: "格式不支持（仅支持 PNG、JPEG、GIF 或 WebP）")
    }
    guard
      AIPublishingChatImageAttachmentPresentation.isWithinAttachmentSizeLimit(attachment.byteSize)
    else {
      return String(
        localized: "超过 \(AIPublishingChatImageAttachmentPresentation.attachmentSizeLimitText()) 限制"
      )
    }
    return nil
  }
}

enum AIChatQuickPromptDeliveryPolicy {
  static func isArticleComposerReady(
    contextMode: AIPublishingChatContextMode,
    draftID: UUID,
    conversationID: UUID?,
    surfaceConversationID: UUID
  ) -> Bool {
    contextMode == .site && surfaceConversationID == (conversationID ?? draftID)
  }
}

struct AIChatContextInspectorView: View {
  @Environment(\.workbenchAccentColor) var workbenchAccentColor
  @Environment(\.openSettings) var openSettings
  @Environment(\.settingsWorkspaceCommandAction) var settingsWorkspaceCommandAction
  @Environment(\.workspaceWindowSession) var workspaceWindowSession
  let ai: WorkbenchAIFeatureFacade
  let selectedDraftID: UUID?
  let usesWindowDraftSelection: Bool
  @StateObject var chatState: WorkbenchAIChatFeatureFacade
  @StateObject var staticProjectionCache = AIChatInspectorStaticProjectionCache()
  @ObservedObject var operationSession: AIChatSurfaceOperationSession
  @Binding var surfaceState: AIChatSurfaceState
  @State private var showsWritingPresets = false
  @State var inspectorTransientConversationID = UUID()
  @State var latestMessageScroll = AIChatLatestMessageScroll()
  /// Once the reader drags through history, streaming updates must not steal
  /// the scroll position. A newly selected conversation starts pinned again.
  @State var isPinnedToLatestMessage = true
  @State var draftDiffPreview: AIChatDraftDiffPreview?
  @State var pendingCitationBacklinkRetry: AIChatCitationBacklinkRetry?
  @State var visibleMessageLimit = 8
  @State var messageAnchorToPreserve: AIPublishingChatMessage.ID?
  @State var isPartialRetryConfirmationPresented = false
  @State var isDataSharingConsentConfirmationPresented = false
  @State var pendingDataSharingConsentConfig: AIProviderConfig?
  @State var pendingDataSharingConsentPresentation: AIDataSharingConsentPresentation?
  @State var isConversationPopoverPresented = false
  @State var isModelQuickSwitchPresented = false
  @State var isConnectionPopoverPresented = false
  @FocusState var isComposerFocused: Bool
  @State var isHeaderTitleHovered = false

  init(
    store: WorkbenchStore,
    selectedDraftID: UUID? = nil,
    usesWindowDraftSelection: Bool = false,
    surfaceState: Binding<AIChatSurfaceState>,
    operationSession: AIChatSurfaceOperationSession
  ) {
    ai = store.ai
    self.selectedDraftID = selectedDraftID
    self.usesWindowDraftSelection = usesWindowDraftSelection
    _chatState = StateObject(
      wrappedValue: WorkbenchAIChatFeatureFacade(
        store: store,
        draftID: selectedDraftID,
        windowScopedDraftSelection: usesWindowDraftSelection
      )
    )
    _operationSession = ObservedObject(wrappedValue: operationSession)
    _surfaceState = surfaceState
  }

  private var quickSetupTarget: AIChatQuickSetupTarget? {
    guard !isChatBusy, latestMessageID == nil, isAIKeyMissing,
      let connection = currentChatConnectionProfile
    else { return nil }
    let scope: AIChatConnectionTestScope
    if ai.chatContextMode == .general {
      guard
        chatState.keyAvailability(forConnectionProfileID: connection.id)
          .accessFailureMessage == nil
      else { return nil }
      if let conversation = displayedGeneralConversation {
        guard !conversation.isArchived else { return nil }
        scope = .general(
          conversationID: conversation.id,
          followsActiveConversation: surfaceState.selectedConversationID == nil)
      } else {
        scope = .newGeneral
      }
    } else {
      guard let draft = inspectorDraft,
        chatState.keyAvailability(for: draft).accessFailureMessage == nil,
        let article = ai.chatConnectionTestScope(for: draft)
      else { return nil }
      scope = article
    }
    guard let target = ai.chatQuickSetupTarget(for: scope), target.connection == connection else {
      return nil
    }
    return target
  }

  private func quickSetup(_ target: AIChatQuickSetupTarget) -> some View {
    let storageHint: String
    switch target.storageMode {
    case .keychain: storageHint = String(localized: "连接成功后，密钥存入系统钥匙串。")
    case .session: storageHint = String(localized: "密钥仅用于本次会话。")
    case .localFile: storageHint = String(localized: "当前设置会将密钥以明文存入本地配置文件。")
    }
    return AIChatQuickSetupView(
      existingPreset: target.canChooseProvider ? nil : target.connection.config,
      storageHint: storageHint,
      siteNames: target.sites.values.sorted(),
      remoteEnabled: ai.isRemoteAIEnabled,
      setUp: { config, key, authorized, enableRemote in
        let outcome = await ai.setUpChatConnection(
          target: target, config: config, apiKey: key,
          allowSharing: authorized, enableRemoteAI: enableRemote)
        switch outcome {
        case .connected: return nil
        case .interrupted:
          return String(localized: "连接、凭据或授权状态已变化，请重新确认。")
        case .probeFailed:
          return config.requiresAPIKey
            ? String(localized: "连接失败，请核对 API Key、模型 ID 和网络后重试。")
            : String(localized: "连接失败，请确认本机服务已启动并加载所选模型。")
        case .saveFailed:
          return String(localized: "探测成功，但未能保存连接或密钥。请在 AI 设置中检查。")
        }
      },
      openSettings: openAICredentialsSettings
    )
    .id(target)
  }

  private var inspectorContent: some View {
    VStack(spacing: 0) {
      inspectorHeader

      if let retry = pendingCitationBacklinkRetry,
        retry.matches(
          draftID: inspectorDraft?.id,
          conversationID: state.conversation?.conversationID
        )
      {
        HStack(spacing: 8) {
          Label(String(localized: "正文已更新，资料引用尚未保存"), systemImage: "exclamationmark.triangle")
            .font(.workbenchSupporting)
            .foregroundStyle(.workbenchSecondary)
          Spacer(minLength: 6)
          Button(String(localized: "重试保存")) {
            retryCitationBacklinks(retry)
          }
          .controlSize(.small)
        }
        .padding(.horizontal, WorkbenchSpacing.content)
        .padding(.vertical, WorkbenchSpacing.control)
        .background(WorkbenchTheme.warning.opacity(0.1))
      }

      Divider()

      let setup = quickSetupTarget
      let inspectorState = state
      let latest = inspectorState.conversation?.messages.last
      ScrollViewReader { proxy in
        ZStack(alignment: .bottomTrailing) {
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              if let setup {
                quickSetup(setup)
              } else {
                if shouldShowConnectionBlocker, !isAIKeyMissing {
                  connectionBlockerBanner
                }
                AIChatContextInspectorContent(
                  state: inspectorState,
                  actions: actions,
                  isAIKeyMissing: isAIKeyMissing,
                  configureAIConnection: openAICredentialsSettings,
                  onStreamingUpdate: { id in scheduleLatestMessageScroll(to: id, using: proxy) }
                )
              }
            }
            .padding(WorkbenchSpacing.content)
          }
          .defaultScrollAnchor(setup == nil ? .bottom : .top)
          .simultaneousGesture(
            DragGesture(minimumDistance: 2).onChanged { _ in
              latestMessageScroll.cancel()
              isPinnedToLatestMessage = AIChatScrollPinningPolicy.isPinnedAfterUserDrag()
            }
          )
          .onAppear {
            scrollToLatestMessage(using: proxy)
          }
          .onChange(of: latest?.id) { _, id in
            latestMessageScroll.cancel()
            scheduleLatestMessageScroll(to: id, using: proxy)
          }
          .onChange(of: latest?.content) { _, _ in
            scheduleLatestMessageScroll(to: latest?.id, using: proxy)
          }
          .onChange(of: visibleMessageLimit) { _, _ in
            guard let anchor = messageAnchorToPreserve else { return }
            DispatchQueue.main.async {
              proxy.scrollTo(anchor, anchor: .top)
              messageAnchorToPreserve = nil
            }
          }

          if AIChatScrollPinningPolicy.shouldShowReturnToLatest(
            isPinnedToLatest: isPinnedToLatestMessage,
            hasLatestMessage: latest != nil
          ) {
            Button {
              scrollToLatestMessage(using: proxy)
            } label: {
              Label(String(localized: "回到最新消息"), systemImage: "arrow.down.to.line")
            }
            .workbenchProminentActionStyle()
            .controlSize(.small)
            .padding(WorkbenchSpacing.content)
            .accessibilityIdentifier("ai-chat-return-to-latest")
          }
        }
      }

      Divider()

      messageComposer
    }
    .workbenchGlassContainer(material: .thinMaterial, drawsBorder: false)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("AI 助手")
  }

  private var inspectorSelectionContent: some View {
    inspectorContent
      .onAppear {
        ensureInspectorSurfaceConversationSelection()
        pruneInvalidChatImageAttachmentSelection()
        refreshCurrentChatKeyAvailability()
        synchronizeChatDraftWithSelection()
        applyPendingQuickPrompt()
        focusComposerIfAvailable()
      }
      .onChange(of: selectedDraftID) { _, draftID in
        chatState.setObservedDraftID(draftID)
        if ai.chatContextMode != .general {
          surfaceState.selectedConversationID = nil
        }
        ensureInspectorSurfaceConversationSelection()
        synchronizeChatDraftWithSelection()
        pruneInvalidChatImageAttachmentSelection()
        applyPendingQuickPrompt()
      }
      .onDisappear {
        handleInspectorSurfaceDisappearance()
      }
      .onChange(of: inspectorDraft?.id) { _, _ in
        if ai.chatContextMode != .general {
          surfaceState.selectedConversationID = nil
        }
        ensureInspectorSurfaceConversationSelection()
        synchronizeChatDraftWithSelection()
        pruneInvalidChatImageAttachmentSelection()
        applyPendingQuickPrompt()
      }
      .onChange(of: inspectorDraft?.attachments) { _, _ in
        pruneInvalidChatImageAttachmentSelection()
      }
      .onChange(of: ai.pendingQuickPromptRequest?.id) { _, _ in
        applyPendingQuickPrompt()
      }
      .onChange(of: surfaceState.selectedConversationID) { _, _ in
        applyPendingQuickPrompt()
      }
      .onChange(of: state.conversation?.conversationID) { _, _ in
        applyPendingQuickPrompt()
      }
  }

  private var inspectorConnectionContent: some View {
    inspectorSelectionContent
      .onChange(of: currentChatConnectionProfile?.id) { _, _ in
        refreshCurrentChatKeyAvailability()
      }
      .onChange(of: isAIKeyMissing) { _, isMissing in
        if !isMissing {
          focusComposerIfAvailable()
        }
      }
      .onChange(of: ai.chatDraftID) { _, _ in
        visibleMessageLimit = 8
        isPinnedToLatestMessage = true
      }
      .onChange(of: ai.chatContextMode) { _, mode in
        synchronizeInspectorConversationForContextMode(mode)
        pruneInvalidChatImageAttachmentSelection()
        applyPendingQuickPrompt()
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) {
        _ in refreshCurrentChatKeyAvailability()
      }

  }

  private var inspectorLifecycleContent: some View {
    inspectorConnectionContent
      .onChange(of: ai.activeChatConversationID) { _, _ in
        if ai.chatContextMode != .general {
          synchronizeInspectorSurfaceWithActiveConversation()
        }
        visibleMessageLimit = 8
        isPinnedToLatestMessage = true
      }
      .onChange(of: ai.activeGeneralChatConversationID) { _, _ in
        if ai.chatContextMode == .general {
          synchronizeInspectorSurfaceWithActiveConversation()
        }
        visibleMessageLimit = 8
        isPinnedToLatestMessage = true
      }
      .onChange(of: ai.chatMessages.count) { _, count in
        if count == 0 {
          visibleMessageLimit = 8
        }
      }
  }

  var body: some View {
    inspectorLifecycleContent
      .sheet(item: $draftDiffPreview) { preview in
        AIChatDraftDiffPreviewSheet(preview: preview) {
          applyDraftDiffPreview(preview)
        }
      }
      .sheet(isPresented: $isModelQuickSwitchPresented) {
        AIChatModelQuickSwitchSheet(
          ai: ai,
          chatState: chatState,
          draft: inspectorDraft,
          generalConversationID: displayedGeneralConversation?.id
        )
      }
      .confirmationDialog(
        String(localized: "重新生成可能重复计费"),
        isPresented: $isPartialRetryConfirmationPresented,
        titleVisibility: .visible
      ) {
        Button(String(localized: "仍要重新生成"), role: .destructive) {
          retryLastFailedReply(confirmingPossibleDuplicateCharge: true)
        }
        Button("取消", role: .cancel) {}
      } message: {
        Text("继续将移除当前未完成的回复并重新生成，可能消耗额外配额。")
      }
      .confirmationDialog(
        String(localized: "允许发送到远程 AI？"),
        isPresented: $isDataSharingConsentConfirmationPresented,
        titleVisibility: .visible
      ) {
        Button(String(localized: "同意并发送")) {
          grantPendingDataSharingConsentAndSubmit()
        }
        Button("取消", role: .cancel) {
          clearPendingDataSharingConsent()
        }
      } message: {
        if let presentation = pendingDataSharingConsentPresentation {
          Text(
            "将把本次消息及所选上下文发送到 \(presentation.providerName)（\(presentation.destination)）。同意后，该目的地后续可直接使用；你可随时在设置中撤销。"
          )
        }
      }
  }

  private func handleInspectorSurfaceDisappearance() {
    latestMessageScroll.cancel()
    _ = operationSession.handle(
      .transientSurfaceDisappearance,
      forwardingTo: cancelChatReply(ownerToken:)
    )
  }

  private func cancelChatReply(ownerToken: UUID) {
    ai.cancelChatReply(expectedOwnerToken: ownerToken)
  }

  var writingPresetButton: some View {
    let siteID = chatState.writingSiteID
    let conversation = inspectorSurfaceConversationID
    return Button {
      showsWritingPresets.toggle()
    } label: {
      Image(systemName: "text.book.closed")
        .frame(width: 20, height: 20)
        .contentShape(Rectangle())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
    .disabled(isComposerInputUnavailable)
    .help(String(localized: "写作预设与范例"))
    .accessibilityLabel("写作预设与范例")
    .accessibilityIdentifier("ai-writing-presets")
    .popover(isPresented: $showsWritingPresets) {
      let current = chatState.writingPreferences(for: siteID)
      AIChatWritingPresets(
        items: current.presets.map {
          .init(name: $0.name, instruction: $0.instruction, example: $0.example)
        },
        save: { updated in
          guard conversation == inspectorSurfaceConversationID else { return false }
          return chatState.saveWritingPresets(
            updated.map { .init(name: $0.name, instruction: $0.instruction, example: $0.example) },
            for: siteID, revision: current.revision)
        },
        insert: { instruction, example in
          guard !isComposerInputUnavailable, siteID == chatState.writingSiteID,
            conversation == inspectorSurfaceConversationID
          else { return }
          var parts = [inputText, instruction]
          if !example.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(String(localized: "参考范例") + "\n" + example)
          }
          setInputText(parts.filter { !$0.isEmpty }.joined(separator: "\n\n"))
          showsWritingPresets = false
          isComposerFocused = true
        }
      )
      .id(siteID)
    }
    .onChange(of: siteID) { _, _ in showsWritingPresets = false }
    .onChange(of: conversation) { _, _ in showsWritingPresets = false }
  }

  var inspectorDraft: ArticleDraft? {
    AIChatInspectorDraftResolver.resolve(
      selectedDraftID: selectedDraftID,
      usesWindowDraftSelection: usesWindowDraftSelection,
      ai: ai
    )
  }
}
