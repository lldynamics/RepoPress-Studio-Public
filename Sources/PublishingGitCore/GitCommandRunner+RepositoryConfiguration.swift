import Foundation
import PublishingCoreSupport

extension GitCommandRunner {
  /// Git consults repository-local configuration before running commands.
  /// Supplying this highest-precedence environment config disables the
  /// fsmonitor command and hooks from an untrusted .git/config while
  private static let cachedIsolatedGitEnvironment: [String: String] = {
    var environment = sanitizedInheritedGitEnvironment(ProcessInfo.processInfo.environment)
    environment["GIT_CONFIG_COUNT"] = "6"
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
    // Review and mutation must traverse the same original objects that push
    // sends. Local replacements and legacy grafts can hide outgoing parents.
    environment["GIT_NO_REPLACE_OBJECTS"] = "1"
    environment["GIT_GRAFT_FILE"] = "/dev/null"
    environment["GIT_EDITOR"] = "/usr/bin/false"
    environment["GIT_SEQUENCE_EDITOR"] = "/usr/bin/false"
    environment["GIT_PAGER"] = "/usr/bin/cat"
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
      "GIT_DIR", "GIT_COMMON_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE",
      "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE",
      "GIT_SHALLOW_FILE", "GIT_CONFIG", "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT",
      "GIT_CONFIG_SYSTEM", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_NOSYSTEM",
      "GIT_CEILING_DIRECTORIES", "GIT_DISCOVERY_ACROSS_FILESYSTEM",
    ]
    return inherited.filter { key, _ in
      !selectors.contains(key)
        && !key.hasPrefix("GIT_CONFIG_KEY_") && !key.hasPrefix("GIT_CONFIG_VALUE_")
    }
  }

  static func isolatedGitEnvironment(rootURL: URL) -> [String: String] {
    var environment = cachedIsolatedGitEnvironment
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

    var visitedPaths = Set<String>()
    for configurationURL in configurationURLs {
      guard visitedPaths.insert(configurationURL.path).inserted else { continue }
      guard fileManager.fileExists(atPath: configurationURL.path) else { continue }
      guard !isSymbolicLink(configurationURL) else {
        return "Git 配置文件是符号链接：\(configurationURL.lastPathComponent)"
      }
      guard let configuration = boundedUTF8String(at: configurationURL) else {
        return "Git 配置文件无法安全读取或超过大小限制：\(configurationURL.lastPathComponent)"
      }
      if let reason = blockedConfigurationReason(
        in: configuration,
        fileName: configurationURL.lastPathComponent
      ) {
        return reason
      }
    }
    return nil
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

  private static func boundedUTF8String(at url: URL) -> String? {
    try? SafeFileReader.utf8String(
      at: url,
      maximumByteCount: 1_024 * 1_024
    )
  }

  private static func isSymbolicLink(_ url: URL) -> Bool {
    (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
  }

  private static func blockedConfigurationReason(
    in configuration: String,
    fileName: String
  ) -> String? {
    var section = ""
    var sectionDescriptor = ""
    let maximumLineByteCount = 16 * 1_024

    for rawLine in configuration.split(
      separator: "\n",
      omittingEmptySubsequences: false
    ) {
      let line = String(rawLine)
      guard line.utf8.count <= maximumLineByteCount else {
        return "Git 配置行超过大小限制：\(fileName)"
      }
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty,
        !trimmed.hasPrefix("#"),
        !trimmed.hasPrefix(";")
      else {
        continue
      }
      guard !trimmed.hasSuffix("\\") else {
        return "Git 配置不允许续行：\(fileName)"
      }

      if trimmed.hasPrefix("[") {
        guard trimmed.hasSuffix("]") else {
          return "Git 配置节格式无效：\(fileName)"
        }
        let body = trimmed.dropFirst().dropLast()
        guard
          let name = body.split(
            whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\"" }
          ).first,
          !name.isEmpty,
          name.utf8.count <= 256
        else {
          return "Git 配置节格式无效：\(fileName)"
        }
        sectionDescriptor = String(name).lowercased()
        section =
          sectionDescriptor.split(separator: ".", maxSplits: 1)
          .first
          .map(String.init) ?? sectionDescriptor
        if section == "include" || section.hasPrefix("includeif") {
          return "Git 配置禁止 include/includeIf：\(fileName)"
        }
        continue
      }

      let keyPart: Substring
      let value: String
      if let equalsIndex = trimmed.firstIndex(of: "=") {
        keyPart = trimmed[..<equalsIndex]
        value = String(trimmed[trimmed.index(after: equalsIndex)...])
      } else {
        keyPart = Substring(trimmed)
        value = "true"
      }
      let key = String(keyPart).trimmingCharacters(in: .whitespacesAndNewlines)
      guard !key.isEmpty,
        key.utf8.count <= 256,
        !key.contains("\0"),
        key.unicodeScalars.allSatisfy({
          CharacterSet.alphanumerics.contains($0) || $0 == "-"
        }),
        !section.isEmpty
      else {
        return "Git 配置键格式无效：\(fileName)"
      }

      let lowercaseKey = key.lowercased()
      let normalizedValue =
        value
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
      switch section {
      case "core":
        if [
          "sshcommand",
          "gitproxy",
          "askpass",
          "attributesfile",
          "alternaterefscommand",
          "createobject",
          "worktree",
        ].contains(lowercaseKey) {
          return "Git 配置包含可执行 core 选项：core.\(key)"
        }
      case "diff":
        if ["external", "textconv", "command"].contains(lowercaseKey) {
          return "Git 配置包含可执行 diff 选项：diff.\(key)"
        }
      case "filter":
        if ["clean", "smudge", "process", "command"].contains(lowercaseKey) {
          return "Git 配置包含可执行 filter 选项：filter.*.\(key)"
        }
      case "merge":
        if lowercaseKey == "driver" {
          return "Git 配置包含外部 merge 驱动：merge.*.driver"
        }
      case "credential":
        if lowercaseKey == "helper" {
          return "Git 配置包含外部 credential helper"
        }
      case "gpg":
        if lowercaseKey == "program" {
          return "Git 配置包含外部签名程序"
        }
      case "remote":
        if ["uploadpack", "receivepack", "vcs"].contains(lowercaseKey) {
          return "Git 配置包含外部 remote 命令：remote.*.\(key)"
        }
        if ["url", "pushurl"].contains(lowercaseKey),
          isExecutableRemoteURL(normalizedValue)
        {
          return "Git 配置包含可执行 remote URL"
        }
      case "url":
        return "Git 配置禁止仓库级 URL 重写：\(sectionDescriptor)"
      case "protocol":
        return "Git 配置禁止仓库级协议覆盖：\(sectionDescriptor)"
      case "difftool", "mergetool", "browser", "man":
        if lowercaseKey == "cmd" {
          return "Git 配置包含外部工具命令：\(section).*.cmd"
        }
      case "interactive":
        if lowercaseKey == "difffilter" {
          return "Git 配置包含外部 interactive diff 过滤器"
        }
      case "submodule":
        if lowercaseKey == "update",
          normalizedValue.hasPrefix("!")
        {
          return "Git 配置包含外部 submodule 更新命令"
        }
      case "gc":
        if lowercaseKey == "recentobjectshook" {
          return "Git 配置包含外部 GC hook"
        }
      case "uploadpack":
        if lowercaseKey == "packobjectshook" {
          return "Git 配置包含外部 upload-pack hook"
        }
      case "tar":
        if lowercaseKey == "command" {
          return "Git 配置包含外部归档命令"
        }
      case "sendemail":
        if ["cccmd", "tocmd", "headercmd"].contains(lowercaseKey) {
          return "Git 配置包含外部 send-email 命令"
        }
      default:
        break
      }
    }
    return nil
  }

  private static func isExecutableRemoteURL(_ value: String) -> Bool {
    let lowercaseValue = value.lowercased()
    if lowercaseValue.hasPrefix("ext::") {
      return true
    }
    guard let schemeSeparator = lowercaseValue.range(of: "://") else {
      return lowercaseValue.range(
        of: #"^[a-z][a-z0-9+.-]*::"#,
        options: .regularExpression
      ) != nil
    }
    let scheme = lowercaseValue[..<schemeSeparator.lowerBound]
    return !["file", "git", "http", "https", "ssh"].contains(String(scheme))
  }
}
