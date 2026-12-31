import AppKit
import PublishingKnowledgeCore
import SwiftUI

struct RSSSidebarSmartViewsSection: View {
  let smartViews: [RSSSmartView]
  let onEditSmartView: (RSSSmartView) -> Void
  let onDeleteSmartView: (RSSSmartView) -> Void

  var body: some View {
    if !smartViews.isEmpty {
      Section("智能视图") {
        ForEach(smartViews) { view in
          Label(view.name, systemImage: view.iconName)
            .tag(RSSArticleScope.smartView(view.id))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(view.name)
            .contextMenu {
              Self.smartViewMenuItems(
                for: view,
                onEditSmartView: onEditSmartView,
                onDeleteSmartView: onDeleteSmartView
              )
            }
        }
      }
    }
  }

  @ViewBuilder
  static func smartViewMenuItems(
    for view: RSSSmartView,
    onEditSmartView: @escaping (RSSSmartView) -> Void,
    onDeleteSmartView: @escaping (RSSSmartView) -> Void
  ) -> some View {
    Button("编辑智能视图…") {
      onEditSmartView(view)
    }
    .accessibilityIdentifier("rss-smart-view-edit-\(view.id.uuidString)")
    if !view.isBuiltIn {
      Divider()
      Button("删除智能视图", role: .destructive) {
        onDeleteSmartView(view)
      }
      .accessibilityIdentifier("rss-smart-view-delete-\(view.id.uuidString)")
    }
  }
}

struct RSSSidebarFeedRow: View {
  @ObservedObject var store: RSSReaderStore
  let feed: RSSFeed
  let unreadCount: Int
  let now: Date
  let editFeedSettings: (RSSFeed) -> Void
  let editFeedAddress: (RSSFeed) -> Void
  let removeFeed: (RSSFeed) -> Void
  var onReportError: (String) -> Void = { _ in }

  var body: some View {
    let isRefreshing = store.refreshingFeedIDs.contains(feed.id)
    let health = feed.healthStatus(now: now)
    let status = Self.secondaryStatus(for: feed, now: now)

    HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        HStack(alignment: .firstTextBaseline, spacing: WorkbenchSpacing.tight) {
          RSSFeedIconView(
            source: .init(
              cachedFileURL: store.faviconURLByFeedID[feed.id], feedID: feed.id,
              cacheDirectory: store.mediaCacheDirectoryURL, updatedAt: feed.lastUpdatedAt),
            fallbackSystemImage: health.sidebarSystemImage,
            fallbackTint: health.sidebarTint
          )
          Text(feed.displayTitle)
            .lineLimit(2)
          if feed.isPinned {
            Image(systemName: "pin.fill")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .accessibilityHidden(true)
          }
          if feed.isVIP {
            Image(systemName: "bell.badge.fill")
              .font(.workbenchMetadata)
              .foregroundStyle(WorkbenchTheme.warning)
              .accessibilityHidden(true)
          }
          if feed.isPaused {
            Image(systemName: "pause.circle")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .accessibilityHidden(true)
          }
          Spacer(minLength: WorkbenchSpacing.tight)
          if unreadCount > 0 {
            Text(unreadCount.formatted())
              .font(.workbenchMetadata.monospacedDigit())
              .foregroundStyle(.workbenchSecondary)
              .accessibilityHidden(true)
          }
        }
        Text(status.text)
          .font(.workbenchMetadata)
          .foregroundStyle(status.isFailure ? WorkbenchTheme.risk : WorkbenchTheme.secondaryText)
          .lineLimit(2)
          .help(status.text)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .accessibilityLabel(feed.displayTitle)
      .accessibilityValue(
        RSSArticlePresentationSupport.feedAccessibilityValue(feed, unreadCount: unreadCount)
      )
    }
    .tag(RSSArticleScope.feed(feed.id))
    .contextMenu {
      feedContextMenuItems(isRefreshing: isRefreshing)
    }
  }

  @ViewBuilder
  func feedContextMenuItems(isRefreshing: Bool) -> some View {
    Button("刷新此订阅") {
      Task { await store.refresh(feedID: feed.id, force: true) }
    }
    .disabled(isRefreshing)
    .accessibilityIdentifier("rss-feed-context-refresh")
    Button("订阅设置…") {
      editFeedSettings(feed)
    }
    .accessibilityIdentifier("rss-feed-context-settings")
    Button(feed.isPinned ? "取消置顶" : "置顶订阅") {
      Self.togglePinned(for: feed, store: store, onReportError: onReportError)
    }
    .accessibilityIdentifier("rss-feed-context-pin")
    Divider()
    Button("复制订阅地址") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(feed.url.absoluteString, forType: .string)
    }
    .accessibilityIdentifier("rss-feed-context-copy-url")
    Button("修改订阅地址") {
      editFeedAddress(feed)
    }
    .accessibilityIdentifier("rss-feed-context-edit-url")
    Divider()
    Button("删除订阅", role: .destructive) {
      removeFeed(feed)
    }
    .accessibilityIdentifier("rss-feed-context-delete")
  }

  static func togglePinned(
    for feed: RSSFeed,
    store: RSSReaderStore,
    onReportError: (String) -> Void = { _ in }
  ) {
    do {
      try store.updateFeedMetadata(
        feedID: feed.id,
        customTitle: feed.customTitle,
        folder: feed.folder,
        isPinned: !feed.isPinned,
        isPaused: feed.isPaused,
        isMutedFromUnreadCounts: feed.isMutedFromUnreadCounts,
        isVIP: feed.isVIP,
        autoFullTextOverride: feed.autoFullTextOverride,
        autoTranslateOverride: feed.autoTranslateOverride,
        customRefreshIntervalMinutes: feed.customRefreshIntervalMinutes
      )
    } catch {
      onReportError(error.localizedDescription)
    }
  }

  static func secondaryStatus(
    for feed: RSSFeed,
    now: Date
  ) -> (text: String, isFailure: Bool) {
    if let issueMessage = feed.lastIssue?.userMessage ?? feed.lastError {
      let details = [
        issueMessage,
        retryDescription(for: feed, now: now),
        lastSuccessfulRefreshDescription(for: feed),
      ].compactMap { $0 }
      return (details.joined(separator: " · "), true)
    }
    if feed.isPaused {
      return (String(localized: "已暂停自动刷新"), false)
    }
    if let successDescription = lastSuccessfulRefreshDescription(for: feed) {
      return (successDescription, false)
    }
    return (String(localized: "尚未成功刷新"), false)
  }

  private static func lastSuccessfulRefreshDescription(for feed: RSSFeed) -> String? {
    guard let lastUpdatedAt = feed.lastUpdatedAt else { return nil }
    let formatted = lastUpdatedAt.formatted(
      .relative(presentation: .named, unitsStyle: .abbreviated)
    )
    return "上次成功刷新 \(formatted)"
  }

  private static func retryDescription(for feed: RSSFeed, now: Date) -> String? {
    if let issue = feed.lastIssue {
      switch issue.retryStrategy {
      case .requiresAction:
        return String(localized: "需要修改地址、证书或访问权限后再重试。")
      case .manual:
        return String(localized: "不会自动重试，可手动重试。")
      case .none:
        return nil
      case .automatic, .afterDate:
        break
      }
    }
    guard let retryAt = feed.nextRetryAt ?? feed.lastIssue?.retryAt else { return nil }
    if retryAt <= now {
      return String(localized: "已到重试时间，正在等待后台刷新。")
    }
    let exact = retryAt.formatted(date: .abbreviated, time: .shortened)
    return String(localized: "自动重试：\(exact)")
  }
}

extension RSSFeedHealthStatus {
  fileprivate var sidebarSystemImage: String {
    switch self {
    case .never: return "circle.dashed"
    case .healthy: return "checkmark.circle.fill"
    case .failing: return "exclamationmark.triangle.fill"
    case .backingOff: return "clock.arrow.circlepath"
    }
  }

  fileprivate var sidebarTint: Color {
    switch self {
    case .never: return WorkbenchTheme.secondaryText
    case .healthy: return WorkbenchTheme.success
    case .failing: return WorkbenchTheme.risk
    case .backingOff: return WorkbenchTheme.warning
    }
  }
}
