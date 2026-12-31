import AppKit
import PublishingBrowserWorkbenchCore
import SwiftUI

/// SwiftUI can restore a WindowGroup before a launch notification arrives.
/// Delay mounting its sheets and editor until explicitly requested in menu-only mode.
struct BrowserWorkbenchNativeWindowHost<Content: View>: View {
  @ObservedObject var delegate: PersonalSitePublisherMacAppDelegate
  @ViewBuilder let content: () -> Content

  var body: some View {
    if delegate.menuOnlyAtLaunch && !delegate.requestedNativeWindow {
      SuppressedWorkbenchWindow(delegate: delegate)
    } else {
      content()
    }
  }
}

private struct SuppressedWorkbenchWindow: NSViewRepresentable {
  let delegate: PersonalSitePublisherMacAppDelegate
  func makeNSView(context: Context) -> HiddenWindowView {
    let view = HiddenWindowView()
    view.launchDelegate = delegate
    return view
  }
  func updateNSView(_ nsView: HiddenWindowView, context: Context) {}

  final class HiddenWindowView: NSView {
    weak var launchDelegate: PersonalSitePublisherMacAppDelegate?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      DispatchQueue.main.async { [weak self, weak window] in
        guard let self, let delegate = self.launchDelegate, !delegate.requestedNativeWindow else {
          return
        }
        window?.orderOut(nil)
      }
    }
  }
}

struct BrowserWorkbenchMenuScene: Scene {
  @ObservedObject var coordinator: WorkbenchLaunchCoordinator
  let browser: BrowserWorkbenchController
  let accentPalette: WorkbenchAccentPalette
  let appearanceMode: WorkbenchAppearanceMode
  let menuOnlyAtLaunch: Bool
  let presentNativeWindow: () -> Void
  @AppStorage(BrowserWorkbenchController.menuBarVisibleKey) private var menuBarVisible = true

  init(
    coordinator: WorkbenchLaunchCoordinator,
    browser: BrowserWorkbenchController,
    accentPalette: WorkbenchAccentPalette = .emerald,
    appearanceMode: WorkbenchAppearanceMode = .system,
    menuOnlyAtLaunch: Bool = false,
    presentNativeWindow: @escaping () -> Void
  ) {
    self.coordinator = coordinator
    self.browser = browser
    self.accentPalette = accentPalette
    self.appearanceMode = appearanceMode
    self.menuOnlyAtLaunch = menuOnlyAtLaunch
    self.presentNativeWindow = presentNativeWindow
  }

  var body: some Scene {
    MenuBarExtra(
      isInserted: BrowserWorkbenchMenuInsertionBinding.effective(
        preference: $menuBarVisible,
        menuOnlyAtLaunch: menuOnlyAtLaunch
      )
    ) {
      BrowserWorkbenchMenu(
        coordinator: coordinator,
        browser: browser,
        presentNativeWindow: presentNativeWindow
      )
      .workbenchTypography()
      .tint(accentPalette.tint)
      .environment(\.workbenchAccentColor, accentPalette.color)
      .environment(\.workbenchProminentActionFill, accentPalette.prominentActionFill)
      .preferredColorScheme(appearanceMode.colorScheme)
    } label: {
      BrowserWorkbenchMenuStatusLabel(browser: browser)
    }
    .menuBarExtraStyle(.window)
  }
}

struct BrowserWorkbenchMenu: View {
  @Environment(\.dismiss) var dismiss
  @Environment(\.openSettings) var environmentOpenSettings
  @ObservedObject var coordinator: WorkbenchLaunchCoordinator
  @ObservedObject var browser: BrowserWorkbenchController
  let presentNativeWindow: () -> Void
  let pasteboard: NSPasteboard
  let enqueueShortcut: (WorkbenchShortcutRequest) -> Void
  let openSettingsAction: (() -> Void)?
  @AppStorage(BrowserWorkbenchController.remoteOriginKey) var remoteAddress = ""
  @AppStorage("BrowserWorkbenchLANHTTPSAddress") var lanAddress: String?
  @AppStorage("BrowserWorkbenchDirectLAN") var directLAN = false
  @AppStorage("BrowserWorkbenchHTTP") var directHTTP = false
  @AppStorage("BrowserWorkbenchHTTPAddress") var httpAddress = ""
  enum ConnectionMethod { case proxy, tls, http }

  init(
    coordinator: WorkbenchLaunchCoordinator,
    browser: BrowserWorkbenchController,
    showingDevices: Bool = false,
    pasteboard: NSPasteboard = .general,
    enqueueShortcut: @escaping (WorkbenchShortcutRequest) -> Void = {
      WorkbenchShortcutCoordinator.shared.enqueue($0)
    },
    openSettingsAction: (() -> Void)? = nil,
    presentNativeWindow: @escaping () -> Void
  ) {
    self.coordinator = coordinator
    self.browser = browser
    self.pasteboard = pasteboard
    self.enqueueShortcut = enqueueShortcut
    self.openSettingsAction = openSettingsAction
    self.presentNativeWindow = presentNativeWindow
    _showingDevices = State(initialValue: showingDevices)
  }

  var currentMethod: ConnectionMethod {
    directHTTP ? .http : directLAN ? .tls : .proxy
  }

  var method: Binding<ConnectionMethod> {
    Binding {
      currentMethod
    } set: { selection in
      if selection == .tls, lanAddress == nil {
        lanAddress = currentMethod == .tls ? remoteAddress : ""
      }
      directHTTP = selection == .http
      directLAN = selection == .tls
      if selection == .tls {
        loadLANIdentities(quietIfEmpty: true)
      }
      if selection == .http, httpAddress.isEmpty {
        httpAddress = Self.suggestedWiFiAddress ?? ""
      }
      browser.clearConnectionFailure()
    }
  }

  @AppStorage("BrowserWorkbenchLANIdentity") var identityID = ""
  @AppStorage(BrowserWorkbenchTrustedLAN.autoApproveBuildKey) var autoApproveBuild = false
  @AppStorage(BrowserWorkbenchTrustedLAN.autoApproveSiteSwitchKey)
  var autoApproveSiteSwitch = false
  @State var identities: [BrowserWorkbenchLANIdentity] = []
  @State var identityMessage: String?
  @State var showingDevices: Bool
  @State var showingDeviceManagement = false
  @State var confirmingStop = false
  @State var copiedPairingURL: URL?
  @State var copiedActiveAddress = false

  var browserActionsDisabled: Bool {
    browser.starting || coordinator.phase != .ready || coordinator.isSafeMode
  }

  var hasActiveDeviceConnection: Bool {
    browser.running && browser.activeRemoteOrigin != nil
  }

  var configuredAddress: String {
    let address: String
    switch currentMethod {
    case .http: address = httpAddress
    case .tls: address = lanAddress ?? remoteAddress
    case .proxy: address = remoteAddress
    }
    return address.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var hasConnectionSettings: Bool {
    !configuredAddress.isEmpty && (currentMethod != .tls || !identityID.isEmpty)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      headerSection
      primaryActionsSection

      if coordinator.phase == .ready, !coordinator.isSafeMode, let store = coordinator.store {
        BrowserWorkbenchQuickWorkspaceSection(
          siteSource: store.shell,
          activeSiteID: \.activeProfileID,
          recentDrafts: { siteID in
            _ = store.draftListPresentationRevision
            return store.drafts
              .filter { !$0.isGeneralDraft && $0.siteProfileID == siteID }
              .sorted { $0.updatedAt > $1.updatedAt }
              .prefix(5)
              .map { (id: $0.id, title: $0.title) }
          },
          captureQuickNote: { body, isPrivate in
            store.captureQuickNote(
              bodyMarkdown: body,
              isPrivate: isPrivate,
              selectCreatedDraft: false
            )
          },
          enqueueShortcut: enqueueShortcut,
          openMainWindow: {
            dismiss()
            presentNativeWindow()
          }
        )
      }

      Divider()
      if showingDeviceManagement {
        BrowserWorkbenchDeviceList(
          devices: browser.devices,
          revoke: browser.revokeDevice,
          rename: browser.renameDevice
        )
      }
      if !showingDevices {
        pairingSection
      } else if browser.pairingState == .paired {
        pairingSuccess
      }
      if let message = browser.message {
        messageBanner(message)
      }
      DisclosureGroup(isExpanded: $showingDevices) {
        ScrollView {
          connectionSettings
            .padding(.top, WorkbenchSpacing.control)
            .padding(.trailing, WorkbenchSpacing.control)
        }
        .frame(height: 290)
      } label: {
        hasActiveDeviceConnection || hasConnectionSettings
          ? Text("连接配置") : Text("地址与证书设置")
      }
      Divider()
      footerSection
    }
    .padding(WorkbenchSpacing.content)
    .frame(width: 340)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("browser-workbench-menu")
    .onAppear {
      browser.refreshDevices()
      // Older versions used the same address field for TLS and a proxy.
      if currentMethod == .tls, lanAddress == nil {
        lanAddress = remoteAddress
        remoteAddress = ""
      }
      if showingDevices && directLAN {
        loadLANIdentities(quietIfEmpty: true)
      }
    }
    .onChange(of: showingDevices) { _, expanded in
      if expanded { showingDeviceManagement = false }
      if expanded && directLAN && identities.isEmpty {
        loadLANIdentities(quietIfEmpty: true)
      }
    }
    .onChange(of: showingDeviceManagement) { _, expanded in
      if expanded { browser.refreshDevices() }
    }
    .onChange(of: browser.running) { _, _ in
      confirmingStop = false
      copiedActiveAddress = false
    }
    .onChange(of: configuredAddress) { _, address in
      // The first Wi-Fi click can fill the address and report a failure
      // before SwiftUI publishes that address. Keep the new recovery action.
      if address != browser.failedAddress { browser.clearConnectionFailure() }
    }
    .onChange(of: identityID) { _, _ in browser.clearConnectionFailure() }
  }

  @ViewBuilder
  private var headerSection: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      switch coordinator.phase {
      case .ready:
        if let store = coordinator.store {
          BrowserWorkbenchSiteHeader(
            siteSource: store.shell,
            siteName: \.activeProfileName,
            activeSiteID: \.activeProfileID,
            sites: { store.publishingProfiles.map { (id: $0.id, name: $0.name) } }
          ) { profileID in
            browser.selectSiteFromMenu(profileID, coordinator: coordinator)
          }
          if coordinator.isSafeMode {
            Label("安全模式 · 浏览器服务已停用", systemImage: "exclamationmark.shield")
              .font(.workbenchMetadata)
              .foregroundStyle(WorkbenchTheme.warning)
              .accessibilityIdentifier("browser-workbench-safe-mode-notice")
          }
          BrowserWorkbenchActivityBanner(
            activity: store.activityStatus,
            isPublishing: \.isRemoteRepositoryPublishing,
            saveError: \.lastSaveError
          )
        } else {
          Label("工作区未打开", systemImage: "globe")
            .font(.workbenchHeadline)
        }
      case .preparing(let step):
        HStack(spacing: WorkbenchSpacing.icon) {
          ProgressView()
            .controlSize(.small)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text("正在加载工作区…")
              .font(.workbenchHeadline)
            if !step.isEmpty {
              Text(verbatim: step)
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
                .lineLimit(1)
            }
          }
        }
        .accessibilityIdentifier("browser-workbench-loading-workspace")
      case .needsDataRoot:
        Label("请先在主窗口完成工作区设置", systemImage: "folder.badge.gearshape")
          .font(.workbenchHeadline)
          .accessibilityIdentifier("browser-workbench-needs-setup")
      }
      serviceStatus
      deviceOverview
    }
  }

  private var primaryActionsSection: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Button {
        Task {
          await browser.connect(coordinator, remote: false, address: "")
          if browser.running && browser.connectionRecovery == nil {
            dismiss()
          }
        }
      } label: {
        Label("打开浏览器工作台", systemImage: "safari")
          .frame(maxWidth: .infinity)
      }
      .workbenchProminentActionStyle()
      .disabled(browserActionsDisabled)
      .accessibilityLabel(Text("打开浏览器工作台"))
      .accessibilityIdentifier("browser-workbench-open-browser")

      HStack(spacing: WorkbenchSpacing.control) {
        Button {
          dismiss()
          presentNativeWindow()
        } label: {
          Label("打开 Mac 主窗口", systemImage: "macwindow")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(Text("打开 Mac 主窗口"))
        .accessibilityIdentifier("browser-workbench-open-mac")

        if browser.running {
          Button {
            guard let url = browser.activeWorkbenchAddressURL() else { return }
            pasteboard.clearContents()
            if pasteboard.setString(url.absoluteString, forType: .string) {
              copiedActiveAddress = true
            }
          } label: {
            Image(systemName: copiedActiveAddress ? "checkmark" : "link")
              .font(.system(size: WorkbenchIconSize.inline))
          }
          .buttonStyle(.bordered)
          .help("复制当前工作台地址")
          .accessibilityLabel(Text(copiedActiveAddress ? "已复制工作台地址" : "复制当前工作台地址"))
          .accessibilityIdentifier("browser-workbench-copy-active-url")
        }
      }
    }
  }

  @ViewBuilder
  private var pairingSection: some View {
    if hasActiveDeviceConnection || hasConnectionSettings {
      if !showingDeviceManagement, browser.pairingURL == nil {
        quickPairContext
      }
      Button {
        showingDeviceManagement = false
        if hasActiveDeviceConnection {
          Task { await browser.pairUsingActiveConnection(coordinator) }
        } else {
          generatePairingFromSettings()
        }
      } label: {
        browser.pairingState == .expired ? Text("重新生成") : Text("生成配对码")
      }
      .disabled(browserActionsDisabled)
      .accessibilityIdentifier("browser-workbench-quick-pair")
    } else if !showingDeviceManagement {
      connectionShortcuts
    }
    switch browser.pairingState {
    case .pending(let link) where !showingDeviceManagement:
      pairingResult(link)
    case .expired:
      Text("配对码已过期")
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)
        .accessibilityIdentifier("browser-workbench-pairing-expired")
    case .paired:
      pairingSuccess
    case .pending, nil:
      EmptyView()
    }
  }
}
