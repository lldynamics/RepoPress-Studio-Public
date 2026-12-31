import CryptoKit
import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

extension WorkspaceBackupScheduler {
  // A copy may share the original ID, and a replacement can reuse the path.
  // Bind both without reading a manifest on the UI thread.
  private static func scope(for store: WorkbenchStore) -> String {
    let path = store.persistenceStore.persistence.fileURL.standardizedFileURL.path
    let identity = (store.workspaceDataID?.uuidString ?? "legacy") + "\0" + path
    return SHA256.hash(data: Data(identity.utf8)).prefix(16)
      .map { String(format: "%02x", $0) }.joined()
  }

  package static func settingsKey(for store: WorkbenchStore) -> String {
    "workspaceBackupScheduleV2." + scope(for: store)
  }

  static func latestKey(for store: WorkbenchStore) -> String {
    if store.workspaceDataID != nil { return settingsKey(for: store) + ".latest" }
    return settingsKey + ".latest."
      + store.persistenceStore.persistence.fileURL.standardizedFileURL.path
  }

  static func automaticBackupFilePrefix(for store: WorkbenchStore) -> String {
    WorkspaceBackupService.automaticBackupFilePrefix + scope(for: store) + "-"
  }

  static func loadScopedSettings(
    from defaults: UserDefaults, key: String, latestKey: String, defaultFolder: URL?,
    hasDataID: Bool
  ) -> WorkspaceBackupScheduleSettings {
    let decoder = JSONDecoder()
    do {
      if let data = defaults.data(forKey: key) {
        return try decoder.decode(WorkspaceBackupScheduleSettings.self, from: data)
      }
      guard let data = defaults.data(forKey: settingsKey) else {
        return WorkspaceBackupScheduleSettings()
      }
      let legacy = try decoder.decode(WorkspaceBackupScheduleSettings.self, from: data)
      // A global destination alone does not prove ownership. Never let the
      // first workspace opened after upgrade claim another workspace's plan.
      // V1 records had a path, but no manifest ID. A managed workspace
      // must opt in again even if it happens to reuse that path.
      guard !hasDataID, let recordData = defaults.data(forKey: latestKey),
        let lastPath = legacy.lastBackupPath,
        let destination = legacy.destinationPath.map({ URL(fileURLWithPath: $0) }) ?? defaultFolder
      else { return disabledSettings(for: legacy) }
      let record = try decoder.decode(BackupRecord.self, from: recordData)
      guard record.isAutomatic,
        record.url.standardizedFileURL.path
          == URL(fileURLWithPath: lastPath).standardizedFileURL.path,
        record.url.deletingLastPathComponent().standardizedFileURL.path
          == destination.standardizedFileURL.path
      else { return disabledSettings(for: legacy) }
      defaults.set(data, forKey: key)
      return legacy
    } catch {
      return disabledSettings(for: nil)
    }
  }

  private static func disabledSettings(
    for legacy: WorkspaceBackupScheduleSettings?
  ) -> WorkspaceBackupScheduleSettings {
    guard legacy?.frequency != .off else { return WorkspaceBackupScheduleSettings() }
    return WorkspaceBackupScheduleSettings(
      lastError: CoreL10n.text("无法确认旧备份计划的归属。自动备份已关闭，请在当前工作区重新选择保存位置并开启。"))
  }

  nonisolated static func makeAutomaticBackupFilename(prefix: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let suffix = UUID().uuidString.lowercased()
    let timestamp = formatter.string(from: Date())
    return "\(prefix)\(timestamp)-\(suffix).psworkspacebackup"
  }

  nonisolated static func nextAvailableBackupURL(
    in folderURL: URL,
    fileManager: FileManager,
    makeFilename: () -> String
  ) -> URL {
    // A final package path may be used as the manual backup's creation target.
    // Never arm cleanup for a path that existed before this operation.
    while true {
      let candidate = folderURL.appendingPathComponent(makeFilename(), isDirectory: true)
      guard fileManager.fileExists(atPath: candidate.path) else { return candidate }
    }
  }
}
