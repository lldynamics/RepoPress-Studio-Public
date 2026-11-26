import PublishingAICore
import SwiftUI

enum AIDataSharingConsentSectionMode: Equatable {
  case unconfigured
  case local
  case remote(isGranted: Bool)
  init(presentation: AIDataSharingConsentPresentation) {
    switch presentation.destinationState {
    case .unconfigured:
      self = .unconfigured
    case .local:
      self = .local
    case .remote:
      self = .remote(isGranted: presentation.isGranted)
    }
  }
}

struct AIDataSharingConsentSection: View {
  let presentation: AIDataSharingConsentPresentation
  let setRemoteAIEnabled: (Bool) -> Void
  let grantConsent: () -> Void
  let revokeConsent: () -> Void
  let connectionIdentity: String
  let promptRequestID: UUID?
  @State private var isRevocationConfirmationPresented = false
  @State private var pendingConsent: AIConnectionConsentRequest?

  init(
    presentation: AIDataSharingConsentPresentation,
    setRemoteAIEnabled: @escaping (Bool) -> Void,
    grantConsent: @escaping () -> Void,
    revokeConsent: @escaping () -> Void,
    connectionIdentity: String = "",
    promptRequestID: UUID? = nil
  ) {
    self.presentation = presentation
    self.setRemoteAIEnabled = setRemoteAIEnabled
    self.grantConsent = grantConsent
    self.revokeConsent = revokeConsent
    self.connectionIdentity = connectionIdentity
    self.promptRequestID = promptRequestID
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      switch AIDataSharingConsentSectionMode(presentation: presentation) {
      case .remote(let isGranted):
        HStack(alignment: .center, spacing: WorkbenchSpacing.control) {
          Label(
            isGranted ? "已允许发送" : "首次使用需要授权",
            systemImage: isGranted ? "checkmark.shield.fill" : "hand.raised.fill"
          )
          .foregroundStyle(isGranted ? WorkbenchTheme.success : WorkbenchTheme.secondaryText)
          Text(presentation.destination)
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
          Spacer(minLength: WorkbenchSpacing.tight)
          if !isGranted {
            Button("启用此 AI 服务…", action: requestConsentReview)
              .accessibilityIdentifier("settings-ai-review-consent")
          }
        }
        DisclosureGroup("数据发送与隐私") {
          Toggle("允许远程 AI", isOn: remoteAIEnabledBinding)
            .accessibilityIdentifier("settings-ai-remote-master-switch")
          Text(remoteAIEnabledDescription)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          AIConnectionConsentDetails(presentation: presentation)
          if presentation.hasDestinationGrant {
            Button("撤销授权", role: .destructive) {
              isRevocationConfirmationPresented = true
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("settings-ai-revoke-consent")
          }
        }
        .disclosureGroupStyle(
          WorkbenchDisclosureGroupStyle(toggleIdentifier: "settings-ai-privacy"))
      case .local:
        Label("本地模型无需远程授权，内容只发送到这台 Mac。", systemImage: "desktopcomputer")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      case .unconfigured:
        Label("请先填写服务地址，再确认数据接收方。", systemImage: "gearshape")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("settings-ai-inline-consent")
    .onChange(of: promptRequestID) { _, requestID in
      if requestID != nil { requestConsentReview() }
    }
    .onChange(of: connectionIdentity) { _, _ in
      pendingConsent = nil
      isRevocationConfirmationPresented = false
    }
    .onChange(of: presentation) { _, _ in
      if let pendingConsent,
        !pendingConsent.matches(identity: connectionIdentity, presentation: presentation)
      {
        self.pendingConsent = nil
      }
    }
    .sheet(item: $pendingConsent) { request in
      AIConnectionConsentConfirmation(
        request: request,
        onConfirm: {
          guard request.matches(identity: connectionIdentity, presentation: presentation) else {
            pendingConsent = nil
            return
          }
          pendingConsent = nil
          enableRemoteAIAndGrant()
        },
        onCancel: { pendingConsent = nil }
      )
    }
    .confirmationDialog(
      "撤销 \(presentation.providerName) 的 AI 数据发送授权？",
      isPresented: $isRevocationConfirmationPresented,
      titleVisibility: .visible
    ) {
      Button("撤销授权", role: .destructive) { revokeConsent() }
        .accessibilityIdentifier("settings-ai-revoke-consent-confirm")
      Button("取消", role: .cancel) {}
    } message: {
      Text("撤销后，测试连接、AI 对话、写作建议和图片文案等功能都会停止发送请求，直到你再次明确同意。")
    }
  }

  private func requestConsentReview() {
    pendingConsent = AIConnectionConsentRequest.make(
      identity: connectionIdentity, presentation: presentation)
  }

  /// A review is not a grant. Only the explicit confirmation reaches this action.
  func enableRemoteAIAndGrant() {
    setRemoteAIEnabled(true)
    grantConsent()
  }

  private var remoteAIEnabledBinding: Binding<Bool> {
    Binding(
      get: { presentation.isRemoteAIEnabled },
      set: { setRemoteAIEnabled($0) }
    )
  }

  private var remoteAIEnabledDescription: String {
    presentation.isRemoteAIEnabled
      ? String(localized: "远程 AI 总闸已开启；逐服务授权仍单独生效。关闭后不会发送远程请求，原有逐服务授权会保留。")
      : String(localized: "远程 AI 总闸已关闭；不会发送任何远程请求。逐服务授权会保留，重新开启后恢复；本地回环 AI 不受影响。")
  }
}
