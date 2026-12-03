import AppKit
import PublishingBrowserWorkbenchCore
import SwiftUI

struct DefaultRuleGeneralSection: View {
  let autoRunPreflightBinding: Binding<Bool>
  @Binding var scanRepositoryOnLaunch: Bool
  @AppStorage(BrowserWorkbenchController.menuBarVisibleKey) private var menuBarVisible = true
  @AppStorage(BrowserWorkbenchController.menuOnlyKey) private var menuOnly = false
  let subsectionAnchor: SettingsSubsection?

  init(
    autoRunPreflightBinding: Binding<Bool>,
    scanRepositoryOnLaunch: Binding<Bool>,
    subsectionAnchor: SettingsSubsection? = nil
  ) {
    self.autoRunPreflightBinding = autoRunPreflightBinding
    _scanRepositoryOnLaunch = scanRepositoryOnLaunch
    self.subsectionAnchor = subsectionAnchor
  }

  var body: some View {
    Section {
      Toggle("编辑后自动刷新发布检查", isOn: autoRunPreflightBinding)
        .accessibilityLabel("编辑后自动刷新发布检查")
        .accessibilityValue(autoRunPreflightBinding.wrappedValue ? "开启" : "关闭")

      Toggle("启动时自动扫描仓库", isOn: $scanRepositoryOnLaunch)
        .accessibilityLabel("启动时自动扫描仓库")
        .accessibilityValue(scanRepositoryOnLaunch ? "开启" : "关闭")

      Toggle(
        "在菜单栏显示 RepoPress Studio",
        isOn: Binding(
          get: { menuOnly || menuBarVisible },
          set: { enabled in
            guard !menuOnly else { return }
            menuBarVisible = enabled
          }
        )
      )
      .disabled(menuOnly)
      .accessibilityIdentifier("browser-workbench-menu-bar-visible")
      .settingsControlAnchor(.studioMenuBarVisible)

      Toggle("下次启动时仅显示菜单栏", isOn: $menuOnly)
        .onChange(of: menuOnly) { _, enabled in
          if enabled { menuBarVisible = true }
        }
        .accessibilityIdentifier("browser-workbench-menu-only-launch")
        .settingsControlAnchor(.menuOnlyAtLaunch)
    } header: {
      Text("应用行为")
        .settingsSubsectionAnchor(subsectionAnchor)
    }
  }
}

struct SettingsBrowserWorkbenchDevicesSection: View {
  @AppStorage(BrowserWorkbenchTrustedLAN.key) private var trustedLANData: Data?
  var revokeActiveServerSessions: (() -> Void)? = nil
  @State private var feedbackMessage: String?

  private var savedGrants: BrowserWorkbenchTrustedLAN? {
    guard let trustedLANData else { return nil }
    do {
      return try JSONDecoder().decode(BrowserWorkbenchTrustedLAN.self, from: trustedLANData)
    } catch {
      return nil
    }
  }

  private var rememberedDeviceCount: Int {
    savedGrants?.deviceIDs.count ?? 0
  }

  var body: some View {
    Section {
      HStack(alignment: .center, spacing: WorkbenchSpacing.card) {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text("已记住的远程浏览器设备")
            .font(.workbenchBody.weight(.semibold))
          if let grants = savedGrants, rememberedDeviceCount > 0 {
            let countText: String = rememberedDeviceCount.formatted()
            Text(verbatim: String(localized: "当前已授权 \(countText) 台设备 · \(grants.scope.origin)"))
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(1)
              .truncationMode(.middle)
          } else {
            Text("暂无已记住的局域网或远程浏览器设备。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
          if let feedbackMessage {
            Text(verbatim: feedbackMessage)
              .font(.workbenchMetadata)
              .foregroundStyle(WorkbenchTheme.success)
              .accessibilityIdentifier("settings-browser-devices-feedback")
          }
        }
        Spacer(minLength: WorkbenchSpacing.control)
        if rememberedDeviceCount > 0 {
          Button("撤销所有已记住设备", role: .destructive) {
            trustedLANData = nil
            revokeActiveServerSessions?()
            feedbackMessage = String(localized: "已清除所有已记住的浏览器设备授权。")
          }
          .buttonStyle(.bordered)
          .accessibilityIdentifier("settings-revoke-remembered-browser-devices")
        }
      }
      .padding(.vertical, WorkbenchSpacing.tight)
    } header: {
      Text("浏览器工作台设备授权")
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("settings-browser-devices-section")
  }
}

struct SettingsAboutAndUpdatesSection: View {
  let updateController: AppUpdateController?
  private let identity = AppBuildIdentity.current

  var body: some View {
    Section {
      HStack(alignment: .center, spacing: WorkbenchSpacing.card) {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text(verbatim: identity.applicationTitle)
            .font(.workbenchBody.weight(.semibold))
          Text("版本 \(identity.marketingVersion) (\(identity.buildNumber))")
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
            .accessibilityIdentifier("settings-app-version-label")
        }

        Spacer(minLength: WorkbenchSpacing.control)

        Button("关于…") {
          NSApp.orderFrontStandardAboutPanel(options: AppAboutPresentation().panelOptions)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("settings-open-about-panel")

        if let updateController {
          SettingsObservedUpdateButton(controller: updateController)
        }
      }
      .padding(.vertical, WorkbenchSpacing.tight)
    } header: {
      Text("版本与软件更新")
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("settings-about-updates-section")
  }
}

private struct SettingsObservedUpdateButton: View {
  @ObservedObject var controller: AppUpdateController

  var body: some View {
    Button("检查更新…") {
      controller.checkForUpdates()
    }
    .buttonStyle(.bordered)
    .disabled(!controller.canCheckForUpdates)
    .help(
      controller.configuration.isReady
        ? String(localized: "检查 RepoPress Studio 的新版本")
        : String(localized: "当前构建未配置安全更新源")
    )
    .accessibilityIdentifier("settings-check-for-updates")
  }
}

struct SettingsPublishingAttentionBanner: View {
  let isMissingLocalRepository: Bool
  let isMissingSitePathRules: Bool
  let isMissingRemoteToken: Bool
  let chooseLocalRepository: () -> Void
  let openSitePathRules: (() -> Void)?

  private var hasAnyIssue: Bool {
    isMissingLocalRepository || isMissingSitePathRules || isMissingRemoteToken
  }

  var body: some View {
    if hasAnyIssue {
      Section {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          Label("待完成配置项", systemImage: "exclamationmark.circle.fill")
            .font(.workbenchBody.weight(.semibold))
            .foregroundStyle(WorkbenchTheme.warning)

          if isMissingLocalRepository {
            HStack(spacing: WorkbenchSpacing.control) {
              Text("尚未选择当前站点的本地 Git 仓库文件夹。")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
              Spacer()
              Button("选择文件夹…", action: chooseLocalRepository)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("settings-attention-choose-repo")
            }
          }

          if isMissingSitePathRules {
            HStack(spacing: WorkbenchSpacing.control) {
              Text("当前站点的文章、图片路径或日期模板尚未填写完整。")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
              Spacer()
              if let openSitePathRules {
                Button("前往内容与路径", action: openSitePathRules)
                  .buttonStyle(.bordered)
                  .controlSize(.small)
                  .accessibilityIdentifier("settings-attention-open-rules")
              }
            }
          }

          if isMissingRemoteToken {
            Text("已填写远端仓库地址，但尚未保存可用的仓库访问令牌。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .accessibilityIdentifier("settings-attention-missing-token")
          }
        }
        .padding(.vertical, WorkbenchSpacing.tight)
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("settings-publishing-attention-banner")
    }
  }
}
