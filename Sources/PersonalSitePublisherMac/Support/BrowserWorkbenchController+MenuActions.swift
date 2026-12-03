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
}
