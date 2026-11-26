import PublishingWorkbenchCore
import SwiftUI

struct TokenRepositoryAutomationSection: View {
  @ObservedObject var automationSettings: WorkbenchAutomationSettingsFeatureFacade

  var body: some View {
    Section("自动同步") {
      Toggle("自动检查远端", isOn: repositoryAutoSyncEnabledBinding)
        .toggleStyle(.switch)
        .accessibilityLabel("启用当前工作区自动检查远端")
        .accessibilityValue(
          automationSettings.repositoryAutoSyncSettings.isEnabled ? "开启" : "关闭"
        )
        .accessibilityIdentifier("token-repository-auto-sync-enabled")

      Picker("最短检查间隔", selection: repositoryAutoSyncIntervalBinding) {
        ForEach(TokenRepositoryAutomationSettingsSupport.intervalOptions, id: \.self) { minutes in
          Text("\(minutes) 分钟").tag(minutes)
        }
      }
      .pickerStyle(.menu)
      .disabled(!automationSettings.repositoryAutoSyncSettings.isEnabled)
      .accessibilityLabel("当前工作区远端自动检查最短间隔")
      .accessibilityValue(
        "\(automationSettings.repositoryAutoSyncSettings.normalizedIntervalMinutes) 分钟"
      )
      .accessibilityIdentifier("token-repository-auto-sync-interval")

      Toggle("检查前 fetch upstream", isOn: repositoryAutoSyncFetchBeforeScanBinding)
        .toggleStyle(.switch)
        .disabled(!automationSettings.repositoryAutoSyncSettings.isEnabled)
        .accessibilityLabel("当前工作区检查前 fetch upstream")
        .accessibilityValue(
          automationSettings.repositoryAutoSyncSettings.fetchBeforeScan ? "开启" : "关闭"
        )
        .accessibilityIdentifier("token-repository-auto-sync-fetch-upstream")

      Toggle("自动导入远端文章", isOn: repositoryAutoImportRemoteArticlesBinding)
        .toggleStyle(.switch)
        .disabled(!automationSettings.repositoryAutoSyncSettings.isEnabled)
        .accessibilityLabel("当前工作区自动导入远端文章")
        .accessibilityValue(
          automationSettings.repositoryAutoSyncSettings.autoImportRemoteArticles ? "开启" : "关闭"
        )
        .accessibilityIdentifier("token-repository-auto-sync-auto-import")

      Text("仅作用于当前站点工作区；按最短间隔自动检查并同步远端状态。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("token-repository-automation")
  }

  private var repositoryAutoSyncEnabledBinding: Binding<Bool> {
    Binding(
      get: { automationSettings.repositoryAutoSyncSettings.isEnabled },
      set: { isEnabled in
        automationSettings.updateRepositoryAutoSyncSettings(
          TokenRepositoryAutomationSettingsSupport.updated(
            automationSettings.repositoryAutoSyncSettings,
            isEnabled: isEnabled
          )
        )
      }
    )
  }

  private var repositoryAutoSyncIntervalBinding: Binding<Int> {
    Binding(
      get: { automationSettings.repositoryAutoSyncSettings.normalizedIntervalMinutes },
      set: { intervalMinutes in
        automationSettings.updateRepositoryAutoSyncSettings(
          TokenRepositoryAutomationSettingsSupport.updated(
            automationSettings.repositoryAutoSyncSettings,
            intervalMinutes: intervalMinutes
          )
        )
      }
    )
  }

  private var repositoryAutoSyncFetchBeforeScanBinding: Binding<Bool> {
    Binding(
      get: { automationSettings.repositoryAutoSyncSettings.fetchBeforeScan },
      set: { fetchBeforeScan in
        automationSettings.updateRepositoryAutoSyncSettings(
          TokenRepositoryAutomationSettingsSupport.updated(
            automationSettings.repositoryAutoSyncSettings,
            fetchBeforeScan: fetchBeforeScan
          )
        )
      }
    )
  }

  private var repositoryAutoImportRemoteArticlesBinding: Binding<Bool> {
    Binding(
      get: { automationSettings.repositoryAutoSyncSettings.autoImportRemoteArticles },
      set: { autoImportRemoteArticles in
        automationSettings.updateRepositoryAutoSyncSettings(
          TokenRepositoryAutomationSettingsSupport.updated(
            automationSettings.repositoryAutoSyncSettings,
            autoImportRemoteArticles: autoImportRemoteArticles
          )
        )
      }
    )
  }
}

enum TokenRepositoryAutomationSettingsSupport {
  static let intervalOptions = [
    RepositoryAutoSyncSettings.minimumIntervalMinutes,
    15,
    30,
    60,
    RepositoryAutoSyncSettings.maximumIntervalMinutes,
  ]

  static func updated(
    _ settings: RepositoryAutoSyncSettings,
    isEnabled: Bool? = nil,
    intervalMinutes: Int? = nil,
    fetchBeforeScan: Bool? = nil,
    autoImportRemoteArticles: Bool? = nil
  ) -> RepositoryAutoSyncSettings {
    RepositoryAutoSyncSettings(
      isEnabled: isEnabled ?? settings.isEnabled,
      intervalMinutes: normalizedInterval(
        intervalMinutes ?? settings.normalizedIntervalMinutes,
        minimum: RepositoryAutoSyncSettings.minimumIntervalMinutes,
        maximum: RepositoryAutoSyncSettings.maximumIntervalMinutes
      ),
      fetchBeforeScan: fetchBeforeScan ?? settings.fetchBeforeScan,
      autoImportRemoteArticles: autoImportRemoteArticles ?? settings.autoImportRemoteArticles
    )
  }

  private static func normalizedInterval(_ value: Int, minimum: Int, maximum: Int) -> Int {
    min(maximum, max(minimum, value))
  }
}
