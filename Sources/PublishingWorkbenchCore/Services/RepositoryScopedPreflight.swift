import Foundation
import PublishingCoreSupport
import PublishingGitCore

/// Builds the tree a single-article commit would publish, without borrowing
/// unrelated edits or touching the real index. Shared committed dependencies
/// still participate in the build; only uncommitted changes outside scope are excluded.
enum RepositoryScopedPreflight {
  static func validatedResult(
    profile: SiteProfile, snapshot: RepositoryWorktreePublishSnapshot, pathScope: [String]?,
    git: GitCommandRunner, service: RepositoryPublishPreflightService,
    authorization: RepositoryPublishBuildAuthorization? = nil,
    overlay: RepositoryDraftPublishOverlay? = nil
  ) throws -> RepositoryPublishPreflightResult {
    let result =
      try pathScope == nil
      ? service.run(profile: profile, authorization: authorization)
      : run(
        profile: profile, snapshot: snapshot, git: git, service: service,
        authorization: authorization, overlay: overlay)
    if let request = result.authorizationRequest {
      throw RepositoryPublishBuildAuthorizationError.required(request)
    }
    guard !result.blocksPublication else {
      throw RepositoryWorktreePublishError.sitePreflightFailed(result.message)
    }
    return result
  }

  static func run(
    profile: SiteProfile, snapshot: RepositoryWorktreePublishSnapshot,
    git: GitCommandRunner, service: RepositoryPublishPreflightService,
    authorization: RepositoryPublishBuildAuthorization? = nil,
    overlay: RepositoryDraftPublishOverlay? = nil
  ) throws -> RepositoryPublishPreflightResult {
    let manager = FileManager.default
    let root = URL(fileURLWithPath: snapshot.repositoryRoot, isDirectory: true)
    let isJinfang =
      profile.siteKind == .jinfang
      || (profile.siteKind == .zola && JinfangSiteRepository.matches(rootURL: root))
    let temporary = manager.temporaryDirectory.appendingPathComponent(
      "RepoPress-Scoped-Preflight-\(UUID().uuidString)", isDirectory: true)
    try manager.createDirectory(
      at: temporary, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    defer {
      do { try manager.removeItem(at: temporary) } catch {
        // Best-effort private build cleanup.
      }
    }
    let source = temporary.appendingPathComponent("source", isDirectory: true)
    let index = temporary.appendingPathComponent("index")
    try manager.createDirectory(at: source, withIntermediateDirectories: true)
    func command(_ args: [String]) throws -> String {
      let result = git.run(
        args, rootURL: root, preserveStandardOutputWhitespace: true,
        environmentOverrides: ["GIT_INDEX_FILE": index.path])
      guard result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated else {
        throw RepositoryWorktreePublishError.sitePreflightFailed(result.output)
      }
      return result.standardOutput
    }
    _ = try command(["read-tree", snapshot.headSHA])
    let entries = try command(["ls-files", "--stage", "-z"])
    var checkoutPaths: [String] = []
    for record in entries.split(separator: "\0") {
      guard let tab = record.firstIndex(of: "\t"),
        let mode = record.split(separator: " ").first,
        mode == "100644" || mode == "100755"
      else {
        throw RepositoryWorktreePublishError.invalidRepository(
          "单篇构建快照不能包含符号链接或未展开的子模块。")
      }
      let path = String(record[record.index(after: tab)...])
      try validate(path)
      if !isJinfang || !JinfangPublishBuildSnapshot.isPrivatePayload(path) {
        checkoutPaths.append(path)
      }
    }
    if isJinfang {
      let result = git.run(
        ["checkout-index", "--prefix=\(source.path)/", "--stdin", "-z"], rootURL: root,
        inputLines: checkoutPaths, inputDelimiter: .nul,
        environmentOverrides: ["GIT_INDEX_FILE": index.path])
      guard result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated else {
        throw RepositoryWorktreePublishError.sitePreflightFailed(result.output)
      }
    } else {
      _ = try command(["checkout-index", "--all", "--prefix=\(source.path)/"])
    }
    for entry in snapshot.entries {
      try validate(entry.path)
      if entry.kind == .renamed, let oldPath = entry.sourcePath, oldPath != entry.path {
        try validate(oldPath)
        let old = source.appendingPathComponent(oldPath)
        if manager.fileExists(atPath: old.path) { try manager.removeItem(at: old) }
      }
      let target = source.appendingPathComponent(entry.path)
      if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
      if isJinfang && JinfangPublishBuildSnapshot.isPrivatePayload(entry.path) { continue }
      if entry.kind == .deleted { continue }
      guard entry.mode == "100644" || entry.mode == "100755" else {
        throw RepositoryWorktreePublishError.snapshotDrift
      }
      let fileRoot = overlay.flatMap { $0.path == entry.path ? $0.root : nil } ?? root
      let data = try BoundedFileReader.data(
        relativePath: entry.path, under: fileRoot, maximumByteCount: 256 * 1_024 * 1_024)
      guard Int64(data.count) == entry.byteSize else {
        throw RepositoryWorktreePublishError.snapshotDrift
      }
      try manager.createDirectory(
        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: target, options: .atomic)
      let oid = try command(["hash-object", "--no-filters", "--", target.path])
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard oid == entry.blobOID else { throw RepositoryWorktreePublishError.snapshotDrift }
      try manager.setAttributes(
        [.posixPermissions: entry.mode == "100755" ? 0o755 : 0o644],
        ofItemAtPath: target.path)
    }
    if isJinfang {
      _ = try JinfangPublishBuildSnapshot.installEvidence(from: root, to: source, indexURL: index)
    }
    // Installed runtime dependencies are not publication content. Preserve
    // them for Node generators; the engine's existing staged-link check still
    // rejects dependencies escaping the build copy.
    if [.astro, .vitePress, .hexo, .quartz, .docusaurus].contains(profile.siteKind) {
      let dependencies = root.appendingPathComponent("node_modules", isDirectory: true)
      let destination = source.appendingPathComponent("node_modules", isDirectory: true)
      if manager.fileExists(atPath: dependencies.path),
        !manager.fileExists(atPath: destination.path)
      {
        _ = try RepositoryPublishBuildSnapshot.copy(
          from: dependencies, to: destination, allowedLinkRoot: source)
      }
    }
    var stagedProfile = profile
    if isJinfang { stagedProfile.siteKind = .jinfang }
    stagedProfile.localRepositoryRootPath = source.path
    return service.run(
      profile: stagedProfile, authorization: authorization,
      originalRepositoryPath: snapshot.repositoryRoot)
  }

  private static func validate(_ path: String) throws {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard !parts.isEmpty,
      !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.lowercased() == ".git" }
      ),
      !path.contains("\\"), !path.contains(":")
    else { throw RepositoryWorktreePublishError.snapshotDrift }
  }
}
