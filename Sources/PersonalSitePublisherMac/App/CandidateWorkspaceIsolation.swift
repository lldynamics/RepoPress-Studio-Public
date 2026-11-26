import Darwin
import Foundation

/// Explicit, persistent synthetic storage for independently identified acceptance builds.
/// No fixture is seeded or reset here; a missing or invalid configuration never falls back.
enum CandidateWorkspaceIsolation {
  static let identityPrefix = "com.jinfang.PersonalSitePublisherMac.exitrescue"
  static let rootKey = "RepoPressSyntheticWorkspaceRoot"
  static let markerName = ".repopress-synthetic-workspace.json"

  static var isActive: Bool {
    Bundle.main.bundleIdentifier?.hasPrefix(identityPrefix) == true
      || Bundle.main.object(forInfoDictionaryKey: rootKey) != nil
  }

  @MainActor
  static func legacyAvailable(
    _ probe: @MainActor () -> Bool, isCandidate: Bool = isActive
  ) -> Bool {
    !isCandidate && probe()
  }

  static func allowsBackgroundServices(isSafeMode: Bool, isCandidate: Bool = isActive) -> Bool {
    !isSafeMode && !isCandidate
  }

  static func validatedRoot(bundleID: String?, info: [String: Any]) throws -> URL? {
    let candidate = bundleID?.hasPrefix(identityPrefix) == true
    guard candidate || info[rootKey] != nil else { return nil }
    guard candidate, let bundleID, let path = info[rootKey] as? String,
      path.hasPrefix("/"), !path.isEmpty
    else { throw IsolationError.invalidConfiguration }
    let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    guard root.lastPathComponent == "synthetic-workspace",
      root.resolvingSymlinksInPath().path == root.path,
      (try root.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true
    else { throw IsolationError.invalidConfiguration }
    let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
    guard (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
      (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700
    else { throw IsolationError.invalidConfiguration }
    let marker = root.appendingPathComponent(markerName)
    let markerAttributes = try FileManager.default.attributesOfItem(atPath: marker.path)
    guard (markerAttributes[.type] as? FileAttributeType) == .typeRegular,
      (markerAttributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
      (markerAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o600,
      (markerAttributes[.referenceCount] as? NSNumber)?.intValue == 1
    else { throw IsolationError.invalidConfiguration }
    guard marker.resolvingSymlinksInPath().path == marker.path,
      let value = try JSONSerialization.jsonObject(with: Data(contentsOf: marker))
        as? [String: String],
      value["bundleIdentifier"] == bundleID,
      value["purpose"] == "synthetic-exit-acceptance-v1"
    else { throw IsolationError.invalidConfiguration }
    try rejectSymbolicLinks(in: root)
    return root
  }

  static var runtimeRoot: URL? {
    guard isActive else { return nil }
    do {
      return try validatedRoot(
        bundleID: Bundle.main.bundleIdentifier, info: Bundle.main.infoDictionary ?? [:])
    } catch {
      fatalError("Invalid synthetic workspace; refusing production storage fallback")
    }
  }

  static func disableBackgroundTransfers(defaults: UserDefaults) {
    defaults.set(false, forKey: "knowledgeNoteICloudAutoBackupEnabled")
    defaults.set(false, forKey: "knowledgeNoteICloudSyncEnabled")
    defaults.removeObject(forKey: "workspaceBackupScheduleV1")
  }

  private static func rejectSymbolicLinks(in directory: URL) throws {
    for url in try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey])
    {
      let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      guard values.isSymbolicLink != true,
        (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
        values.isDirectory == true
          || ((attributes[.type] as? FileAttributeType) == .typeRegular
            && (attributes[.referenceCount] as? NSNumber)?.intValue == 1)
      else { throw IsolationError.invalidConfiguration }
      if values.isDirectory == true { try rejectSymbolicLinks(in: url) }
    }
  }

  enum IsolationError: Error {
    case invalidConfiguration
  }
}
