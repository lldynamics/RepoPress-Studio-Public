import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

struct ApplicationSettingsWindowView: View {
  let store: WorkbenchStore
  let rssStore: RSSReaderStore?
  @ObservedObject var launchCoordinator: WorkbenchLaunchCoordinator

  var body: some View {
    SettingsView(
      store: store,
      rssStore: rssStore,
      launchCoordinator: launchCoordinator
    )
    .disabled(launchCoordinator.phase != .ready)
    .workbenchSettingsWindowSize()
    #if DEBUG || SCREENSHOT_CAPTURE_BUILD
      .background(ScreenshotCaptureWindowBridge(role: .settings))
    #endif
  }
}

struct PublishingConsoleSettingsCommands: Commands {
  @Environment(\.openSettings) private var openSettings

  var body: some Commands {
    // ⌘, follows the macOS convention and always opens the Settings window;
    // site configuration is reached from the site menu in the main window.
    CommandGroup(replacing: .appSettings) {
      Button(String(localized: "设置…")) {
        SettingsNavigation.open(destination: nil) {
          openSettings()
        }
      }
      .keyboardShortcut(",", modifiers: [.command])
    }
  }
}
