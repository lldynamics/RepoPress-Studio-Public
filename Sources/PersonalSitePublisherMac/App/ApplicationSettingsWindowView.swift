import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

struct ApplicationSettingsScene: Scene {
  @ObservedObject var launchCoordinator: WorkbenchLaunchCoordinator
  let selectedAccentPalette: WorkbenchAccentPalette
  let selectedAppearanceMode: WorkbenchAppearanceMode
  var updateController: AppUpdateController? = nil
  var revokeActiveBrowserSessions: (() -> Void)? = nil

  var body: some Scene {
    Settings {
      Group {
        if let store = launchCoordinator.store {
          ApplicationSettingsWindowView(
            store: store,
            rssStore: launchCoordinator.rssStore,
            launchCoordinator: launchCoordinator,
            updateController: updateController,
            revokeActiveBrowserSessions: revokeActiveBrowserSessions
          )
        } else {
          VStack(spacing: 12) {
            Image(systemName: "externaldrive.fill.badge.plus")
              .font(.workbenchTitle)
              .foregroundStyle(.workbenchSecondary)
            Text("请先在主窗口完成数据文件夹设置。")
              .foregroundStyle(.workbenchSecondary)
          }
          .workbenchSettingsWindowSize()
        }
      }
      .workbenchTypography()
      .tint(selectedAccentPalette.tint)
      .environment(\.workbenchAccentColor, selectedAccentPalette.color)
      .environment(\.workbenchProminentActionFill, selectedAccentPalette.prominentActionFill)
      .preferredColorScheme(selectedAppearanceMode.colorScheme)
    }
    .defaultSize(
      width: WorkbenchSettingsMetrics.idealWidth,
      height: WorkbenchSettingsMetrics.idealHeight
    )
    .commands {
      PublishingConsoleSettingsCommands()
    }
  }
}

struct ApplicationSettingsWindowView: View {
  let store: WorkbenchStore
  let rssStore: RSSReaderStore?
  @ObservedObject var launchCoordinator: WorkbenchLaunchCoordinator
  var updateController: AppUpdateController? = nil
  var revokeActiveBrowserSessions: (() -> Void)? = nil

  var body: some View {
    SettingsView(
      store: store,
      rssStore: rssStore,
      launchCoordinator: launchCoordinator,
      updateController: updateController,
      revokeActiveBrowserSessions: revokeActiveBrowserSessions
    )
    .disabled(launchCoordinator.phase != .ready)
    .workbenchSettingsWindowSize()
    #if DEBUG || SCREENSHOT_CAPTURE_BUILD
      .background(ScreenshotCaptureWindowBridge(role: .settings))
    #endif
  }
}

@MainActor
final class ApplicationSettingsWindowOpener {
  static let shared = ApplicationSettingsWindowOpener()
  private var openSettingsAction: (() -> Void)?
  private var hasPendingOpenRequest = false

  func register(_ action: @escaping () -> Void) {
    openSettingsAction = action
    guard hasPendingOpenRequest else { return }
    hasPendingOpenRequest = false
    DispatchQueue.main.async {
      action()
    }
  }

  func openSettings() {
    if let openSettingsAction {
      hasPendingOpenRequest = false
      openSettingsAction()
      return
    }
    hasPendingOpenRequest = true
  }
}

struct PublishingConsoleSettingsCommands: Commands {
  @Environment(\.openSettings) private var openSettings

  var body: some Commands {
    let openAction = openSettings
    ApplicationSettingsWindowOpener.shared.register {
      openAction()
    }
    // ⌘, follows the macOS convention and always opens the Settings window;
    // site configuration is reached from the site menu in the main window.
    return CommandGroup(replacing: .appSettings) {
      Button(String(localized: "设置…")) {
        SettingsNavigation.open(destination: nil) {
          openAction()
        }
      }
      .keyboardShortcut(",", modifiers: [.command])
    }
  }
}
