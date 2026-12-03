import AppKit
import PublishingKnowledgeCore
import SwiftUI

struct RSSMenuBarPeekItem: Equatable, Identifiable, Sendable {
  let id: String
  let feedID: UUID
  let title: String
  let feedTitle: String
  let publishedAt: Date
  let link: URL?
  let isStarred: Bool

  init(
    id: String,
    feedID: UUID,
    title: String,
    feedTitle: String,
    publishedAt: Date,
    link: URL? = nil,
    isStarred: Bool = false
  ) {
    self.id = id
    self.feedID = feedID
    self.title = title
    self.feedTitle = feedTitle
    self.publishedAt = publishedAt
    self.link = link
    self.isStarred = isStarred
  }
}

enum RSSMenuBarPeekPresentation {
  @MainActor
  static func unreadSummary(
    in store: RSSReaderStore,
    limit: Int = 8
  ) -> (totalUnreadCount: Int, items: [RSSMenuBarPeekItem]) {
    let feedsByID = Dictionary(uniqueKeysWithValues: store.feeds.map { ($0.id, $0) })
    let topUnread = store.topUnmutedUnreadHeaders(limit: limit)
    let items = topUnread.map { header in
      RSSMenuBarPeekItem(
        id: header.id,
        feedID: header.feedID,
        title: header.title,
        feedTitle: feedsByID[header.feedID]?.displayTitle ?? String(localized: "未命名订阅"),
        publishedAt: header.publishedAt ?? header.fetchedAt,
        link: header.link,
        isStarred: header.isStarred
      )
    }
    return (max(store.unreadCount, items.count), items)
  }

  static func badgeText(for unreadCount: Int) -> String? {
    guard unreadCount > 0 else { return nil }
    return unreadCount > 99 ? "99+" : "\(unreadCount)"
  }

  static func detectedClipboardURL(from pasteboard: NSPasteboard?) -> URL? {
    guard
      let raw = pasteboard?.string(forType: .string)?
        .trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty,
      raw.count <= 2_048,
      !raw.contains(where: \.isNewline),
      let components = URLComponents(string: raw),
      let scheme = components.scheme?.lowercased(),
      scheme == "http" || scheme == "https" || scheme == "feed",
      let host = components.host, !host.isEmpty,
      let url = components.url
    else {
      return nil
    }
    return url
  }
}

struct RSSMenuBarStatusLabel: View {
  let rssStore: RSSReaderStore?

  var body: some View {
    if let rssStore {
      RSSMenuBarObservedStatusLabel(rssStore: rssStore)
    } else {
      Label(String(localized: "RepoPress RSS"), systemImage: "dot.radiowaves.left.and.right")
    }
  }
}

private struct RSSMenuBarObservedStatusLabel: View {
  @ObservedObject var rssStore: RSSReaderStore

  var body: some View {
    let unread = rssStore.unreadCount
    if let badge = RSSMenuBarPeekPresentation.badgeText(for: unread) {
      HStack(spacing: 2) {
        Image(systemName: "dot.radiowaves.left.and.right")
        Text(verbatim: badge)
          .font(.workbenchMetadata.monospacedDigit())
      }
      .accessibilityLabel(Text("RepoPress RSS"))
      .accessibilityValue(
        Text(String(format: String(localized: "%lld 篇未读"), Int64(unread))))
    } else {
      Label(String(localized: "RepoPress RSS"), systemImage: "dot.radiowaves.left.and.right")
    }
  }
}

struct RSSMenuBarPeekView: View {
  @Environment(\.dismiss) private var dismiss
  let rssStore: RSSReaderStore?
  let openWorkbench: () -> Void
  let enqueueShortcut: (WorkbenchShortcutRequest) -> Void
  let quickCapture: ((String, Bool) -> Bool)?
  let quickCaptureWithID: ((String, Bool) -> UUID?)?
  let openExternalURL: (URL) -> Bool
  let pasteboard: NSPasteboard?

  init(
    rssStore: RSSReaderStore?,
    openWorkbench: @escaping () -> Void,
    enqueueShortcut: @escaping (WorkbenchShortcutRequest) -> Void = {
      WorkbenchShortcutCoordinator.shared.enqueue($0)
    },
    quickCapture: ((String, Bool) -> Bool)? = nil,
    quickCaptureWithID: ((String, Bool) -> UUID?)? = nil,
    openExternalURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
    pasteboard: NSPasteboard? = nil
  ) {
    self.rssStore = rssStore
    self.openWorkbench = openWorkbench
    self.enqueueShortcut = enqueueShortcut
    self.quickCapture = quickCapture
    self.quickCaptureWithID = quickCaptureWithID
    self.openExternalURL = openExternalURL
    self.pasteboard = pasteboard
  }

  var body: some View {
    if let rssStore {
      RSSMenuBarPeekContent(
        rssStore: rssStore,
        openWorkbench: {
          dismiss()
          openWorkbench()
        },
        enqueueShortcut: enqueueShortcut,
        quickCapture: resolvedCaptureClosure,
        openExternalURL: { url in
          let opened = openExternalURL(url)
          if opened { dismiss() }
          return opened
        },
        pasteboard: pasteboard
      )
    } else {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        Text("RSS 未读速览")
          .font(.workbenchHeadline)
        Text("请先在主窗口完成数据文件夹设置。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Button("打开主窗口") {
          dismiss()
          openWorkbench()
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("rss-menu-bar-unavailable-open")
      }
      .padding(WorkbenchSpacing.card)
      .frame(width: min(420, (300 * WorkbenchTextScale.current).rounded()))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("rss-menu-bar-peek-unavailable")
    }
  }

  private var resolvedCaptureClosure: ((String, Bool) -> (saved: Bool, createdID: UUID?))? {
    if let quickCaptureWithID {
      return { text, isPrivate in
        let id = quickCaptureWithID(text, isPrivate)
        return (id != nil, id)
      }
    }
    if let quickCapture {
      return { text, isPrivate in
        (quickCapture(text, isPrivate), nil)
      }
    }
    return nil
  }
}

struct RSSMenuBarPeekContent: View {
  @ObservedObject var rssStore: RSSReaderStore
  let openWorkbench: () -> Void
  let enqueueShortcut: (WorkbenchShortcutRequest) -> Void
  let quickCapture: ((String, Bool) -> (saved: Bool, createdID: UUID?))?
  let openExternalURL: (URL) -> Bool
  let pasteboard: NSPasteboard?
  @State private var quickNoteText = ""
  @State private var quickNoteIsPrivate = false
  @State private var quickCaptureFeedback: (message: String, isError: Bool, createdID: UUID?)?
  @State private var feedbackDismissTask: Task<Void, Never>?
  @State private var didBatchMarkReadInPeek = false
  @State private var clipboardURL: URL?

  var body: some View {
    let summary = RSSMenuBarPeekPresentation.unreadSummary(in: rssStore)
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      if let quickCapture {
        quickCaptureSection(using: quickCapture)
        Divider()
      }

      if let clipboardURL {
        clipboardQuickBar(for: clipboardURL)
        Divider()
      }

      headerBar(summary: summary)

      Divider()

      if summary.items.isEmpty {
        Text("暂无未读文章")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
          .padding(.vertical, WorkbenchSpacing.card)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
            ForEach(summary.items) { item in
              RSSMenuBarPeekRow(
                item: item,
                onOpen: { openArticle(item) },
                onOpenWeb: item.link.map { link in
                  {
                    if openExternalURL(link) {
                      rssStore.markRead(item.id)
                    }
                  }
                },
                onToggleStar: { rssStore.toggleStarred(item.id) },
                onMarkRead: { rssStore.markRead(item.id) }
              )
            }
          }
        }
        .frame(maxHeight: 300)
      }

      Divider()

      HStack {
        Button("打开 RSS 阅读") {
          openRSSSection()
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("rss-menu-bar-open-rss")
        Spacer()
        Button("打开主窗口", action: openWorkbench)
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .accessibilityIdentifier("rss-menu-bar-open-workbench")
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(width: min(460, (360 * WorkbenchTextScale.current).rounded()))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-menu-bar-peek-view")
    .onAppear {
      clipboardURL = RSSMenuBarPeekPresentation.detectedClipboardURL(from: pasteboard)
    }
    .onDisappear {
      feedbackDismissTask?.cancel()
    }
  }

  private func quickCaptureSection(
    using capture: @escaping (String, Bool) -> (saved: Bool, createdID: UUID?)
  ) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      TextField("1 秒速记微笔记…", text: $quickNoteText, axis: .vertical)
        .lineLimit(1...4)
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel("速记微笔记")
        .onSubmit {
          submitQuickCapture(using: capture)
        }
        .onChange(of: quickNoteText) { _, newValue in
          if !newValue.isEmpty { quickCaptureFeedback = nil }
        }
        .accessibilityIdentifier("rss-menu-bar-quick-note-input")

      HStack(spacing: WorkbenchSpacing.control) {
        Toggle("私密", isOn: $quickNoteIsPrivate)
          .toggleStyle(.checkbox)
          .font(.workbenchMetadata)
          .accessibilityIdentifier("rss-menu-bar-quick-note-private")
        Spacer()
        Button("记入") {
          submitQuickCapture(using: capture)
        }
        .workbenchProminentActionStyle()
        .controlSize(.small)
        .disabled(quickNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("rss-menu-bar-quick-note-submit")
      }

      if let feedback = quickCaptureFeedback {
        HStack(spacing: WorkbenchSpacing.control) {
          Text(feedback.message)
            .font(.workbenchMetadata)
            .foregroundStyle(feedback.isError ? WorkbenchTheme.risk : WorkbenchTheme.success)
            .accessibilityIdentifier("rss-menu-bar-quick-note-feedback")
          Spacer()
          if let createdID = feedback.createdID {
            Button("在主窗口打开") {
              enqueueShortcut(.openArticle(createdID))
              openWorkbench()
            }
            .buttonStyle(.borderless)
            .font(.workbenchMetadata)
            .accessibilityIdentifier("rss-menu-bar-open-captured-note")
          }
        }
      }
    }
  }

  private func clipboardQuickBar(for url: URL) -> some View {
    let host = url.host ?? url.absoluteString
    let isFeedScheme = url.scheme?.lowercased() == "feed"
    return HStack(spacing: WorkbenchSpacing.control) {
      Image(systemName: "link")
        .font(.system(size: WorkbenchIconSize.inline))
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)
      Text(verbatim: host)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer(minLength: WorkbenchSpacing.tight)
      Button("订阅源") {
        enqueueShortcut(.subscribeRSSFeed(url))
        openWorkbench()
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .accessibilityIdentifier("rss-menu-bar-clipboard-subscribe")

      if !isFeedScheme {
        Button("剪藏网页") {
          enqueueShortcut(.saveWeb(url: url, title: nil))
          openWorkbench()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("rss-menu-bar-clipboard-save-web")
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-menu-bar-clipboard-bar")
  }

  private func headerBar(
    summary: (totalUnreadCount: Int, items: [RSSMenuBarPeekItem])
  ) -> some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Text("RSS 未读速览")
        .font(.workbenchHeadline)
      Text(String(format: String(localized: "%lld 篇未读"), Int64(summary.totalUnreadCount)))
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      Spacer()

      if didBatchMarkReadInPeek && rssStore.canUndoLastBatchRead {
        Button("撤销") {
          _ = rssStore.undoLastBatchRead()
          didBatchMarkReadInPeek = false
        }
        .buttonStyle(.borderless)
        .font(.workbenchMetadata)
        .accessibilityIdentifier("rss-menu-bar-undo-batch-read")
      } else if !summary.items.isEmpty {
        Button("全部已读") {
          let count = rssStore.markAllRead(articleIDs: Set(summary.items.map(\.id)))
          if count > 0 {
            didBatchMarkReadInPeek = true
          }
        }
        .buttonStyle(.borderless)
        .font(.workbenchMetadata)
        .help("将当前速览列表中的未读文章标为已读")
        .accessibilityIdentifier("rss-menu-bar-mark-all-read")
      }

      Button {
        Task { await rssStore.refreshAll() }
      } label: {
        if rssStore.isRefreshing {
          ProgressView()
            .controlSize(.small)
        } else {
          Image(systemName: "arrow.clockwise")
        }
      }
      .buttonStyle(.borderless)
      .disabled(rssStore.isRefreshing)
      .help("刷新全部订阅")
      .accessibilityLabel("刷新全部 RSS 订阅")
      .accessibilityIdentifier("rss-menu-bar-refresh")
    }
  }

  func openArticle(_ item: RSSMenuBarPeekItem) {
    enqueueShortcut(.openRSSArticle(articleID: item.id, feedID: item.feedID))
    openWorkbench()
  }

  func openRSSSection() {
    enqueueShortcut(.openRSSArticle(articleID: nil, feedID: nil))
    openWorkbench()
  }

  private func submitQuickCapture(
    using capture: (String, Bool) -> (saved: Bool, createdID: UUID?)
  ) {
    let text = quickNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    feedbackDismissTask?.cancel()
    let outcome = capture(text, quickNoteIsPrivate)
    if outcome.saved {
      quickNoteText = ""
      let createdID = outcome.createdID
      quickCaptureFeedback = (String(localized: "已保存速记。"), false, createdID)
      feedbackDismissTask = Task { @MainActor in
        do { try await Task.sleep(for: .seconds(4)) } catch { return }
        guard !Task.isCancelled else { return }
        if quickCaptureFeedback?.isError == false {
          quickCaptureFeedback = nil
        }
      }
    } else {
      quickCaptureFeedback = (String(localized: "速记保存失败，请在主窗口检查仓库状态。"), true, nil)
    }
  }
}
