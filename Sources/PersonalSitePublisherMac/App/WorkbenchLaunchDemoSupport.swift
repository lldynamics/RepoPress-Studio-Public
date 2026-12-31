import Foundation
import PublishingBackupCore
import PublishingKnowledgeCore
import PublishingWorkbenchCore

/// Keeps fixture setup and its in-memory credentials together. Production
/// builds retain the normal credential services and never enable demo storage.
@MainActor
enum WorkbenchLaunchDemoSupport {
  #if DEBUG || SCREENSHOT_CAPTURE_BUILD
    nonisolated static var isDemoEnabled: Bool {
      ScreenshotDemoDataService.isEnabledFromEnvironment
    }
  #endif

  static func credentialStores() -> (
    ai: KeychainTokenStore, repository: KeychainTokenStore, deployment: KeychainTokenStore
  ) {
    let inMemory: Bool
    #if DEBUG || SCREENSHOT_CAPTURE_BUILD
      inMemory = CandidateWorkspaceIsolation.isActive || isDemoEnabled
    #else
      inMemory = false
    #endif
    return (
      KeychainTokenStore(
        service: KeychainCredentialServices.ai, accountPrefix: "ai-provider", inMemory: inMemory),
      KeychainTokenStore(
        service: KeychainCredentialServices.repository, accountPrefix: "repository-provider",
        inMemory: inMemory),
      KeychainTokenStore(
        service: KeychainCredentialServices.deployment, accountPrefix: "deployment-provider",
        inMemory: inMemory)
    )
  }

  static func prepareRSSReaderFixture(in store: RSSReaderStore) {
    guard !CandidateWorkspaceIsolation.isActive else { return }
    #if DEBUG || SCREENSHOT_CAPTURE_BUILD
      ScreenshotDemoDataService.prepareRSSReaderFixtureIfEnabled(in: store)
    #endif
  }

  static func applyRequestedSurface(to store: WorkbenchStore) {
    guard !CandidateWorkspaceIsolation.isActive else { return }
    #if DEBUG || SCREENSHOT_CAPTURE_BUILD
      if isDemoEnabled {
        ScreenshotDemoDataService.applyRequestedSurfaceIfEnabled(to: store)
      }
    #endif
  }
}

extension WorkbenchLaunchCoordinator {
  #if DEBUG || SCREENSHOT_CAPTURE_BUILD
    // App.init resolves paths only. Build the isolated fixture after the
    // launch view appears, under the same lease as the rest of startup.
    static func demo(
      fileURL: URL, knowledgeRoot: URL?, isUITest: Bool,
      sessionRecovery: WorkbenchSessionRecovery? = nil
    ) -> WorkbenchLaunchCoordinator {
      let root = fileURL.deletingLastPathComponent()
      let library =
        knowledgeRoot ?? root.appendingPathComponent("KnowledgeLibrary", isDirectory: true)
      return WorkbenchLaunchCoordinator(
        persistence: WorkbenchPersistence(fileURL: fileURL),
        knowledgeLibraryService: KnowledgeLibraryService(rootURL: library),
        rssReaderFileURL: root.appendingPathComponent("RSSReader/reader.sqlite"),
        managedAttachmentFileStore: ManagedAttachmentFileStore(
          rootDirectoryURL: root.appendingPathComponent("ManagedAttachments", isDirectory: true)
        ),
        workspaceBackupDirectoryURL: root.appendingPathComponent(
          WorkspaceBackupService.automaticBackupDirectoryName, isDirectory: true),
        sessionRecovery: sessionRecovery,
        prepareExplicitFiles: { paths in
          try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
          try ScreenshotDemoDataService.preparePersistence(
            paths.persistence, resetsDraftRecovery: isUITest, discardsUnreadableFixture: isUITest,
            editorialAssets: isUITest
              || ProcessInfo.processInfo.environment[
                "PERSONAL_SITE_PUBLISHER_SCREENSHOT_REFERENCE"] == "1"
              ? [] : (StudioArtwork.covers + StudioArtwork.diagrams).compactMap(\.url))
        }
      )
    }
  #endif
}
