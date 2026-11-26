import PublishingKnowledgeCore
import SwiftUI

/// Keep the recovery action tied to the error type, never translated message text.
struct RSSFullTextFailurePresentation: Equatable {
  let message: String
  let isNetworkAccessDenied: Bool

  init(message: String) {
    self.message = message
    self.isNetworkAccessDenied = false
  }

  init(error: Error) {
    self.message = error.localizedDescription
    self.isNetworkAccessDenied = (error as? RSSReaderError) == .privateNetworkAccessDenied
  }

  var recoveryDestination: SettingsDestination? {
    isNetworkAccessDenied ? .rssNetwork : nil
  }

  var guidance: String {
    if isNetworkAccessDenied {
      return String(localized: "目标域名可能被代理或 DNS 映射到非公网地址。可前往 RSS 网络设置查看访问选项；仅在确认来源可信后允许内网访问。")
    }
    return String(localized: "部分网站可能启用了反爬虫拦截或动态渲染；若重试仍失败，建议直接在浏览器中打开。")
  }
}

struct RSSFullTextFailureBanner: View {
  let failure: RSSFullTextFailurePresentation
  let onRetry: () -> Void
  let onOpenOriginal: (() -> Void)?
  let onOpenNetworkSettings: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(
        String(format: String(localized: "提取全文失败：%@"), failure.message),
        systemImage: "exclamationmark.circle"
      )
      .font(.workbenchMetadata.weight(.medium))
      .foregroundStyle(WorkbenchTheme.risk)
      .fixedSize(horizontal: false, vertical: true)

      Text(failure.guidance)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)

      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) { recoveryActions }
        VStack(alignment: .leading, spacing: 6) { recoveryActions }
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.icon)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchTheme.risk.opacity(0.08),
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .stroke(WorkbenchTheme.risk.opacity(0.2), lineWidth: 1)
    }
  }

  @ViewBuilder
  private var recoveryActions: some View {
    if failure.recoveryDestination != nil {
      Button(String(localized: "打开 RSS 网络设置"), action: onOpenNetworkSettings)
        .accessibilityIdentifier("rss-open-network-settings")
    }
    Button(String(localized: "重试"), action: onRetry)
    if let onOpenOriginal {
      Button(String(localized: "在浏览器中打开原文"), action: onOpenOriginal)
    }
  }
}

extension RSSReaderPresentationState {
  func fullTextError(for articleID: String) -> RSSFullTextFailurePresentation? {
    fullTextErrorByArticleID[articleID]
  }
}

extension RSSReaderView {
  func openRSSNetworkSettings() {
    SettingsNavigation.present(
      destination: .rssNetwork,
      workspaceAction: settingsWorkspaceCommandAction
    ) {
      openSettings()
    }
  }
}
