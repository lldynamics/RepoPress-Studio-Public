import Darwin
import Foundation
import PublishingCoreSupport

enum GitConfigurationSafetyScanner {
  private static let maximumLineByteCount = 16 * 1_024
  private static let maximumSubmoduleDirectories = 256

  static func moduleConfigurationURLs(
    under metadataDirectoryURLs: [URL],
    isSymbolicLink: (URL) -> Bool
  ) -> (urls: [URL], failureReason: String?) {
    let fileManager = FileManager.default
    var result: [URL] = []
    var visitedDirectoryCount = 0

    for metadataURL in metadataDirectoryURLs {
      let physicalRoot = metadataURL.withUnsafeFileSystemRepresentation { path -> URL? in
        guard let path, let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
      }
      let modulesURL = (physicalRoot ?? metadataURL).appendingPathComponent(
        "modules", isDirectory: true)
      guard fileManager.fileExists(atPath: modulesURL.path) || isSymbolicLink(modulesURL) else {
        continue
      }
      guard !isSymbolicLink(modulesURL) else {
        return ([], "Git 子模块元数据目录是符号链接：modules")
      }
      var pending = [modulesURL]
      while let current = pending.popLast() {
        visitedDirectoryCount += 1
        guard visitedDirectoryCount <= maximumSubmoduleDirectories else {
          return ([], "Git 子模块目录数量超过安全检查上限")
        }
        let fd = Darwin.open(current.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard fd >= 0, let stream = Darwin.fdopendir(fd) else {
          if fd >= 0 { Darwin.close(fd) }
          return ([], "无法安全读取 Git 子模块配置目录：\(current.lastPathComponent)")
        }
        defer { Darwin.closedir(stream) }
        while true {
          errno = 0
          guard let entry = Darwin.readdir(stream) else {
            if errno != 0 { return ([], "无法安全读取 Git 子模块配置目录") }
            break
          }
          let name = withUnsafeBytes(of: entry.pointee.d_name) {
            String(bytes: $0.prefix(Int(entry.pointee.d_namlen)), encoding: .utf8)
          }
          guard let name, !name.isEmpty else { return ([], "Git 子模块文件名无效") }
          if name == "." || name == ".." { continue }
          var info = stat()
          guard Darwin.fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            return ([], "无法安全读取 Git 子模块配置目录：\(name)")
          }
          switch info.st_mode & S_IFMT {
          case S_IFLNK: return ([], "Git 子模块配置是符号链接：\(name)")
          case S_IFDIR:
            guard pending.count + visitedDirectoryCount < maximumSubmoduleDirectories else {
              return ([], "Git 子模块目录数量超过安全检查上限")
            }
            pending.append(current.appendingPathComponent(name, isDirectory: true))
          default:
            if name == "config" || name == "config.worktree" {
              guard info.st_mode & S_IFMT == S_IFREG else { return ([], "Git 子模块配置无效") }
              result.append(current.appendingPathComponent(name))
            }
          }
        }
      }
    }
    return (result, nil)
  }

  static func blockedConfigurationReason(
    in configuration: String,
    fileName: String,
    validateModuleWorktree: ((String) -> Bool)? = nil
  ) -> String? {
    guard !configuration.utf8.contains(0) else {
      return "Git 配置包含非法 NUL 字节：\(fileName)"
    }
    var section = ""
    var sectionDescriptor = ""
    var isPlainCoreSection = false
    var foundModuleWorktree = false

    for rawLine in configuration.split(
      separator: "\n",
      omittingEmptySubsequences: false
    ) {
      let line = String(rawLine)
      guard line.utf8.count <= maximumLineByteCount else {
        return "Git 配置行超过大小限制：\(fileName)"
      }
      guard let stripped = stripUnquotedCommentAndCheckContinuation(line, fileName: fileName) else {
        return "Git 配置语法无效或包含不支持的续行/未闭合引号：\(fileName)"
      }
      let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else {
        continue
      }

      if trimmed.hasPrefix("[") {
        guard let parsed = parseSectionHeader(trimmed) else {
          return "Git 配置节格式无效：\(fileName)"
        }
        sectionDescriptor = parsed.descriptor
        section = parsed.section
        isPlainCoreSection = trimmed.lowercased() == "[core]"
        if section == "include" || section.hasPrefix("includeif") {
          return "Git 配置禁止 include/includeIf：\(fileName)"
        }
        continue
      }

      guard let (key, unquotedValue) = parseKeyAndValue(trimmed) else {
        return "Git 配置键格式无效：\(fileName)"
      }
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
      if isPlainCoreSection, lowercaseKey == "worktree", !foundModuleWorktree,
        validateModuleWorktree?(unquotedValue) == true
      {
        foundModuleWorktree = true
        continue
      }
      let normalizedValue = unquotedValue.trimmingCharacters(in: .whitespacesAndNewlines)
      if let reason = blockedSettingReason(
        section: section,
        sectionDescriptor: sectionDescriptor,
        key: key,
        lowercaseKey: lowercaseKey,
        normalizedValue: normalizedValue
      ) {
        return reason
      }
    }
    return nil
  }

  private static func stripUnquotedCommentAndCheckContinuation(
    _ line: String,
    fileName _: String
  ) -> String? {
    var result = ""
    var inQuotes = false
    var escaped = false
    let scalars = Array(line.unicodeScalars)
    var index = 0
    while index < scalars.count {
      let scalar = scalars[index]
      if scalar == "\r", index == scalars.count - 1 {
        index += 1
        continue
      }
      if escaped {
        result.unicodeScalars.append(scalar)
        escaped = false
        index += 1
        continue
      }
      if inQuotes {
        if scalar == "\\" {
          result.unicodeScalars.append(scalar)
          escaped = true
        } else if scalar == "\"" {
          result.unicodeScalars.append(scalar)
          inQuotes = false
        } else {
          result.unicodeScalars.append(scalar)
        }
        index += 1
        continue
      }
      if scalar == "#" || scalar == ";" {
        break
      }
      if scalar == "\"" {
        inQuotes = true
      } else if scalar == "\\" {
        // Trailing backslash outside quotes in gitconfig is a line continuation.
        let rest = scalars[(index + 1)...].drop(while: { $0 == "\r" })
        if rest.isEmpty {
          return nil
        }
        escaped = true
      }
      result.unicodeScalars.append(scalar)
      index += 1
    }
    guard !inQuotes, !escaped else { return nil }
    return result
  }

  private static func parseSectionHeader(_ trimmed: String) -> (
    descriptor: String, section: String
  )? {
    guard trimmed.hasPrefix("[") else { return nil }
    let scalars = Array(trimmed.unicodeScalars)
    var inQuotes = false
    var escaped = false
    var closingIndex: Int?
    for index in 1..<scalars.count {
      let scalar = scalars[index]
      if escaped {
        escaped = false
        continue
      }
      if inQuotes {
        if scalar == "\\" {
          escaped = true
        } else if scalar == "\"" {
          inQuotes = false
        }
        continue
      }
      if scalar == "\"" {
        inQuotes = true
      } else if scalar == "]" {
        closingIndex = index
        break
      }
    }
    guard let closingIndex, !inQuotes, !escaped else { return nil }
    // Anything remaining after `]` (comments were already stripped) means an
    // inline `key = value` or malformed trailing syntax on the header line.
    let trailing = scalars[(closingIndex + 1)...]
    guard trailing.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) else {
      return nil
    }
    let body = String(String.UnicodeScalarView(scalars[1..<closingIndex]))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !body.isEmpty else { return nil }

    var sectionPart = ""
    for scalar in body.unicodeScalars {
      if scalar == " " || scalar == "\t" || scalar == "\"" {
        break
      }
      sectionPart.unicodeScalars.append(scalar)
    }
    guard !sectionPart.isEmpty,
      sectionPart.utf8.count <= 256,
      sectionPart.unicodeScalars.allSatisfy({
        CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "."
      })
    else {
      return nil
    }
    let descriptor = sectionPart.lowercased()
    let section =
      descriptor.split(separator: ".", maxSplits: 1).first.map(String.init) ?? descriptor
    return (descriptor, section)
  }

  private static func parseKeyAndValue(_ trimmed: String) -> (key: String, value: String)? {
    let keyPart: String
    let rawValue: String
    if let equalsIndex = trimmed.firstIndex(of: "=") {
      keyPart = String(trimmed[..<equalsIndex])
      rawValue = String(trimmed[trimmed.index(after: equalsIndex)...])
    } else {
      keyPart = trimmed
      rawValue = "true"
    }
    let key = keyPart.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let unquotedValue = unquoteGitConfigValue(rawValue) else {
      return nil
    }
    return (key, unquotedValue)
  }

  private static func unquoteGitConfigValue(_ rawValue: String) -> String? {
    let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    var output = ""
    var inQuotes = false
    var escaped = false
    for scalar in trimmed.unicodeScalars {
      if escaped {
        switch scalar {
        case "\\": output.append("\\")
        case "\"": output.append("\"")
        case "n": output.append("\n")
        case "t": output.append("\t")
        case "b": output.append("\u{08}")
        default: return nil
        }
        escaped = false
        continue
      }
      if inQuotes {
        if scalar == "\\" {
          escaped = true
        } else if scalar == "\"" {
          inQuotes = false
        } else {
          output.unicodeScalars.append(scalar)
        }
        continue
      }
      if scalar == "\"" {
        inQuotes = true
      } else if scalar == "\\" {
        escaped = true
      } else {
        output.unicodeScalars.append(scalar)
      }
    }
    guard !inQuotes, !escaped else { return nil }
    return output
  }

  private static func blockedSettingReason(
    section: String,
    sectionDescriptor: String,
    key: String,
    lowercaseKey: String,
    normalizedValue: String
  ) -> String? {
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
      if lowercaseKey == "submodule", normalizedValue.lowercased() == "diff" {
        return "Git 配置包含子模块差异递归：diff.submodule"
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
      if ["program", "defaultkeycommand"].contains(lowercaseKey) {
        return "Git 配置包含外部签名程序"
      }
    case "remote":
      if ["uploadpack", "receivepack", "vcs", "proxy", "promisor"].contains(lowercaseKey) {
        return "Git 配置包含外部或受限 remote 选项：remote.*.\(key)"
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
    case "http", "https":
      return "Git 配置禁止仓库级 HTTP 传输覆盖：\(sectionDescriptor)"
    case "trailer":
      return "Git 配置禁止仓库级 trailer 配置：\(sectionDescriptor)"
    case "lfs":
      return "Git 配置禁止仓库级 LFS 配置：\(sectionDescriptor)"
    case "extensions":
      if lowercaseKey == "partialclone" {
        return "Git 配置禁止仓库级 partial clone 扩展：extensions.\(key)"
      }
    case "difftool", "mergetool", "browser", "man":
      if lowercaseKey == "cmd" {
        return "Git 配置包含外部工具命令：\(section).*.cmd"
      }
    case "interactive":
      if lowercaseKey == "difffilter" {
        return "Git 配置包含外部 interactive diff 过滤器"
      }
    case "submodule":
      if lowercaseKey == "update", normalizedValue.hasPrefix("!") {
        return "Git 配置包含外部 submodule 更新命令"
      }
      if lowercaseKey == "recurse",
        !["false", "0", "no", "off", ""].contains(normalizedValue.lowercased())
      {
        return "Git 配置禁止仓库级 submodule.recurse"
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
