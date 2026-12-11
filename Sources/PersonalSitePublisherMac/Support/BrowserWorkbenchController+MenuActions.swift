import Foundation

extension BrowserWorkbenchController {
  static let menuBarVisibleKey = "BrowserWorkbenchMenuBarVisible"

  var menuBarSystemImage: String {
    if starting { return "arrow.triangle.2.circlepath" }
    guard running else { return "square.and.pencil" }
    return activeRemoteOrigin != nil ? "laptopcomputer.and.iphone" : "globe"
  }

  var onlineRemoteDeviceCount: Int {
    devices.filter { $0.isOnline && !$0.isLocal }.count
  }

  func dismissMessage() {
    reportConnectionMessage(nil)
  }

  func activeWorkbenchAddressURL() -> URL? {
    guard running else { return nil }
    if let activeRemoteOrigin {
      return activeRemoteOrigin
    }
    do {
      return try localBrowserLink()
    } catch {
      return nil
    }
  }

  func renameDevice(id: String, name: String) {
    do {
      try updateConnectedDeviceName(id: id, name: name)
      reportConnectionMessage(String(localized: "已更新设备名称。"))
    } catch {
      reportConnectionMessage(error.localizedDescription)
    }
  }

  func selectSiteFromMenu(_ profileID: UUID, coordinator: WorkbenchLaunchCoordinator) {
    guard let store = coordinator.store, store.activeProfileID != profileID else { return }
    let canKeepLocalServiceRunning = running && activeRemoteOrigin == nil
    if canKeepLocalServiceRunning {
      pendingAutoRebindTargetID = profileID
    }
    defer {
      if pendingAutoRebindTargetID == profileID {
        pendingAutoRebindTargetID = nil
      }
    }
    store.selectProfile(profileID)
    if canKeepLocalServiceRunning {
      rebindActiveSiteAfterMenuSelection(coordinator: coordinator)
    }
  }

  func broadcastMutationIfNeeded(
    path: String, result: [String: Any], coordinator: WorkbenchLaunchCoordinator
  ) {
    guard let store = coordinator.store else { return }
    switch path {
    case "/api/create", "/api/save", "/api/replace-confirm", "/api/version-restore":
      server.broadcast(event: "drafts-changed", payload: ["path": path])
    case "/api/site/create", "/api/site/save", "/api/site/settings":
      server.broadcast(
        event: "site-changed",
        payload: ["siteID": store.activeProfileID.uuidString, "siteName": store.activeProfile.name])
    case "/api/site/switch":
      if result["switched"] as? Bool == true {
        server.broadcast(
          event: "site-changed",
          payload: [
            "siteID": store.activeProfileID.uuidString, "siteName": store.activeProfile.name,
          ])
      }
    case "/api/publish/confirm", "/api/site/publish-all":
      server.broadcast(event: "publish-status", payload: ["publishing": false, "path": path])
    case "/api/site/preflight", "/api/site/scan":
      server.broadcast(
        event: "health-changed", payload: ["version": store.contentHealthSnapshotVersion])
    case "/api/library/convert-to-draft":
      server.broadcast(event: "drafts-changed", payload: ["path": path])
      server.broadcast(event: "library-changed", payload: ["path": path])
    case "/api/library/create", "/api/library/save", "/api/library/import-confirm",
      "/api/library/recycle", "/api/library/recycle-restore", "/api/library/recycle-delete",
      "/api/library/folder-create", "/api/library/folder-update", "/api/library/folder-delete",
      "/api/library/document-update", "/api/library/collection-save",
      "/api/library/collection-remove", "/api/library/source-apply", "/api/library/restore":
      server.broadcast(event: "library-changed", payload: ["path": path])
    default:
      break
    }
  }
}
