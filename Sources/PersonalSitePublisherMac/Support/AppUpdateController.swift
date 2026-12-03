import AppKit
import Combine
import Foundation
import Sparkle
import SwiftUI

struct AppAboutPresentation {
  let identity: AppBuildIdentity

  var marketingVersion: String { identity.marketingVersion }

  init(infoDictionary: [String: Any], isCandidate: Bool = false) {
    identity = AppBuildIdentity(infoDictionary: infoDictionary, isCandidate: isCandidate)
  }

  init(bundle: Bundle = .main) {
    identity = AppBuildIdentity(bundle: bundle)
  }

  var panelOptions: [NSApplication.AboutPanelOptionKey: Any] {
    [
      .applicationName: identity.applicationTitle,
      .applicationVersion: marketingVersion,
      .version: identity.diagnosticDetails,
    ]
  }
}

struct AppUpdateConfiguration: Equatable {
  let feedURL: URL?
  let publicEdKey: String
  let channel: String

  init(infoDictionary: [String: Any]) {
    if let rawFeedURL = infoDictionary["SUFeedURL"] as? String {
      feedURL = URL(string: rawFeedURL.trimmingCharacters(in: .whitespacesAndNewlines))
    } else {
      feedURL = nil
    }
    publicEdKey =
      (infoDictionary["SUPublicEDKey"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let requestedChannel = (infoDictionary["RepoPressUpdateChannel"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    channel = requestedChannel == "beta" ? "beta" : "stable"
  }

  init(bundle: Bundle = .main) {
    self.init(
      infoDictionary: CandidateWorkspaceIsolation.isActive ? [:] : (bundle.infoDictionary ?? [:]))
  }

  var isReady: Bool {
    feedURL?.scheme?.lowercased() == "https" && !publicEdKey.isEmpty
  }
}

@MainActor
final class AppUpdateChannelDelegate: NSObject, SPUUpdaterDelegate {
  let channel: String
  let feedURL: URL?

  init(channel: String, feedURL: URL?) {
    self.channel = channel
    self.feedURL = feedURL
  }

  func allowedChannels(for updater: SPUUpdater) -> Set<String> {
    channel == "beta" ? ["beta"] : []
  }

  func feedURLString(for updater: SPUUpdater) -> String? {
    feedURL?.absoluteString
  }
}

@MainActor
final class AppUpdateController: ObservableObject {
  @Published private(set) var canCheckForUpdates = false

  let configuration: AppUpdateConfiguration
  private let channelDelegate: AppUpdateChannelDelegate
  private let updaterController: SPUStandardUpdaterController

  init(
    configuration: AppUpdateConfiguration = AppUpdateConfiguration(),
    startsUpdater: Bool? = nil
  ) {
    self.configuration = configuration
    let channelDelegate = AppUpdateChannelDelegate(
      channel: configuration.channel,
      feedURL: configuration.feedURL
    )
    self.channelDelegate = channelDelegate
    updaterController = SPUStandardUpdaterController(
      startingUpdater: false,
      updaterDelegate: channelDelegate,
      userDriverDelegate: nil
    )
    _ = updaterController.updater.clearFeedURLFromUserDefaults()
    if startsUpdater ?? configuration.isReady {
      updaterController.startUpdater()
    }

    if configuration.isReady {
      updaterController.updater.publisher(for: \.canCheckForUpdates)
        .receive(on: RunLoop.main)
        .assign(to: &$canCheckForUpdates)
    }
  }

  func checkForUpdates() {
    guard configuration.isReady else { return }
    updaterController.checkForUpdates(nil)
  }

  var effectiveLockedFeedURLString: String? {
    channelDelegate.feedURLString(for: updaterController.updater)
  }
}

struct AppUpdateCommands: Commands {
  @ObservedObject var controller: AppUpdateController

  var body: some Commands {
    CommandGroup(replacing: .appInfo) {
      Button("关于 RepoPress Studio") {
        NSApp.orderFrontStandardAboutPanel(
          options: AppAboutPresentation().panelOptions
        )
      }

      Divider()

      Button("检查更新…") {
        controller.checkForUpdates()
      }
      .disabled(!controller.canCheckForUpdates)
      .accessibilityHint(
        controller.configuration.isReady
          ? String(localized: "检查 RepoPress Studio 的新版本")
          : String(localized: "当前构建未配置安全更新源")
      )
    }
  }
}
