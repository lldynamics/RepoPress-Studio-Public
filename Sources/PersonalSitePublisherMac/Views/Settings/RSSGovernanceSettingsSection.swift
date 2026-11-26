import PublishingKnowledgeCore
import SwiftUI

struct RSSGovernanceSettingsSection: View {
  @ObservedObject var store: RSSReaderStore
  @AppStorage(RSSReaderUserPreferences.crossFeedDeduplicationEnabledKey)
  private var crossFeedDeduplicationEnabled =
    RSSReaderUserPreferences.defaultCrossFeedDeduplicationEnabled
  @AppStorage(RSSReaderUserPreferences.vipNotificationsEnabledKey)
  private var vipNotificationsEnabled =
    RSSReaderUserPreferences.defaultVIPNotificationsEnabled
  @AppStorage(RSSReaderUserPreferences.menuBarPeekEnabledKey)
  private var menuBarPeekEnabled =
    RSSReaderUserPreferences.defaultMenuBarPeekEnabled
  @State private var isRuleEditorPresented = false

  var body: some View {
    Group {
      RSSMaintenanceSettingsToggle(
        title: String(localized: "跨订阅重复链接自动去重"),
        detail: String(localized: "多个聚合订阅包含同一原文链接时，在列表阅读中自动合并重复条目。"),
        isOn: Binding(
          get: { crossFeedDeduplicationEnabled },
          set: { enabled in
            crossFeedDeduplicationEnabled = enabled
            store.updateCrossFeedDeduplicationSettings(enabled: enabled)
          }
        ),
        accessibilityIdentifier: "rss-cross-feed-deduplication"
      )

      RSSMaintenanceSettingsToggle(
        title: String(localized: "重要文章与 VIP 订阅通知"),
        detail: String(localized: "当 VIP 订阅发布新文章或命中通知规则时发送 macOS 系统通知。"),
        isOn: Binding(
          get: { vipNotificationsEnabled },
          set: { enabled in
            vipNotificationsEnabled = enabled
            store.updateVIPNotificationsSettings(enabled: enabled)
          }
        ),
        accessibilityIdentifier: "rss-vip-notifications"
      )

      RSSMaintenanceSettingsToggle(
        title: String(localized: "在菜单栏显示 RSS 未读速览"),
        detail: String(localized: "在 macOS 顶部菜单栏显示最新未读文章数量与快速标记已读入口。"),
        isOn: Binding(
          get: { menuBarPeekEnabled },
          set: { enabled in
            menuBarPeekEnabled = enabled
            store.updateMenuBarPeekSettings(enabled: enabled)
          }
        ),
        accessibilityIdentifier: "rss-menu-bar-peek"
      )

      HStack {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text("RSS 自动化规则")
            .font(.workbenchBody)
          Text("已配置 \(store.automationRules.count) 条规则")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
        Spacer()
        Button("管理规则…") {
          isRuleEditorPresented = true
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("rss-manage-automation-rules")
      }
    }
    .sheet(isPresented: $isRuleEditorPresented) {
      RSSAutomationRuleEditorSheet(store: store)
    }
  }
}
