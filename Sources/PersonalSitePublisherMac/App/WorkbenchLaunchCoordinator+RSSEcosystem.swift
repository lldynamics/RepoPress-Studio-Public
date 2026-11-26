import Foundation
import PublishingKnowledgeCore

extension WorkbenchLaunchCoordinator {
  static func sharedDigestOutputURL(
    isSharedInboxEnabled: Bool = SharedInboxAccessPolicy.isEnabled,
    appGroupContainerURL: () -> URL? = {
      FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: ExternalKnowledgeImportCoordinator.appGroupIdentifier
      )
    }
  ) -> URL? {
    guard isSharedInboxEnabled, let containerURL = appGroupContainerURL() else { return nil }
    return
      containerURL
      .appendingPathComponent("RSSReader", isDirectory: true)
      .appendingPathComponent("unread_digest.json", isDirectory: false)
  }

  func configureRSSEcosystem(
    for rssStore: RSSReaderStore,
    sharedDigestURL: URL? = WorkbenchLaunchCoordinator.sharedDigestOutputURL(),
    isSharedInboxEnabled: Bool = SharedInboxAccessPolicy.isEnabled,
    notificationHandler: (@Sendable @MainActor ([RSSImportantArticleNotificationEvent]) -> Void)? =
      nil
  ) {
    if isSharedInboxEnabled {
      ExternalKnowledgeImportCoordinator.shared.setRSSReaderStore(rssStore)
    }
    rssStore.configureSharedDigestOutputURL(sharedDigestURL)
    let resolvedHandler =
      notificationHandler
      ?? { events in
        Task { @MainActor in
          await RSSNotificationCoordinator.shared.deliver(events)
        }
      }
    rssStore.registerImportantNotificationHandler(resolvedHandler)
  }

  @discardableResult
  func activateReadyRuntimeIfNeeded(
    rssStore: RSSReaderStore,
    defaults: UserDefaults = .standard,
    startBackupScheduler: () -> Void,
    onReady: () -> Void
  ) -> Bool {
    guard beginReadyServicesIfNeeded() else { return false }
    onReady()
    if CandidateWorkspaceIsolation.allowsBackgroundServices(isSafeMode: isSafeMode) {
      startBackupScheduler()
    }
    startBackgroundRefreshIfNeeded(for: rssStore, defaults: defaults)
    return true
  }
}
