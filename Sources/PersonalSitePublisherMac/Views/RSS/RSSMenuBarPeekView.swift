import PublishingKnowledgeCore
import SwiftUI

struct RSSMenuBarPeekItem: Equatable, Identifiable, Sendable {
  let id: String
  let feedID: UUID
  let title: String
  let feedTitle: String
  let publishedAt: Date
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
        publishedAt: header.publishedAt ?? header.fetchedAt
      )
    }
    return (max(store.unreadCount, items.count), items)
  }
}

struct RSSMenuBarPeekView: View {
  let rssStore: RSSReaderStore?
  let openWorkbench: () -> Void
  let enqueueShortcut: (WorkbenchShortcutRequest) -> Void
  let quickCapture: ((String, Bool) -> Bool)?

  init(
    rssStore: RSSReaderStore?,
    openWorkbench: @escaping () -> Void,
    enqueueShortcut: @escaping (WorkbenchShortcutRequest) -> Void = {
      WorkbenchShortcutCoordinator.shared.enqueue($0)
    },
    quickCapture: ((String, Bool) -> Bool)? = nil
  ) {
    self.rssStore = rssStore
    self.openWorkbench = openWorkbench
    self.enqueueShortcut = enqueueShortcut
    self.quickCapture = quickCapture
  }

  var body: some View {
    if let rssStore {
      RSSMenuBarPeekContent(
        rssStore: rssStore,
        openWorkbench: openWorkbench,
        enqueueShortcut: enqueueShortcut,
        quickCapture: quickCapture
      )
    } else {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        Text("RSS 未读速览")
          .font(.workbenchHeadline)
        Text("请先在主窗口完成数据文件夹设置。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Button("打开主窗口", action: openWorkbench)
          .buttonStyle(.bordered)
          .accessibilityIdentifier("rss-menu-bar-unavailable-open")
      }
      .padding(WorkbenchSpacing.card)
      .frame(width: 300)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("rss-menu-bar-peek-unavailable")
    }
  }
}

struct RSSMenuBarPeekContent: View {
  @ObservedObject var rssStore: RSSReaderStore
  let openWorkbench: () -> Void
  let enqueueShortcut: (WorkbenchShortcutRequest) -> Void
  let quickCapture: ((String, Bool) -> Bool)?
  @State private var quickNoteText = ""
  @State private var quickNoteIsPrivate = false
  @State private var quickCaptureFeedback: (message: String, isError: Bool)?

  var body: some View {
    let summary = RSSMenuBarPeekPresentation.unreadSummary(in: rssStore)
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      if let quickCapture {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          HStack(spacing: WorkbenchSpacing.tight) {
            TextField("1 秒速记微笔记…", text: $quickNoteText)
              .textFieldStyle(.roundedBorder)
              .accessibilityLabel("速记微笔记")
              .onSubmit {
                submitQuickCapture(using: quickCapture)
              }
              .onChange(of: quickNoteText) { _, newValue in
                if !newValue.isEmpty { quickCaptureFeedback = nil }
              }
              .accessibilityIdentifier("rss-menu-bar-quick-note-input")
            Toggle("私密", isOn: $quickNoteIsPrivate)
              .toggleStyle(.checkbox)
              .font(.workbenchMetadata)
              .accessibilityIdentifier("rss-menu-bar-quick-note-private")
            Button("记入") {
              submitQuickCapture(using: quickCapture)
            }
            .workbenchProminentActionStyle()
            .disabled(quickNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("rss-menu-bar-quick-note-submit")
          }
          if let feedback = quickCaptureFeedback {
            Text(feedback.message)
              .font(.workbenchMetadata)
              .foregroundStyle(feedback.isError ? WorkbenchTheme.risk : WorkbenchTheme.success)
              .accessibilityIdentifier("rss-menu-bar-quick-note-feedback")
          }
        }
        Divider()
      }

      HStack(spacing: WorkbenchSpacing.control) {
        Text("RSS 未读速览")
          .font(.workbenchHeadline)
        Text(String(format: String(localized: "%lld 篇未读"), Int64(summary.totalUnreadCount)))
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Spacer()
        Button {
          Task { await rssStore.refreshAll() }
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.borderless)
        .disabled(rssStore.isRefreshing)
        .help("刷新全部订阅")
        .accessibilityLabel("刷新全部 RSS 订阅")
        .accessibilityIdentifier("rss-menu-bar-refresh")
      }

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
                onMarkRead: { rssStore.markRead(item.id) }
              )
            }
          }
        }
        .frame(maxHeight: 280)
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
          .buttonStyle(.borderless)
          .accessibilityIdentifier("rss-menu-bar-open-workbench")
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(width: 340)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-menu-bar-peek-view")
  }

  func openArticle(_ item: RSSMenuBarPeekItem) {
    enqueueShortcut(.openRSSArticle(articleID: item.id, feedID: item.feedID))
    openWorkbench()
  }

  func openRSSSection() {
    enqueueShortcut(.openRSSArticle(articleID: nil, feedID: nil))
    openWorkbench()
  }

  private func submitQuickCapture(using capture: (String, Bool) -> Bool) {
    let text = quickNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    if capture(text, quickNoteIsPrivate) {
      quickNoteText = ""
      quickCaptureFeedback = (String(localized: "已保存速记。"), false)
    } else {
      quickCaptureFeedback = (String(localized: "速记保存失败，请在主窗口检查仓库状态。"), true)
    }
  }
}

private struct RSSMenuBarPeekRow: View {
  let item: RSSMenuBarPeekItem
  let onOpen: () -> Void
  let onMarkRead: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
      Button(action: onOpen) {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text(item.title)
            .font(.workbenchBody.weight(.medium))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
          HStack(spacing: WorkbenchSpacing.tight) {
            Text(item.feedTitle)
            Text(RSSArticleDatePresentation.string(for: item.publishedAt, now: Date()))
          }
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .buttonStyle(.borderless)
      .accessibilityIdentifier("rss-menu-bar-item-\(item.id)")

      Button(action: onMarkRead) {
        Image(systemName: "checkmark.circle")
      }
      .buttonStyle(.borderless)
      .help("标为已读")
      .accessibilityLabel("标为已读：\(item.title)")
      .accessibilityIdentifier("rss-menu-bar-mark-read-\(item.id)")
    }
    .padding(.vertical, WorkbenchSpacing.tight)
  }
}

@MainActor
struct RSSMenuBarPeekScene: Scene {
  @WorkspaceModuleVisibilityStorage private var moduleVisibility
  @ObservedObject var coordinator: WorkbenchLaunchCoordinator
  let accentPalette: WorkbenchAccentPalette
  @Binding var isInserted: Bool
  let openWorkbench: () -> Void

  var body: some Scene {
    MenuBarExtra(
      String(localized: "RepoPress RSS"),
      systemImage: "dot.radiowaves.left.and.right",
      isInserted: RSSMenuBarPeekInsertionBinding.effective(
        preference: $isInserted,
        isModuleEnabled: moduleVisibility.rssEnabled
      )
    ) {
      RSSMenuBarPeekView(
        rssStore: coordinator.rssStore,
        openWorkbench: openWorkbench,
        quickCapture: coordinator.store.map { store in
          { body, isPrivate in
            store.captureQuickNote(
              bodyMarkdown: body,
              isPrivate: isPrivate,
              selectCreatedDraft: false
            ) != nil
          }
        }
      )
      .workbenchTypography()
      .tint(accentPalette.tint)
    }
    .menuBarExtraStyle(.window)
  }
}

/// MenuBarExtra may echo its current insertion state while reconciling scenes.
/// Do not write that unchanged value back to AppStorage: a defaults notification
/// can invalidate the containing scenes and cause another reconciliation.
@MainActor
enum RSSMenuBarPeekInsertionBinding {
  static func idempotent(_ source: Binding<Bool>) -> Binding<Bool> {
    effective(preference: source, isModuleEnabled: true)
  }

  static func effective(
    preference: Binding<Bool>,
    isModuleEnabled: Bool
  ) -> Binding<Bool> {
    Binding(
      get: { isModuleEnabled && preference.wrappedValue },
      set: { requested in
        guard isModuleEnabled, preference.wrappedValue != requested else { return }
        preference.wrappedValue = requested
      })
  }
}
