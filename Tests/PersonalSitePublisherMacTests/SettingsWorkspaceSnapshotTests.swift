import AppKit
import PublishingAICore
import PublishingKnowledgeCore
import ScreenCaptureKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

#if DEBUG || SCREENSHOT_CAPTURE_BUILD
  @MainActor
  final class SettingsWorkspaceSnapshotTests: XCTestCase {
    func testRenderUnifiedSettingsWorkspaceWhenSnapshotPathIsProvided() async throws {
      guard
        let outputPath = ProcessInfo.processInfo.environment[
          "PERSONAL_SITE_PUBLISHER_SETTINGS_SNAPSHOT_PATH"
        ], !outputPath.isEmpty
      else {
        throw XCTSkip("Set PERSONAL_SITE_PUBLISHER_SETTINGS_SNAPSHOT_PATH to render the snapshot.")
      }

      let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
        "SettingsWorkspaceSnapshotTests-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
      addTeardownBlock { try FileManager.default.removeItem(at: rootURL) }
      let suiteName = "SettingsWorkspaceSnapshotTests.\(UUID().uuidString)"
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
      defer { defaults.removePersistentDomain(forName: suiteName) }
      defaults.set(
        WorkbenchAccentPalette.emerald.rawValue, forKey: WorkbenchAccentPalette.storageKey)
      defaults.set(
        WorkbenchInterfaceDensity.comfortable.rawValue,
        forKey: WorkbenchInterfaceDensity.storageKey
      )

      let environment = ProcessInfo.processInfo.environment
      let requestedTab =
        environment["PERSONAL_SITE_PUBLISHER_SETTINGS_SNAPSHOT_TAB"] ?? "appearance"
      let requestedID =
        requestedTab == "overview"
        ? "configurationStatus"
        : (SettingsRoute.requestedID(requestedTab) != nil
          ? requestedTab : SettingsTab.appearance.id)
      defaults.set(requestedID, forKey: SettingsNavigation.requestedTabStorageKey)
      let width =
        Double(environment["PERSONAL_SITE_PUBLISHER_SETTINGS_SNAPSHOT_WIDTH"] ?? "")
        ?? 1_487
      let height =
        Double(environment["PERSONAL_SITE_PUBLISHER_SETTINGS_SNAPSHOT_HEIGHT"] ?? "")
        ?? 1_030

      let persistence = WorkbenchPersistence(
        fileURL: rootURL.appendingPathComponent("workbench.json"))
      if ScreenshotDemoDataService.isEnabledFromEnvironment {
        _ = try persistence.save(ScreenshotDemoDataService().makeSnapshot())
      }
      let knowledgeLibraryService = KnowledgeLibraryService(
        rootURL: rootURL.appendingPathComponent("KnowledgeLibrary", isDirectory: true))
      let attachmentFileStore = ManagedAttachmentFileStore(
        rootDirectoryURL: rootURL.appendingPathComponent("ManagedAttachments", isDirectory: true))
      let rssFileURL = rootURL.appendingPathComponent("rss-reader.json")
      let backupDirectoryURL = rootURL.appendingPathComponent("backups", isDirectory: true)
      let aiKeychain = KeychainTokenStore.inMemoryAI()
      let store = WorkbenchStore(
        persistence: persistence,
        safeMode: true,
        knowledgeLibraryService: knowledgeLibraryService,
        knowledgeStartsAutomaticServices: false,
        managedAttachmentFileStore: attachmentFileStore,
        rssReaderFileURL: rssFileURL,
        workspaceBackupDirectoryURL: backupDirectoryURL,
        keychainTokenStore: aiKeychain,
        aiCredentialStore: AICredentialStore(
          keychainTokenStore: aiKeychain,
          localFileURL: rootURL.appendingPathComponent("ai-credentials.json"),
          userDefaults: defaults),
        repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
        aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults))
      // Do not apply environment-selected surfaces: they may scan repositories
      // or seed services outside this settings-only fixture.
      let launchCoordinator = WorkbenchLaunchCoordinator(
        persistence: persistence,
        knowledgeLibraryService: knowledgeLibraryService,
        rssReaderFileURL: rssFileURL,
        managedAttachmentFileStore: attachmentFileStore,
        workspaceBackupDirectoryURL: backupDirectoryURL,
        sessionRecovery: WorkbenchSessionRecovery(defaults: defaults))
      let contentSize = CGSize(width: width, height: height)
      let rootView = SettingsView(
        store: store,
        launchCoordinator: launchCoordinator
      )
      // SettingsView's initial route still reads standard defaults directly.
      // This suite's explicit request replaces it after mounting; all AppStorage
      // writes, including one-shot request consumption, use this isolated suite.
      .defaultAppStorage(defaults)
      .frame(width: contentSize.width, height: contentSize.height)
      .environment(\.colorScheme, .light)

      let hostingView = NSHostingView(rootView: rootView)
      let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: contentSize),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
      )
      window.appearance = NSAppearance(named: .aqua)
      window.contentView = hostingView
      window.center()
      window.orderFrontRegardless()
      defer {
        window.orderOut(nil)
        window.contentView = nil
      }
      window.layoutIfNeeded()

      for _ in 0..<15 {
        // Let SwiftUI and the navigation request run on the main actor before
        // capturing. A nested synchronous run loop can leave both pending.
        try await Task.sleep(for: .milliseconds(100))
        window.displayIfNeeded()
        hostingView.displayIfNeeded()
      }

      // AppKit's view cache can render native sidebar selection as an opaque
      // black rectangle. Capture this fixture window's composited pixels instead.
      let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      let windowID = CGWindowID(window.windowNumber)
      let capturedWindow = try XCTUnwrap(
        content.windows.first {
          $0.windowID == windowID && $0.owningApplication?.processID == getpid()
        },
        "The settings fixture window is unavailable for screen capture."
      )
      let filter = SCContentFilter(desktopIndependentWindow: capturedWindow)
      let configuration = SCStreamConfiguration()
      configuration.width = Int(contentSize.width)
      configuration.height = Int(contentSize.height)
      configuration.showsCursor = false
      var renderedBitmap: NSBitmapImageRep?
      for _ in 0..<40 {
        let image = try await SCScreenshotManager.captureImage(
          contentFilter: filter, configuration: configuration)
        let candidate = NSBitmapImageRep(cgImage: image)
        let samplePoints = [
          (min(16, candidate.pixelsWide - 1), candidate.pixelsHigh / 2),
          (candidate.pixelsWide / 2, candidate.pixelsHigh / 4),
          (max(0, candidate.pixelsWide - 16), candidate.pixelsHigh / 3),
        ]
        let lightSamples = samplePoints.filter { x, y in
          guard let color = candidate.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
            return false
          }
          return color.alphaComponent > 0.5
            && max(color.redComponent, color.greenComponent, color.blueComponent) > 0.3
        }
        if lightSamples.count >= 2 {
          renderedBitmap = candidate
          break
        }
        try await Task.sleep(for: .milliseconds(200))
      }
      let bitmap = try XCTUnwrap(renderedBitmap, "The settings window did not render for capture.")
      let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      try data.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
      XCTAssertGreaterThan(data.count, 10_000)
    }
  }
#endif
