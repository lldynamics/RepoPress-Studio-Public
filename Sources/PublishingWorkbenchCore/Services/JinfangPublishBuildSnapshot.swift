import CryptoKit
import Darwin
import Foundation
import PublishingCoreSupport
import PublishingGitCore

/// Freezes the current build inputs without copying private material, generated
/// output, Git objects, hooks, credentials or worktree pointers. Only the index's
/// tracked-path evidence and the ignore decisions used by check.sh are recreated.
enum JinfangPublishBuildSnapshot {
  private static let git = GitCommandRunner(maximumOutputBytes: 128 * 1_024 * 1_024)

  static func isPrivatePayload(_ path: String) -> Bool {
    let parts = path.split(separator: "/")
    return parts.first == "private"
      || (["content", "static"].contains(String(parts.first ?? "")) && parts.contains("private"))
  }

  static func copy(from root: URL, to destination: URL, evidenceRoot: URL? = nil) throws -> String {
    let evidenceRoot = evidenceRoot ?? root
    let paths = try command(
      ["ls-files", "--cached", "--others", "--exclude-standard", "-z"], at: root)
    var included = Set(paths.split(separator: "\0").map(String.init))
    // Ignored publishable inputs are still inspected by the site's privacy guard.
    // Omitting those files could turn a genuine boundary failure into a pass.
    let sourceRoots = ["content", "static"]
    var ancestors = Set<String>()
    for path in included {
      var parts = path.split(separator: "/")
      while parts.count > 1 {
        parts.removeLast()
        ancestors.insert(parts.joined(separator: "/"))
      }
    }
    included.formUnion(ancestors)
    let digest = try RepositoryPublishBuildSnapshot.copy(
      from: root, to: destination,
      includeEntry: { path in
        let parts = path.split(separator: "/")
        guard parts.first != ".git", parts.first != ".cache",
          parts.first != "public", parts.first != "._public",
          !isPrivatePayload(path), !isMetadata(path),
          path != "static/processed_images", !path.hasPrefix("static/processed_images/")
        else { return false }
        return included.contains(path) || sourceRoots.contains(String(parts.first ?? ""))
      })
    let evidence = try installEvidence(from: evidenceRoot, to: destination)
    // Bind both the copied inputs and path-only safety evidence to one-use consent.
    return SHA256.hash(data: Data((digest + "\0" + evidence).utf8))
      .map { String(format: "%02x", $0) }.joined()
  }

  /// Also used by the existing single-article export before it reaches the
  /// service: its physical source has no .git and must not borrow a host pointer.
  @discardableResult
  static func installEvidence(from original: URL, to source: URL, indexURL: URL? = nil) throws
    -> String
  {
    let manager = FileManager.default
    let stage = try command(["ls-files", "--stage", "-z"], at: original, indexURL: indexURL)
    let records = stage.split(separator: "\0").map(String.init)
    // Git metadata contains only tracked names/modes/object IDs, never blob bytes.
    let metadata = source.appendingPathComponent(".git", isDirectory: true)
    guard !manager.fileExists(atPath: metadata.path) else {
      throw RepositoryPublishBuildSnapshotError.unsafeInput
    }
    for path in ["objects", "refs", "info"] {
      try manager.createDirectory(
        at: metadata.appendingPathComponent(path), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    }
    try Data("ref: refs/heads/repopress-preflight\n".utf8).write(
      to: metadata.appendingPathComponent("HEAD"))
    try Data(
      "[core]\nrepositoryformatversion = 0\nbare = false\nhooksPath = /dev/null\nfsmonitor = false\nexcludesFile = /dev/null\n"
        .utf8
    )
    .write(to: metadata.appendingPathComponent("config"))
    if !records.isEmpty {
      _ = try command(["update-index", "-z", "--index-info"], at: source, input: records)
    }

    let safety = try safetyPaths(in: original)
    let candidates = Array(
      Set(safety.metadata + (safety.privatePaths.contains("private") ? ["private"] : []))
    ).sorted()
    let ignored =
      candidates.isEmpty
      ? ""
      : try command(
        ["check-ignore", "-z", "--stdin"], at: original, indexURL: indexURL, input: candidates,
        acceptNoMatch: true)
    let ignoredPaths = ignored.split(separator: "\0").map(String.init).sorted()
    let excludes = ignoredPaths.map { "/" + escapeIgnorePattern($0) }.joined(separator: "\n")
    try Data((excludes + "\n").utf8).write(to: metadata.appendingPathComponent("info/exclude"))
    for path in safety.privatePaths {
      try manager.createDirectory(
        at: source.appendingPathComponent(path), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    }
    for path in safety.metadata {
      let target = source.appendingPathComponent(path)
      try manager.createDirectory(
        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      if !manager.fileExists(atPath: target.path) { try Data().write(to: target) }
    }
    // Check-ignore's path protocol is NUL-separated; the digest preserves it.
    return stage + "\0" + ignored + "\0" + safety.privatePaths.joined(separator: "\0")
      + "\0" + safety.metadata.joined(separator: "\0")
  }

  private static func safetyPaths(in root: URL) throws -> (
    privatePaths: [String], metadata: [String]
  ) {
    var privatePaths: [String] = []
    var metadata: [String] = []
    var count = 0
    // Foundation omits AppleDouble (._*) files even when hidden files are requested.
    // Inspect names and types like the site's find command, without reading payloads.
    func inspect(_ descriptor: Int32, prefix: String) throws {
      guard descriptor >= 0 else { throw RepositoryPublishBuildSnapshotError.unsafeInput }
      guard let directory = fdopendir(descriptor) else {
        close(descriptor)
        throw RepositoryPublishBuildSnapshotError.unsafeInput
      }
      defer { closedir(directory) }
      while true {
        try Task.checkCancellation()
        errno = 0
        guard let entry = readdir(directory) else {
          guard errno == 0 else { throw RepositoryPublishBuildSnapshotError.unsafeInput }
          break
        }
        let name = withUnsafeBytes(of: &entry.pointee.d_name) {
          String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8)
        }
        guard let name, !name.contains("\n"), !name.contains("\r") else {
          throw RepositoryPublishBuildSnapshotError.unsafeInput
        }
        if name == "." || name == ".." { continue }
        count += 1
        guard count <= RepositoryPublishBuildSnapshot.maximumEntries else {
          throw RepositoryPublishBuildSnapshotError.exceedsLimits
        }
        let path = prefix + name
        if [".git", "public", "._public"].contains(path) { continue }
        if isPrivatePayload(path) {
          privatePaths.append(path)
          continue
        }
        var mode = stat()
        guard fstatat(descriptor, name, &mode, AT_SYMLINK_NOFOLLOW) == 0 else {
          throw RepositoryPublishBuildSnapshotError.unsafeInput
        }
        switch mode.st_mode & S_IFMT {
        case S_IFDIR:
          try inspect(
            openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC),
            prefix: path + "/")
        case S_IFREG where isMetadata(path):
          metadata.append(path)
        default:
          continue
        }
      }
    }
    try inspect(open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), prefix: "")
    return (privatePaths.sorted(), metadata.sorted())
  }

  private static func isMetadata(_ path: String) -> Bool {
    let name = path.split(separator: "/").last ?? ""
    return name == ".DS_Store" || name.hasPrefix("._") || name.hasPrefix(".__")
  }

  private static func escapeIgnorePattern(_ path: String) -> String {
    path.reduce(into: "") { result, character in
      if "\\*?[]!# ".contains(character) { result.append("\\") }
      result.append(character)
    }
  }

  private static func command(
    _ arguments: [String], at root: URL, indexURL: URL? = nil,
    input: [String]? = nil, acceptNoMatch: Bool = false
  ) throws -> String {
    let result = git.run(
      arguments, rootURL: root, inputLines: input, inputDelimiter: .nul,
      preserveStandardOutputWhitespace: true,
      environmentOverrides: indexURL.map { ["GIT_INDEX_FILE": $0.path] } ?? [:])
    guard !result.didTimeOut, !result.wasOutputTruncated,
      result.terminationStatus == 0 || (acceptNoMatch && result.terminationStatus == 1)
    else { throw RepositoryPublishBuildSnapshotError.unsafeInput }
    return result.standardOutput
  }
}

extension RepositoryPublishPreflightService {
  func runJinfang(
    profile: SiteProfile, authorization: RepositoryPublishBuildAuthorization?, originalRoot: String
  ) -> RepositoryPublishPreflightResult {
    let root = URL(fileURLWithPath: profile.localRepositoryRootPath, isDirectory: true)
      .standardizedFileURL.resolvingSymlinksInPath()
    guard fileExists(root.path) else {
      return .init(
        outcome: .failed(.repositoryUnavailable),
        message: CoreL10n.text("未找到本地站点仓库，无法执行发布前门禁。"))
    }
    guard JinfangSiteRepository.matches(rootURL: root),
      fileExists(root.appendingPathComponent("scripts/check.sh").path)
    else {
      return .init(
        outcome: .failed(.configurationUnavailable),
        message: CoreL10n.text("未找到 Jinfang 完整验收入口，已阻止执行。"))
    }
    guard let bash = trustedExecutable("bash"), let node = trustedExecutable("node") else {
      return .init(
        outcome: .failed(.toolUnavailable),
        message: CoreL10n.text("未找到受信任的 Bash 或 Node 工具，已阻止执行。"))
    }
    guard
      let output = temporaryOutputRoot(repositoryRoot: root, prefix: "RepoPress-Jinfang-Preflight")
    else {
      return .init(
        outcome: .failed(.temporaryOutputUnavailable),
        message: CoreL10n.text("无法创建仓库外的临时构建目录，已阻止发布。"))
    }
    defer { removeItem(output) }
    let source = output.appendingPathComponent("source", isDirectory: true)
    do {
      try createDirectory(output)
      try createDirectory(output.appendingPathComponent("home", isDirectory: true))
      let snapshotDigest = try JinfangPublishBuildSnapshot.copy(from: root, to: source)
      // Bash is fingerprinted by the common authorization builder. Bind the
      // selected Node binary too because the exact script invokes it indirectly.
      let nodeDigest = try BoundedFileReader.sha256(
        at: URL(fileURLWithPath: node).resolvingSymlinksInPath(),
        maximumByteCount: Int(RepositoryPublishBuildSnapshot.maximumFileBytes))
      let digest = snapshotDigest + nodeDigest.map { String(format: "%02x", $0) }.joined()
      let testTemporaryPath =
        output.path.hasPrefix("/private/tmp/") || output.path.hasPrefix("/private/var/")
        ? String(output.path.dropFirst(8)) : output.path
      let environment = [
        "CI": "1", "COPYFILE_DISABLE": "1", "STRICT_CHECKS": "1",
        "STRICT_EDITORIAL_AUDIT": "0", "SSG_PREVIEW_DRAFTS": "0", "INCLUDE_DRAFTS": "0",
        "SSG_OUTPUT_DIR": output.appendingPathComponent("public", isDirectory: true).path,
        "XDG_CACHE_HOME": output.appendingPathComponent("cache", isDirectory: true).path,
        "TMPDIR": testTemporaryPath,
        "HOME": output.appendingPathComponent("home", isDirectory: true).path,
        "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_SYSTEM": "/dev/null",
        "GIT_CONFIG_GLOBAL": "/dev/null",
        "PATH":
          ([URL(fileURLWithPath: node).deletingLastPathComponent().path]
          + LocalSitePreviewProcessService.trustedToolDirectories).joined(separator: ":"),
      ]
      let command = RepositoryPublishPreflightCommand(
        stage: .check, executablePath: bash, arguments: ["./scripts/check.sh"],
        workingDirectoryPath: source.path, timeout: jinfangTimeout,
        maximumOutputBytes: jinfangMaximumOutputBytes, environmentOverrides: environment)
      if let blocked = try authorize(
        profile: profile, originalRoot: originalRoot, digest: digest,
        commands: [command], source: source, output: output, authorization: authorization)
      {
        return blocked
      }
      try Task.checkCancellation()
      let response = commandRunner.run(command)
      if let failure = failure(for: response, stage: .check) {
        return result(for: failure, commandResult: response, stage: .check, engineName: "Jinfang")
      }
      let publicRoot = output.appendingPathComponent("public", isDirectory: true)
      let index = publicRoot.appendingPathComponent("index.html")
      let expectedIndex = output.resolvingSymlinksInPath()
        .appendingPathComponent("public/index.html")
      let indexValues: URLResourceValues?
      do {
        indexValues = try index.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      } catch {
        indexValues = nil
      }
      guard index.resolvingSymlinksInPath().path == expectedIndex.path,
        let values = indexValues,
        values.isRegularFile == true, (values.fileSize ?? 0) > 0
      else {
        return .init(
          outcome: .failed(.buildFailed),
          message: CoreL10n.text("验收脚本结束，但临时输出目录中缺少生成的首页。"))
      }
      return .init(
        outcome: .passed, message: CoreL10n.text("Jinfang 严格验收已通过，产物仅写入独立临时目录。"),
        diagnostics: diagnostics(for: response))
    } catch {
      return .init(
        outcome: .failed(
          (error as? RepositoryPublishBuildSnapshotError) == .unsafeInput
            ? .unsafeRepositoryLink : .buildInputsUnavailable),
        message: CoreL10n.text("无法安全冻结发布前构建输入，已阻止执行。"))
    }
  }
}
