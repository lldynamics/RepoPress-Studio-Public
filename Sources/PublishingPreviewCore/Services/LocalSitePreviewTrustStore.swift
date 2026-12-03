import CryptoKit
import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

#if canImport(Darwin)
  import Darwin
#endif

public enum LocalSitePreviewExecutionFingerprint {
  static let maximumManifestByteCount = 1 * 1_024 * 1_024

  public struct ManifestSnapshot: Sendable {
    fileprivate let entries: [ManifestEntry]

    func data(relativePath: String) -> Data? {
      entries.first { $0.relativePath == relativePath }?.data
    }
  }

  fileprivate struct ManifestEntry: Sendable {
    let relativePath: String
    let data: Data?
  }

  private struct ManifestDigestComponent: Codable {
    let relativePath: String
    let state: String
    let contentDigest: String?
  }

  private struct FingerprintMaterial: Codable {
    let profileID: UUID
    let canonicalRootPath: String
    let siteKind: SiteKind
    let executablePath: String
    let resolvedExecutablePath: String
    let arguments: [String]
    let command: String
    let manifestRelativePaths: [String]
    let manifestDigest: String
    let singleLaunchAuthorization: Bool?
  }

  public static func manifestRelativePaths(for siteKind: SiteKind) -> [String] {
    switch siteKind {
    case .astro, .vitePress, .nextJS, .hexo, .docusaurus:
      return ["package.json"]
    case .jinfang:
      return ["package.json", "engine/dev.mjs", "build.sh"]
    case .quartz:
      return [
        "package.json", "quartz.config.ts", "quartz.layout.ts", "quartz/bootstrap-cli.mjs",
      ]
    case .jekyll:
      return ["Gemfile", "Gemfile.lock"]
    case .zola, .hugo, .foam, .mkDocs:
      return []
    }
  }

  /// Jinfang's entrypoint imports engine code and launches repository shell helpers.
  /// Include the bounded executable source set so edited imports invalidate trust too.
  private static func manifestRelativePaths(rootPath: String, siteKind: SiteKind) throws -> [String]
  {
    var paths = manifestRelativePaths(for: siteKind)
    let root = URL(fileURLWithPath: rootPath, isDirectory: true)
    switch siteKind {
    case .astro:
      paths.append(contentsOf: [
        ".npmrc", ".yarnrc.yml", "tsconfig.json",
        "astro.config.mjs", "astro.config.js", "astro.config.ts",
        "astro.config.mts", "astro.config.cjs", "astro.config.cts",
      ])
    case .nextJS:
      paths.append(contentsOf: [
        ".npmrc", ".yarnrc.yml", "tsconfig.json",
        "next.config.mjs", "next.config.js", "next.config.ts",
        "next.config.cjs", "next.config.mts", "next.config.cts",
        "velite.config.js", "velite.config.ts", "velite.config.mjs",
        "velite.config.cjs", "velite.config.mts", "velite.config.cts",
        "contentlayer.config.js", "contentlayer.config.ts", "contentlayer.config.mjs",
        "contentlayer.config.cjs", "contentlayer.config.mts", "contentlayer.config.cts",
      ])
    case .vitePress:
      paths.append(contentsOf: [
        ".npmrc", ".yarnrc.yml", "tsconfig.json",
        ".vitepress/config.js", ".vitepress/config.ts",
        ".vitepress/config.mjs", ".vitepress/config.mts",
        ".vitepress/config.cjs", ".vitepress/config.cts",
      ])
      try collectVitePressConfigFiles(under: root, into: &paths)
      let docsRoot = root.appendingPathComponent("docs", isDirectory: true)
      if pathExistsWithoutFollowing(at: docsRoot) {
        let values = try docsRoot.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
          throw CocoaError(.fileReadNoPermission)
        }
        var docsPaths: [String] = []
        try collectVitePressConfigFiles(under: docsRoot, into: &docsPaths)
        paths.append(contentsOf: docsPaths.map { "docs/" + $0 })
      }
    case .docusaurus:
      paths.append(contentsOf: [
        ".npmrc", ".yarnrc.yml", "tsconfig.json",
        "docusaurus.config.js", "docusaurus.config.ts",
        "docusaurus.config.mjs", "docusaurus.config.cjs",
        "docusaurus.config.mts", "docusaurus.config.cts",
      ])
    case .hexo:
      paths.append(contentsOf: [".npmrc", ".yarnrc.yml", "tsconfig.json", "_config.yml"])
      try collectBoundedTree(
        under: root,
        directories: ["scripts"],
        allowedExtensions: ["js", "mjs", "cjs", "ts", "mts", "cts"],
        optionalMissingDirectories: ["scripts"],
        into: &paths
      )
    case .quartz:
      paths.append(contentsOf: [".npmrc", ".yarnrc.yml", "tsconfig.json"])
      try collectBoundedTree(
        under: root,
        directories: ["quartz"],
        allowedExtensions: ["ts", "tsx", "mjs", "js", "cjs", "mts", "cts"],
        optionalMissingDirectories: ["quartz"],
        into: &paths
      )
    case .jinfang:
      paths.append(contentsOf: [".npmrc", ".yarnrc.yml", "tsconfig.json"])
      try collectBoundedTree(
        under: root,
        directories: ["engine", "scripts"],
        allowedExtensions: ["mjs", "js", "cjs", "ts", "mts", "cts", "sh", "py"],
        optionalMissingDirectories: ["scripts"],
        into: &paths
      )
    case .jekyll:
      paths.append(contentsOf: ["_config.yml", ".bundle/config"])
      try collectBoundedTree(
        under: root,
        directories: ["_plugins"],
        allowedExtensions: ["rb"],
        optionalMissingDirectories: ["_plugins"],
        into: &paths
      )
    case .zola, .hugo, .foam, .mkDocs:
      break
    }
    return Array(Set(paths)).sorted()
  }

  public static func requiresSingleLaunchAuthorization(for siteKind: SiteKind) -> Bool {
    switch siteKind {
    case .quartz, .jekyll, .vitePress: true
    default: false
    }
  }

  private static func collectVitePressConfigFiles(
    under root: URL,
    into paths: inout [String]
  ) throws {
    let vitepressDirectory = root.appendingPathComponent(".vitepress", isDirectory: true)
    guard pathExistsWithoutFollowing(at: vitepressDirectory) else { return }
    let values = try vitepressDirectory.resourceValues(
      forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
    )
    guard values.isDirectory == true, values.isSymbolicLink != true else {
      throw CocoaError(.fileReadNoPermission)
    }
    var inspectedCount = 0
    for entry in try FileManager.default.contentsOfDirectory(
      at: vitepressDirectory,
      includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
      options: []
    ) {
      inspectedCount += 1
      guard inspectedCount <= 512 else { throw CocoaError(.fileReadTooLarge) }
      let name = entry.lastPathComponent
      guard name.hasPrefix("config.") else { continue }
      let entryValues = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard entryValues.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
      if entryValues.isDirectory != true {
        paths.append(".vitepress/\(name)")
      }
    }
  }

  private static func collectBoundedTree(
    under root: URL,
    directories: [String],
    allowedExtensions: Set<String>,
    optionalMissingDirectories: Set<String>,
    into paths: inout [String]
  ) throws {
    var pending = directories
    var visitedCount = 0
    while let relativeDirectory = pending.popLast() {
      let directory = root.appendingPathComponent(relativeDirectory, isDirectory: true)
      if optionalMissingDirectories.contains(relativeDirectory),
        !pathExistsWithoutFollowing(at: directory)
      {
        continue
      }
      let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard values.isDirectory == true, values.isSymbolicLink != true else {
        throw CocoaError(.fileReadNoPermission)
      }
      for entry in try FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: []
      ) {
        if entry.lastPathComponent == ".DS_Store" { continue }
        visitedCount += 1
        guard visitedCount <= 512 else { throw CocoaError(.fileReadTooLarge) }
        let relative = relativeDirectory + "/" + entry.lastPathComponent
        let entryValues = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard entryValues.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
        if entryValues.isDirectory == true {
          pending.append(relative)
        } else if allowedExtensions.contains(entry.pathExtension.lowercased()) {
          paths.append(relative)
        }
      }
    }
  }

  public static func captureManifest(
    rootPath: String,
    siteKind: SiteKind
  ) throws -> ManifestSnapshot {
    let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
    let entries = try manifestRelativePaths(rootPath: rootPath, siteKind: siteKind).map {
      relativePath in
      let fileURL = rootURL.appendingPathComponent(relativePath, isDirectory: false)
      guard pathExistsWithoutFollowing(at: fileURL) else {
        return ManifestEntry(relativePath: relativePath, data: nil)
      }
      let data = try BoundedFileReader.data(
        relativePath: relativePath,
        under: rootURL,
        maximumByteCount: maximumManifestByteCount
      )
      return ManifestEntry(relativePath: relativePath, data: data)
    }
    return ManifestSnapshot(entries: entries)
  }

  public static func manifestDigest(
    rootPath: String,
    siteKind: SiteKind
  ) throws -> String {
    try digest(snapshot: captureManifest(rootPath: rootPath, siteKind: siteKind))
  }

  public static func makeIdentity(
    profileID: UUID,
    rootPath: String,
    siteKind: SiteKind,
    executablePath: String,
    arguments: [String],
    command: String,
    manifestSnapshot: ManifestSnapshot? = nil
  ) throws -> LocalSitePreviewExecutionIdentity {
    let canonicalRootPath = URL(fileURLWithPath: rootPath, isDirectory: true)
      .standardizedFileURL
      .resolvingSymlinksInPath()
      .path
    let standardizedExecutablePath = URL(fileURLWithPath: executablePath)
      .standardizedFileURL
      .path
    let resolvedExecutablePath = URL(fileURLWithPath: standardizedExecutablePath)
      .resolvingSymlinksInPath()
      .standardizedFileURL
      .path
    let manifestRelativePaths = try manifestRelativePaths(
      rootPath: canonicalRootPath, siteKind: siteKind)
    let snapshot =
      try manifestSnapshot
      ?? captureManifest(
        rootPath: canonicalRootPath,
        siteKind: siteKind
      )
    let manifestDigest = try digest(snapshot: snapshot)
    let material = FingerprintMaterial(
      profileID: profileID,
      canonicalRootPath: canonicalRootPath,
      siteKind: siteKind,
      executablePath: standardizedExecutablePath,
      resolvedExecutablePath: resolvedExecutablePath,
      arguments: arguments,
      command: command,
      manifestRelativePaths: manifestRelativePaths,
      manifestDigest: manifestDigest,
      singleLaunchAuthorization:
        siteKind == .jekyll || siteKind == .vitePress ? true : nil
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let fingerprint = sha256(try encoder.encode(material))
    return LocalSitePreviewExecutionIdentity(
      profileID: profileID,
      canonicalRootPath: canonicalRootPath,
      siteKind: siteKind,
      executablePath: standardizedExecutablePath,
      resolvedExecutablePath: resolvedExecutablePath,
      arguments: arguments,
      command: command,
      manifestRelativePaths: manifestRelativePaths,
      manifestDigest: manifestDigest,
      fingerprint: fingerprint
    )
  }

  public static func currentIdentity(
    for plan: LocalSitePreviewPlan,
    plannedIdentity: LocalSitePreviewExecutionIdentity
  ) throws -> LocalSitePreviewExecutionIdentity {
    try makeIdentity(
      profileID: plannedIdentity.profileID,
      rootPath: plan.rootPath,
      siteKind: plan.siteKind,
      executablePath: plan.executablePath,
      arguments: plan.arguments,
      command: plan.command
    )
  }

  private static func digest(snapshot: ManifestSnapshot) throws -> String {
    let components = snapshot.entries.map { entry in
      ManifestDigestComponent(
        relativePath: entry.relativePath,
        state: entry.data == nil ? "missing" : "contents",
        contentDigest: entry.data.map(sha256)
      )
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return sha256(try encoder.encode(components))
  }

  private static func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func pathExistsWithoutFollowing(at url: URL) -> Bool {
    #if canImport(Darwin)
      var metadata = stat()
      return url.path.withCString { Darwin.lstat($0, &metadata) } == 0
    #else
      return (try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])) != nil
    #endif
  }
}

public final class LocalSitePreviewTrustStore: Sendable {
  private static let schemaVersion = 1
  private static let maximumStoreByteCount = 512 * 1_024

  private struct Document: Codable {
    let schemaVersion: Int
    var records: [Record]
  }

  private struct Record: Codable, Hashable {
    let profileID: UUID
    let canonicalRootPath: String
    let siteKind: SiteKind
    let executablePath: String
    let resolvedExecutablePath: String
    let arguments: [String]
    let command: String
    let manifestRelativePaths: [String]
    let manifestDigest: String
    let fingerprint: String
    let authorizedAt: Date

    init(identity: LocalSitePreviewExecutionIdentity, authorizedAt: Date) {
      profileID = identity.profileID
      canonicalRootPath = identity.canonicalRootPath
      siteKind = identity.siteKind
      executablePath = identity.executablePath
      resolvedExecutablePath = identity.resolvedExecutablePath
      arguments = identity.arguments
      command = identity.command
      manifestRelativePaths = identity.manifestRelativePaths
      manifestDigest = identity.manifestDigest
      fingerprint = identity.fingerprint
      self.authorizedAt = authorizedAt
    }

    func matches(_ identity: LocalSitePreviewExecutionIdentity) -> Bool {
      profileID == identity.profileID
        && canonicalRootPath == identity.canonicalRootPath
        && siteKind == identity.siteKind
        && executablePath == identity.executablePath
        && resolvedExecutablePath == identity.resolvedExecutablePath
        && arguments == identity.arguments
        && command == identity.command
        && manifestRelativePaths == identity.manifestRelativePaths
        && manifestDigest == identity.manifestDigest
        && fingerprint == identity.fingerprint
    }

    func belongs(to identity: LocalSitePreviewExecutionIdentity) -> Bool {
      profileID == identity.profileID && canonicalRootPath == identity.canonicalRootPath
    }
  }

  let fileURL: URL
  let maximumRecordCount: Int

  private let fileSystem: SendableFileManager
  private let lock = NSLock()
  private var fileManager: FileManager { fileSystem.value }

  public init(
    fileURL: URL? = nil,
    maximumRecordCount: Int = 64,
    fileManager: FileManager = .default
  ) {
    fileSystem = SendableFileManager(fileManager)
    self.fileURL = fileURL ?? Self.defaultFileURL(fileManager: fileManager)
    self.maximumRecordCount = min(max(maximumRecordCount, 1), 256)
  }

  static func defaultFileURL(fileManager: FileManager = .default) -> URL {
    guard
      let supportURL = fileManager.urls(
        for: .applicationSupportDirectory,
        in: .userDomainMask
      ).first
    else {
      return URL(fileURLWithPath: "/.repopress-application-support-unavailable", isDirectory: true)
        .appendingPathComponent("local-site-preview-trust.json")
    }
    return
      supportURL
      .appendingPathComponent("RepoPress Studio", isDirectory: true)
      .appendingPathComponent("local-site-preview-trust.json")
  }

  public func isAuthorized(_ identity: LocalSitePreviewExecutionIdentity) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !identity.fingerprint.isEmpty else { return false }
    do {
      return try loadDocument().records.contains { $0.matches(identity) }
    } catch {
      return false
    }
  }

  public func authorize(_ identity: LocalSitePreviewExecutionIdentity) throws {
    lock.lock()
    defer { lock.unlock() }
    guard !identity.fingerprint.isEmpty else {
      throw LocalSitePreviewError.executionPlanChanged
    }

    let existingRecords: [Record]
    do {
      existingRecords = try loadDocument().records
    } catch {
      // Preserve unreadable, corrupt, and newer-schema records for recovery.
      // Confirmation cannot silently replace another site's trust data.
      throw LocalSitePreviewError.authorizationStoreUnavailable(error.localizedDescription)
    }
    var records = existingRecords.filter { !$0.belongs(to: identity) }
    records.append(Record(identity: identity, authorizedAt: Date()))
    records.sort { $0.authorizedAt > $1.authorizedAt }
    if records.count > maximumRecordCount {
      records.removeLast(records.count - maximumRecordCount)
    }
    do {
      try write(Document(schemaVersion: Self.schemaVersion, records: records))
    } catch {
      throw LocalSitePreviewError.authorizationStoreUnavailable(error.localizedDescription)
    }
  }

  public func invalidate(_ identity: LocalSitePreviewExecutionIdentity) {
    lock.lock()
    defer { lock.unlock() }
    do {
      var document = try loadDocument()
      let originalCount = document.records.count
      document.records.removeAll { $0.belongs(to: identity) }
      guard document.records.count != originalCount else { return }
      try write(document)
    } catch {
      // Identity revalidation still rejects the changed plan in this process;
      // invalidation is best-effort when the backing store is unavailable.
      return
    }
  }

  /// Uses a single authorization exactly once. A failed write must prevent
  /// execution, since otherwise the old grant could be replayed later.
  public func consume(_ identity: LocalSitePreviewExecutionIdentity) throws {
    lock.lock()
    defer { lock.unlock() }
    do {
      var document = try loadDocument()
      guard document.records.contains(where: { $0.matches(identity) }) else {
        throw LocalSitePreviewError.authorizationRequired
      }
      document.records.removeAll { $0.matches(identity) }
      try write(document)
    } catch let error as LocalSitePreviewError {
      throw error
    } catch {
      throw LocalSitePreviewError.authorizationStoreUnavailable(error.localizedDescription)
    }
  }

  private func loadDocument() throws -> Document {
    try validateContainerDirectoryIfPresent()
    if isSymbolicLink(at: fileURL) {
      throw CocoaError(.fileReadNoPermission)
    }
    guard fileManager.fileExists(atPath: fileURL.path) else {
      return Document(schemaVersion: Self.schemaVersion, records: [])
    }
    let data = try BoundedFileReader.data(
      at: fileURL,
      maximumByteCount: Self.maximumStoreByteCount
    )
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let document = try decoder.decode(Document.self, from: data)
    guard document.schemaVersion == Self.schemaVersion,
      document.records.count <= maximumRecordCount
    else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return document
  }

  private func write(_ document: Document) throws {
    try validateContainerDirectoryIfPresent()
    guard !isSymbolicLink(at: fileURL) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    let parentURL = fileURL.deletingLastPathComponent()
    try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
    try validateContainerDirectoryIfPresent()
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(document)
    guard data.count <= Self.maximumStoreByteCount else {
      throw CocoaError(.fileWriteOutOfSpace)
    }
    try data.write(to: fileURL, options: .atomic)
    guard !isSymbolicLink(at: fileURL) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
  }

  /// The trust document must never be redirected through a substituted app
  /// support directory. The final container is the app-owned boundary; its
  /// ancestors may legitimately contain platform symlinks (for example /var).
  private func validateContainerDirectoryIfPresent() throws {
    let parentURL = fileURL.deletingLastPathComponent()
    #if canImport(Darwin)
      var metadata = stat()
      let result = parentURL.path.withCString { Darwin.lstat($0, &metadata) }
      if result != 0 {
        if errno == ENOENT { return }
        throw CocoaError(.fileReadNoPermission)
      }
      guard (metadata.st_mode & S_IFMT) == S_IFDIR else {
        throw CocoaError(.fileReadNoPermission)
      }
    #else
      guard fileManager.fileExists(atPath: parentURL.path) else { return }
      let values = try parentURL.resourceValues(forKeys: [
        .isDirectoryKey,
        .isSymbolicLinkKey,
      ])
      guard values.isDirectory == true, values.isSymbolicLink != true else {
        throw CocoaError(.fileReadNoPermission)
      }
    #endif
  }

  private func isSymbolicLink(at url: URL) -> Bool {
    #if canImport(Darwin)
      var metadata = stat()
      guard url.path.withCString({ Darwin.lstat($0, &metadata) }) == 0 else {
        return false
      }
      return (metadata.st_mode & S_IFMT) == S_IFLNK
    #else
      return (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    #endif
  }
}
