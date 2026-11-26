import PublishingKnowledgeCore
import SwiftUI

enum RSSFeedTriStateOverride: String, CaseIterable, Identifiable {
  case followGlobal
  case enabled
  case disabled

  var id: String { rawValue }

  var title: String {
    switch self {
    case .followGlobal: String(localized: "跟随全局设置")
    case .enabled: String(localized: "始终开启")
    case .disabled: String(localized: "始终关闭")
    }
  }

  init(optionalBool: Bool?) {
    switch optionalBool {
    case nil: self = .followGlobal
    case true?: self = .enabled
    case false?: self = .disabled
    }
  }

  var optionalBool: Bool? {
    switch self {
    case .followGlobal: nil
    case .enabled: true
    case .disabled: false
    }
  }
}

struct RSSFeedSettingsDraft: Equatable {
  var customTitle: String
  var folder: String
  var isPinned: Bool
  var isPaused: Bool
  var isMutedFromUnreadCounts: Bool
  var isVIP: Bool
  var autoFullText: RSSFeedTriStateOverride
  var autoTranslate: RSSFeedTriStateOverride
  var customRefreshMinutes: Int

  init(feed: RSSFeed) {
    self.customTitle = feed.customTitle ?? ""
    self.folder = feed.folder ?? ""
    self.isPinned = feed.isPinned
    self.isPaused = feed.isPaused
    self.isMutedFromUnreadCounts = feed.isMutedFromUnreadCounts
    self.isVIP = feed.isVIP
    self.autoFullText = RSSFeedTriStateOverride(optionalBool: feed.autoFullTextOverride)
    self.autoTranslate = RSSFeedTriStateOverride(optionalBool: feed.autoTranslateOverride)
    self.customRefreshMinutes = feed.customRefreshIntervalMinutes ?? 0
  }
}

struct RSSFeedSettingsSheet: View {
  let feed: RSSFeed
  let availableFolders: [String]
  let onSave: (RSSFeedSettingsDraft) throws -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var draft: RSSFeedSettingsDraft
  @State private var errorMessage: String?

  private static let refreshIntervalChoices = [0, 15, 30, 60, 120, 240, 720]

  init(
    feed: RSSFeed,
    availableFolders: [String],
    onSave: @escaping (RSSFeedSettingsDraft) throws -> Void
  ) {
    self.feed = feed
    self.availableFolders = availableFolders
    self.onSave = onSave
    self._draft = State(initialValue: RSSFeedSettingsDraft(feed: feed))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        Text("订阅源设置")
          .font(.workbenchHeadline)
        Text(feed.url.absoluteString)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)
      }

      Form {
        Section("显示与分组") {
          TextField(String(localized: "自定义显示名称（留空使用原标题）"), text: $draft.customTitle)
            .accessibilityLabel("订阅显示名称")
            .accessibilityIdentifier("rss-feed-settings-custom-title")

          HStack(spacing: WorkbenchSpacing.control) {
            TextField(String(localized: "分组名称（例如：技术博客、播客）"), text: $draft.folder)
              .accessibilityLabel("订阅所属分组")
              .accessibilityIdentifier("rss-feed-settings-folder-field")

            if !availableFolders.isEmpty {
              Picker("已有分组", selection: $draft.folder) {
                Text("不分组").tag("")
                ForEach(availableFolders, id: \.self) { folder in
                  Text(folder).tag(folder)
                }
              }
              .pickerStyle(.menu)
              .labelsHidden()
              .accessibilityLabel("从已有分组选择")
              .accessibilityIdentifier("rss-feed-settings-folder-picker")
            }
          }

          Toggle("置顶此订阅", isOn: $draft.isPinned)
            .accessibilityIdentifier("rss-feed-settings-pinned")
          Toggle("设为 VIP 重要订阅（新文章触发系统通知）", isOn: $draft.isVIP)
            .accessibilityIdentifier("rss-feed-settings-vip")
          Toggle("暂停后台自动刷新", isOn: $draft.isPaused)
            .accessibilityIdentifier("rss-feed-settings-paused")
          Toggle("从侧边栏“未读”总数中静音", isOn: $draft.isMutedFromUnreadCounts)
            .accessibilityIdentifier("rss-feed-settings-muted")
        }

        Section("阅读与刷新覆盖策略") {
          Picker("自动全文提取", selection: $draft.autoFullText) {
            ForEach(RSSFeedTriStateOverride.allCases) { option in
              Text(option.title).tag(option)
            }
          }
          .accessibilityIdentifier("rss-feed-settings-auto-fulltext")
          Picker("打开时自动翻译", selection: $draft.autoTranslate) {
            ForEach(RSSFeedTriStateOverride.allCases) { option in
              Text(option.title).tag(option)
            }
          }
          .accessibilityIdentifier("rss-feed-settings-auto-translate")
          Picker("自定义刷新间隔", selection: $draft.customRefreshMinutes) {
            Text("跟随全局间隔").tag(0)
            ForEach(Self.refreshIntervalChoices.filter { $0 > 0 }, id: \.self) { minutes in
              Text("\(minutes) 分钟").tag(minutes)
            }
          }
          .accessibilityIdentifier("rss-feed-settings-refresh-interval")
        }
      }
      .formStyle(.grouped)

      if let errorMessage {
        AccessibleStatusMessage(message: errorMessage, severity: .error)
      }

      HStack {
        Spacer()
        Button("取消") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("rss-feed-settings-cancel")
        Button("保存设置") {
          do {
            try onSave(draft)
            dismiss()
          } catch {
            errorMessage = error.localizedDescription
          }
        }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("rss-feed-settings-save")
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(minWidth: 500, minHeight: 460)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-feed-settings-sheet")
  }
}
