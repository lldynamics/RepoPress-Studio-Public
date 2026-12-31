import Foundation
import PublishingCoreSupport

#if canImport(Darwin)
  import Darwin
#endif

extension GitCommandRunner {
  /// Git consults repository-local configuration before running commands.
  /// Supplying this highest-precedence environment config disables the
  /// fsmonitor command and hooks from an untrusted .git/config while
  private static let cachedIsolatedGitEnvironment: [String: String] = {
    var environment = sanitizedInheritedGitEnvironment(ProcessInfo.processInfo.environment)
    environment["GIT_CONFIG_COUNT"] = "12"
    environment["GIT_CONFIG_KEY_0"] = "core.fsmonitor"
    environment["GIT_CONFIG_VALUE_0"] = "false"
    environment["GIT_CONFIG_KEY_1"] = "core.hooksPath"
    environment["GIT_CONFIG_VALUE_1"] = "/dev/null"
    environment["GIT_CONFIG_KEY_2"] = "commit.gpgSign"
    environment["GIT_CONFIG_VALUE_2"] = "false"
    environment["GIT_CONFIG_KEY_3"] = "tag.gpgSign"
    environment["GIT_CONFIG_VALUE_3"] = "false"
    environment["GIT_CONFIG_KEY_4"] = "log.showSignature"
    environment["GIT_CONFIG_VALUE_4"] = "false"
    environment["GIT_CONFIG_KEY_5"] = "advice.graftFileDeprecated"
    environment["GIT_CONFIG_VALUE_5"] = "false"
    environment["GIT_CONFIG_KEY_6"] = "core.sshCommand"
    environment["GIT_CONFIG_VALUE_6"] = ""
    environment["GIT_CONFIG_KEY_7"] = "diff.external"
    environment["GIT_CONFIG_VALUE_7"] = ""
    environment["GIT_CONFIG_KEY_8"] = "submodule.recurse"
    environment["GIT_CONFIG_VALUE_8"] = "false"
    environment["GIT_CONFIG_KEY_9"] = "http.proxy"
    environment["GIT_CONFIG_VALUE_9"] = ""
    environment["GIT_CONFIG_KEY_10"] = "https.proxy"
    environment["GIT_CONFIG_VALUE_10"] = ""
    environment["GIT_CONFIG_KEY_11"] = "http.sslVerify"
    environment["GIT_CONFIG_VALUE_11"] = "true"
    // Review and mutation must traverse the same original objects that push
    // sends. Local replacements and legacy grafts can hide outgoing parents.
    environment["GIT_ALLOW_PROTOCOL"] = "https:ssh:file"
    environment["GIT_NO_REPLACE_OBJECTS"] = "1"
    environment["GIT_GRAFT_FILE"] = "/dev/null"
    environment["GIT_EDITOR"] = "/usr/bin/false"
    environment["GIT_SEQUENCE_EDITOR"] = "/usr/bin/false"
    environment["GIT_PAGER"] = "/usr/bin/cat"
    environment["LC_ALL"] = "C"
    return environment
  }()

  /// Returns environment variables configured to run Git without invoking
  /// arbitrary repository hook scripts or interactive prompts, while
  /// preserving benign repository metadata such as branch and remote
  /// configuration. `/dev/null` is intentionally used as a non-directory
  /// hooks root so post-commit hooks are skipped as well as pre-commit hooks.
  static func sanitizedInheritedGitEnvironment(_ inherited: [String: String]) -> [String: String] {
    // Keep normal user authentication (SSH agent, credential manager and HOME),
    // but never let inherited selectors redirect the repository/config we inspect.
    let selectors: Set<String> = [
      "GIT_EXTERNAL_DIFF", "GIT_EXEC_PATH", "GIT_TEMPLATE_DIR", "GIT_ATTR_SOURCE",
      "GIT_PROXY_COMMAND", "GIT_ASKPASS", "SSH_ASKPASS",
      "GIT_DIR", "GIT_COMMON_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE",
      "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE",
      "GIT_SHALLOW_FILE", "GIT_CONFIG", "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT",
      "GIT_CONFIG_SYSTEM", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_NOSYSTEM",
      "GIT_CEILING_DIRECTORIES", "GIT_DISCOVERY_ACROSS_FILESYSTEM",
    ]
    return inherited.filter { key, _ in
      !selectors.contains(key) && !key.hasPrefix("LD_") && !key.hasPrefix("DYLD_")
        && !key.hasPrefix("GIT_CONFIG_KEY_") && !key.hasPrefix("GIT_CONFIG_VALUE_")
    }
  }

  static func isolatedGitEnvironment(rootURL: URL, disposableRepository: Bool = false) -> [String:
    String]
  {
    var environment = cachedIsolatedGitEnvironment
    if disposableRepository {
      environment = environment.filter {
        $0.key.hasPrefix("GIT_CONFIG_KEY_") || $0.key.hasPrefix("GIT_CONFIG_VALUE_")
          || $0.key == "GIT_CONFIG_COUNT" || $0.key == "GIT_NO_REPLACE_OBJECTS"
          || $0.key == "GIT_GRAFT_FILE" || $0.key == "GIT_EDITOR"
          || $0.key == "GIT_SEQUENCE_EDITOR" || $0.key == "GIT_PAGER" || $0.key == "LC_ALL"
      }
      let nextIndex = Int(environment["GIT_CONFIG_COUNT"] ?? "0") ?? 0
      for (offset, setting) in [
        ("core.attributesFile", "/dev/null"),
        ("user.name", "RepoPress Studio"),
        ("user.email", "rehearsal@localhost"),
      ].enumerated() {
        environment["GIT_CONFIG_KEY_\(nextIndex + offset)"] = setting.0
        environment["GIT_CONFIG_VALUE_\(nextIndex + offset)"] = setting.1
      }
      environment["GIT_CONFIG_COUNT"] = String(nextIndex + 3)
      environment["GIT_CONFIG_NOSYSTEM"] = "1"
      environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
      environment["GIT_ATTR_NOSYSTEM"] = "1"
      environment["GIT_ALLOW_PROTOCOL"] = ""
      environment["PATH"] = "/usr/bin:/bin"
    }
    // Git ignores a ceiling equal to its current directory. Stop before its
    // canonical parent so invalid or newly created metadata cannot make Git
    // discover a repository above the selected root after our preflight.
    environment["GIT_CEILING_DIRECTORIES"] =
      rootURL.standardizedFileURL
      .resolvingSymlinksInPath().deletingLastPathComponent().path
    environment["GIT_DISCOVERY_ACROSS_FILESYSTEM"] = "0"
    return environment
  }

  static func blockedConfigurationResult(_ reason: String) -> GitCommandResult {
    GitCommandResult(
      terminationStatus: 126,
      standardOutput: "",
      standardError: "Git command blocked: \(reason)"
    )
  }

  /// Returns a reason to fail closed when repository-local configuration can
  /// turn an otherwise read/write Git operation into an external command.
  /// This intentionally parses the files directly: invoking `git config` to
  /// inspect them would first honor the same include and executable settings
  /// that this gate is meant to protect.
  static func repositoryConfigurationBlockReason(
    rootURL: URL, arguments: [String] = [], checkGrafts: Bool = true
  ) -> String? {
    let fileManager = FileManager.default
    let root = rootURL.standardizedFileURL
    // Git interprets discovery ceilings as a colon-delimited list with no
    // escaping. Such canonical paths cannot receive the isolation guarantee.
    guard !root.resolvingSymlinksInPath().path.contains(":") else {
      return CoreL10n.text("Git 无法安全隔离包含冒号的仓库路径，请使用不含冒号的路径。")
    }
    let gitEntryURL = root.appendingPathComponent(".git")
    var isDirectory: ObjCBool = false
    let hasGitEntry = fileManager.fileExists(atPath: gitEntryURL.path, isDirectory: &isDirectory)
    let gitDirectoryURL: URL
    if !hasGitEntry && hasRepositoryMetadata(at: root) {
      // Git also recognizes a selected bare/metadata directory directly. It
      // reads root/config even though there is no root/.git entry to inspect.
      gitDirectoryURL = root
    } else if !hasGitEntry {
      // Initializing/cloning a separate repository inside a directory is explicit.
      // Other operations cannot silently adopt an uninspected ancestor repository.
      if arguments.first != "init" && arguments.first != "clone" {
        var ancestor = root.resolvingSymlinksInPath().deletingLastPathComponent()
        while ancestor.path != "/" {
          let entry = ancestor.appendingPathComponent(".git")
          if fileManager.fileExists(atPath: entry.path) || isSymbolicLink(entry)
            || hasRepositoryMetadata(at: ancestor)
          {
            return CoreL10n.text("所选目录不是 Git 工作树根目录，请选择仓库根目录")
          }
          ancestor.deleteLastPathComponent()
        }
        if fileManager.fileExists(atPath: ancestor.appendingPathComponent(".git").path)
          || hasRepositoryMetadata(at: ancestor)
        {
          return CoreL10n.text("所选目录不是 Git 工作树根目录，请选择仓库根目录")
        }
      }
      return nil
    } else {
      guard !isSymbolicLink(gitEntryURL) else {
        return "Git 元数据入口是符号链接"
      }
      if isDirectory.boolValue {
        gitDirectoryURL = gitEntryURL
      } else {
        guard let pointer = boundedUTF8String(at: gitEntryURL),
          let path = metadataPointerPath(pointer, isGitFile: true)
        else {
          return "Git 工作树元数据指针无效或超过大小限制"
        }
        gitDirectoryURL = URL(fileURLWithPath: path, relativeTo: root).standardizedFileURL
      }
    }

    if let reason = metadataDirectorySymlinkReason(
      gitDirectoryURL,
      anchors: [root, root.resolvingSymlinksInPath()],
      label: ".git"
    ) {
      return reason
    }

    var metadataDirectoryURLs = [gitDirectoryURL]
    var configurationURLs = [
      gitDirectoryURL.appendingPathComponent("config"),
      gitDirectoryURL.appendingPathComponent("config.worktree"),
    ]

    let commondirURL = gitDirectoryURL.appendingPathComponent("commondir")
    if fileManager.fileExists(atPath: commondirURL.path) {
      guard !isSymbolicLink(commondirURL),
        let pointer = boundedUTF8String(at: commondirURL),
        let commonPath = metadataPointerPath(pointer, isGitFile: false)
      else {
        return "Git commondir 指针无效或超过大小限制"
      }
      let commonDirectoryURL = URL(
        fileURLWithPath: commonPath,
        relativeTo: gitDirectoryURL
      ).standardizedFileURL
      if let reason = metadataDirectorySymlinkReason(
        commonDirectoryURL,
        anchors: [
          root,
          root.resolvingSymlinksInPath(),
          gitDirectoryURL,
          gitDirectoryURL.resolvingSymlinksInPath(),
        ],
        label: "commondir"
      ) {
        return reason
      }
      metadataDirectoryURLs.append(commonDirectoryURL)
      configurationURLs.append(commonDirectoryURL.appendingPathComponent("config"))
      configurationURLs.append(commonDirectoryURL.appendingPathComponent("config.worktree"))
    }

    // Fail closed instead of silently changing a grafted repository's visible
    // history. GIT_GRAFT_FILE also neutralizes grafts created after this check.
    if checkGrafts {
      for directoryURL in metadataDirectoryURLs {
        let graftsURL = directoryURL.appendingPathComponent("info/grafts")
        if fileManager.fileExists(atPath: graftsURL.path) || isSymbolicLink(graftsURL) {
          return "Git info/grafts 改写了可见历史，请先在外部 Git 工具中审阅并移除此配置"
        }
      }
    }

    let moduleConfigs = GitConfigurationSafetyScanner.moduleConfigurationURLs(
      under: metadataDirectoryURLs,
      isSymbolicLink: isSymbolicLink
    )
    if let moduleFailure = moduleConfigs.failureReason {
      return moduleFailure
    }
    let configurations =
      configurationURLs.map { ($0, false) }
      + moduleConfigs.urls.map { ($0, true) }

    var visitedPaths = Set<String>()
    for (configurationURL, isModuleConfiguration) in configurations {
      guard visitedPaths.insert(configurationURL.path).inserted else { continue }
      guard fileManager.fileExists(atPath: configurationURL.path) else { continue }
      guard !isSymbolicLink(configurationURL) else {
        return "Git 配置文件是符号链接：\(configurationURL.lastPathComponent)"
      }
      guard let configuration = boundedUTF8String(at: configurationURL) else {
        return "Git 配置文件无法安全读取或超过大小限制：\(configurationURL.lastPathComponent)"
      }
      if let reason = GitConfigurationSafetyScanner.blockedConfigurationReason(
        in: configuration,
        fileName: configurationURL.lastPathComponent,
        validateModuleWorktree: { path in
          isModuleConfiguration
            && configurationURL.lastPathComponent == "config"
            && isReciprocalModuleWorktree(
              path, configurationURL: configurationURL, rootURL: root)
        }
      ) {
        return reason
      }
    }
    return nil
  }

  private static func isReciprocalModuleWorktree(
    _ path: String, configurationURL: URL, rootURL: URL
  ) -> Bool {
    let root = rootURL.resolvingSymlinksInPath()
    let moduleDirectory = configurationURL.deletingLastPathComponent().resolvingSymlinksInPath()
    let worktree = URL(fileURLWithPath: path, relativeTo: moduleDirectory).standardizedFileURL
    // Git writes both paths when it initializes a submodule. Confirm the
    // working directory stays inside this checkout and points back to the
    // exact metadata directory already covered by the configuration scan.
    let commonDirectoryPointer = moduleDirectory.appendingPathComponent("commondir")
    guard worktree.path.utf8.starts(with: (root.path + "/").utf8),
      matchesGitRelativePath(path, from: moduleDirectory, to: worktree),
      metadataDirectorySymlinkReason(worktree, anchors: [root], label: "submodule") == nil,
      !FileManager.default.fileExists(atPath: commonDirectoryPointer.path),
      !isSymbolicLink(commonDirectoryPointer),
      hasRepositoryMetadata(at: moduleDirectory),
      let gitFile = boundedUTF8String(at: worktree.appendingPathComponent(".git")),
      let gitDirectoryPath = metadataPointerPath(gitFile, isGitFile: true)
    else { return false }
    return matchesGitRelativePath(gitDirectoryPath, from: worktree, to: moduleDirectory)
  }

  private static func matchesGitRelativePath(
    _ path: String, from base: URL, to target: URL
  ) -> Bool {
    let baseComponents = base.pathComponents
    let targetComponents = target.pathComponents
    let commonCount = zip(baseComponents, targetComponents).prefix {
      $0.0.utf8.elementsEqual($0.1.utf8)
    }.count
    let parents = Array(repeating: "..", count: baseComponents.count - commonCount)
    let relativePath = (parents + targetComponents.dropFirst(commonCount)).joined(separator: "/")
    return path.utf8.elementsEqual(relativePath.utf8)
  }

  private static func hasRepositoryMetadata(at directory: URL) -> Bool {
    let fileManager = FileManager.default
    let head = directory.appendingPathComponent("HEAD")
    guard fileManager.fileExists(atPath: head.path) || isSymbolicLink(head) else { return false }
    var objectsIsDirectory: ObjCBool = false
    let hasObjects =
      fileManager.fileExists(
        atPath: directory.appendingPathComponent("objects").path, isDirectory: &objectsIsDirectory)
      && objectsIsDirectory.boolValue
    let common = directory.appendingPathComponent("commondir")
    return hasObjects || fileManager.fileExists(atPath: common.path) || isSymbolicLink(common)
  }

  private static func metadataPointerPath(_ pointer: String, isGitFile: Bool) -> String? {
    var bytes = Array(pointer.utf8)
    guard !bytes.contains(0) else { return nil }
    // Match Git's pointer grammar: only trailing CR/LF is stripped. Spaces
    // and tabs in the path select different directories and remain meaningful.
    while let last = bytes.last, last == 0x0A || last == 0x0D { bytes.removeLast() }
    if isGitFile {
      let prefix = Array("gitdir: ".utf8)
      guard bytes.starts(with: prefix) else { return nil }
      bytes.removeFirst(prefix.count)
    }
    guard !bytes.isEmpty, !bytes.contains(0x0A), !bytes.contains(0x0D) else { return nil }
    return String(decoding: bytes, as: UTF8.self)
  }

  private static func metadataDirectorySymlinkReason(
    _ directoryURL: URL,
    anchors: [URL],
    label: String
  ) -> String? {
    let standardized = directoryURL.standardizedFileURL
    if isSymbolicLink(standardized) {
      return "Git 元数据目录是符号链接：\(label)"
    }
    for componentURL in interiorPathURLs(for: standardized, anchors: anchors) {
      if isSymbolicLink(componentURL) {
        return "Git 元数据路径包含符号链接：\(componentURL.lastPathComponent)"
      }
    }
    #if canImport(Darwin)
      var metadata = stat()
      if standardized.path.withCString({ Darwin.lstat($0, &metadata) }) == 0 {
        let fd = standardized.path.withCString {
          Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else {
          return "Git 元数据目录无法安全打开：\(label)"
        }
        Darwin.close(fd)
      }
    #endif
    return nil
  }

  private static func interiorPathURLs(for target: URL, anchors: [URL]) -> [URL] {
    let targetComponents = target.standardizedFileURL.pathComponents
    var bestPrefixCount = 0
    for anchor in anchors {
      let standardizedAnchor = anchor.standardizedFileURL
      let anchorComponents = standardizedAnchor.pathComponents
      let minimumAnchorCount = max(
        2,
        standardizedAnchor.deletingLastPathComponent().pathComponents.count
      )
      let limit = min(targetComponents.count, anchorComponents.count)
      var commonCount = 0
      while commonCount < limit && targetComponents[commonCount] == anchorComponents[commonCount] {
        commonCount += 1
      }
      if commonCount >= minimumAnchorCount && commonCount > bestPrefixCount {
        bestPrefixCount = commonCount
      }
    }
    guard bestPrefixCount > 0, bestPrefixCount < targetComponents.count else {
      return []
    }
    var current = URL(fileURLWithPath: "/", isDirectory: true)
    for component in targetComponents[1..<bestPrefixCount] {
      current.appendPathComponent(component, isDirectory: true)
    }
    var urls: [URL] = []
    for component in targetComponents[bestPrefixCount...] {
      current.appendPathComponent(component, isDirectory: true)
      urls.append(current)
    }
    return urls
  }

  private static func boundedUTF8String(at url: URL) -> String? {
    do {
      return try SafeFileReader.utf8String(
        at: url,
        maximumByteCount: 1_024 * 1_024,
        rejectHardlinks: true
      )
    } catch {
      return nil
    }
  }

  private static func isSymbolicLink(_ url: URL) -> Bool {
    do {
      if try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
        return true
      }
    } catch {
      // Fall through to lstat check for dangling or inaccessible paths.
    }
    #if canImport(Darwin)
      var metadata = stat()
      if url.path.withCString({ Darwin.lstat($0, &metadata) }) == 0 {
        return (metadata.st_mode & S_IFMT) == S_IFLNK
      }
    #endif
    return false
  }
}
