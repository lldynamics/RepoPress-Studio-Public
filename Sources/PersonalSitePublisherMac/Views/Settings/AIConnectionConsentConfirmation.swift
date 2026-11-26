import PublishingAICore
import SwiftUI

/// UI-only review state. Persistent grants remain owned by AIDataSharingConsentStore.
struct AIConnectionConsentRequest: Identifiable, Equatable {
  let id = UUID()
  let identity: String
  let presentation: AIDataSharingConsentPresentation

  static func contextIdentity(for connection: AIConnectionProfile) -> String {
    connection.id.uuidString + "|" + connection.config.dataSharingConsentIdentifier
  }

  static func needsReview(_ presentation: AIDataSharingConsentPresentation) -> Bool {
    presentation.requiresConsent && !presentation.isGranted
  }

  static func make(identity: String, presentation: AIDataSharingConsentPresentation)
    -> Self?
  {
    guard needsReview(presentation) else { return nil }
    return Self(identity: identity, presentation: presentation)
  }

  func matches(identity: String, presentation: AIDataSharingConsentPresentation) -> Bool {
    self.identity == identity && self.presentation == presentation && Self.needsReview(presentation)
  }
}

struct AIConnectionConsentDetails: View {
  let presentation: AIDataSharingConsentPresentation

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      LabeledContent("接收方", value: presentation.providerName)
      LabeledContent("发送地址", value: presentation.destination)
        .textSelection(.enabled)
      Text("发送内容：当你主动使用 AI 功能时，应用可能发送你的提示词、当前文章与站点上下文、已允许发送的资料库片段，以及你主动添加的图片。服务商会按其隐私政策处理这些内容。")
      Text("资料库中的“允许发送给远程 AI”是独立的逐条权限，默认关闭；只有资料权限和本处授权同时满足时，资料片段才会发送。")
      Text("同意会记住此服务与地址；切换模型不会重复询问。新增服务或更改地址后需要重新确认，可随时撤销。")
      Text(
        "保存后，应用会在此地址已获授权时自动获取模型列表；首次授权完成后也会获取一次。列表请求使用 API Key，不发送文章、图片或资料库。测试连接需你另行点击，可能消耗 API 额度。"
      )
    }
    .font(.workbenchBody)
  }
}

struct AIConnectionConsentConfirmation: View {
  let request: AIConnectionConsentRequest
  let onConfirm: () -> Void
  let onCancel: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      Label("启用此 AI 服务", systemImage: "hand.raised.fill")
        .font(.workbenchTitle2)
      AIConnectionConsentDetails(presentation: request.presentation)
      if !request.presentation.isRemoteAIEnabled {
        Text("确认会开启远程 AI 总开关，之前已同意的其他服务也将恢复可用。")
          .font(.workbenchBody)
          .foregroundStyle(WorkbenchTheme.warning)
      }
      HStack {
        Spacer()
        Button("暂不启用", role: .cancel, action: onCancel)
          .keyboardShortcut(.cancelAction)
        Button("同意并启用此 AI 服务", action: onConfirm)
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
          .accessibilityIdentifier("settings-ai-consent-confirm")
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(width: 540)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("settings-ai-consent-confirmation")
  }
}
