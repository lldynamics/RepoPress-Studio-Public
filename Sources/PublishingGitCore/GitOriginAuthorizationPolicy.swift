import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

public enum GitOriginAuthorizationPolicy {
  public enum ValidationError: Error, Equatable, Sendable {
    case mismatch(String)
  }

  public static func validateOrigin(
    rawOrigins: [String],
    provider: RepositoryProvider,
    repositoryBaseURL: String,
    repoOwner: String,
    repoName: String,
    root: URL
  ) throws -> String {
    let cleaned = rawOrigins.map(\.trimmedForPublishing).filter { !$0.isEmpty }
    guard cleaned.count == 1, let rawOrigin = cleaned.first else {
      throw ValidationError.mismatch(
        CoreL10n.text("origin 必须只有一个经过审阅的仓库地址。")
      )
    }
    return try validateSingleOrigin(
      rawOrigin,
      provider: provider,
      repositoryBaseURL: repositoryBaseURL,
      repoOwner: repoOwner,
      repoName: repoName,
      root: root
    )
  }

  public static func validateSingleOrigin(
    _ rawOrigin: String,
    provider: RepositoryProvider,
    repositoryBaseURL: String,
    repoOwner: String,
    repoName: String,
    root: URL
  ) throws -> String {
    let trimmed = rawOrigin.trimmedForPublishing
    let lower = trimmed.lowercased()
    if lower.hasPrefix("http://") || lower.hasPrefix("git://") {
      throw ValidationError.mismatch(GitCommandRunner.redactedDiagnosticText(trimmed))
    }

    if let remote = GitRemoteParser.parseRepositoryRemote(trimmed) {
      let authorizedBase = normalizedRepositoryBaseURL(repositoryBaseURL, provider: provider)
      let remoteBase = normalizedRepositoryBaseURL(remote.repositoryBaseURL, provider: provider)
      guard remote.provider == provider,
        !authorizedBase.isEmpty,
        remoteBase == authorizedBase,
        remote.owner.caseInsensitiveCompare(repoOwner.trimmedForPublishing) == .orderedSame,
        remote.name.caseInsensitiveCompare(repoName.trimmedForPublishing) == .orderedSame
      else {
        throw ValidationError.mismatch(remote.displayName)
      }
      return remote.remoteURL
    }

    if let matchedRemote = matchedEnterpriseRemoteURL(
      trimmed,
      provider: provider,
      repositoryBaseURL: repositoryBaseURL,
      repoOwner: repoOwner,
      repoName: repoName
    ) {
      return matchedRemote
    }

    guard let localURL = localRemoteURL(trimmed, root: root) else {
      throw ValidationError.mismatch(GitCommandRunner.redactedDiagnosticText(trimmed))
    }
    let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath().path
    let resolvedLocal = localURL.standardizedFileURL.resolvingSymlinksInPath()
    if resolvedLocal.path == resolvedRoot || resolvedLocal.path.hasPrefix(resolvedRoot + "/") {
      throw ValidationError.mismatch(localURL.path)
    }
    let trimmedBase = repositoryBaseURL.trimmedForPublishing
    if trimmedBase.lowercased().hasPrefix("file://") {
      guard let expectedBaseURL = URL(string: trimmedBase),
        expectedBaseURL.standardizedFileURL.resolvingSymlinksInPath().path == resolvedLocal.path
      else {
        throw ValidationError.mismatch(localURL.path)
      }
    }

    let repositoryName = localURL.deletingPathExtension().lastPathComponent
    let expectedName = repoName.trimmedForPublishing
    let expectedOwner =
      repoOwner.trimmedForPublishing.split(separator: "/").last.map(String.init) ?? ""
    guard !expectedName.isEmpty,
      repositoryName.caseInsensitiveCompare(expectedName) == .orderedSame,
      expectedOwner.isEmpty
        || localURL.deletingLastPathComponent().lastPathComponent
          .caseInsensitiveCompare(expectedOwner) == .orderedSame
    else {
      throw ValidationError.mismatch(localURL.path)
    }
    return localURL.path
  }

  public static func normalizedRepositoryBaseURL(
    _ value: String,
    provider: RepositoryProvider
  ) -> String {
    let raw =
      value.trimmedForPublishing
      .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let candidate = raw.isEmpty ? provider.defaultBaseURL : raw
    guard let components = URLComponents(string: candidate),
      let scheme = components.scheme?.lowercased(),
      let rawHost = components.host?.lowercased(),
      !rawHost.isEmpty
    else {
      return candidate.lowercased()
    }
    let host: String
    if provider == .github && rawHost == "github.com" {
      host = "api.github.com"
    } else {
      host = rawHost
    }
    var path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let lowerPath = path.lowercased()
    switch provider {
    case .github:
      if lowerPath == "api/v3" {
        path = ""
      } else if lowerPath.hasSuffix("/api/v3") {
        path = String(path.dropLast("/api/v3".count))
      }
    case .gitlab:
      if lowerPath == "api/v4" {
        path = ""
      } else if lowerPath.hasSuffix("/api/v4") {
        path = String(path.dropLast("/api/v4".count))
      }
    }
    let portText = components.port.map { ":\($0)" } ?? ""
    let pathText = path.isEmpty ? "" : "/\(path.lowercased())"
    return "\(scheme)://\(host)\(portText)\(pathText)"
  }

  public static func localRemoteURL(_ value: String, root: URL) -> URL? {
    if value.lowercased().hasPrefix("file://") {
      return URL(string: value)?.standardizedFileURL
    }
    guard value.hasPrefix("/") || value.hasPrefix("./") || value.hasPrefix("../") else {
      return nil
    }
    return URL(fileURLWithPath: value, relativeTo: root).standardizedFileURL
  }

  private static func matchedEnterpriseRemoteURL(
    _ rawOrigin: String,
    provider: RepositoryProvider,
    repositoryBaseURL: String,
    repoOwner: String,
    repoName: String
  ) -> String? {
    let authorizedBase = normalizedRepositoryBaseURL(repositoryBaseURL, provider: provider)
    guard !authorizedBase.isEmpty,
      authorizedBase.hasPrefix("https://") || authorizedBase.hasPrefix("http://")
    else { return nil }
    let trimmedOwner = repoOwner.trimmedForPublishing
    let trimmedName = repoName.trimmedForPublishing
    let expectedOwnerSegments = trimmedOwner.split(separator: "/").map(String.init)
    guard !expectedOwnerSegments.isEmpty, !trimmedName.isEmpty else { return nil }

    let host: String
    let pathComponents: [String]
    let basePrefixScheme = "https"
    var port: Int?
    let sanitizedURL: String
    if rawOrigin.range(of: "://", options: .caseInsensitive) != nil {
      guard let components = URLComponents(string: rawOrigin),
        let scheme = components.scheme?.lowercased(),
        scheme == "https" || scheme == "ssh",
        let rawHost = components.host?.trimmedForPublishing.lowercased(),
        !rawHost.isEmpty, !components.path.contains("?"), !components.path.contains("#"),
        !components.path.contains("//"), !components.path.hasSuffix("/")
      else { return nil }
      let parts = components.path.dropFirst()
        .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
      guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
      host = rawHost
      pathComponents = parts
      port = scheme == "ssh" ? nil : components.port
      var sanitized = components
      sanitized.user = nil
      sanitized.password = nil
      sanitized.query = nil
      sanitized.fragment = nil
      guard let text = sanitized.string?.nilIfEmpty else { return nil }
      sanitizedURL = text
    } else {
      let atIndex = rawOrigin.lastIndex(of: "@").map { rawOrigin.index(after: $0) }
      guard !rawOrigin.hasPrefix("/"), !rawOrigin.hasPrefix("./"), !rawOrigin.hasPrefix("../"),
        let searchStart = atIndex ?? (rawOrigin.startIndex as String.Index?),
        let colonIndex = rawOrigin[searchStart...].firstIndex(of: ":")
      else { return nil }
      let rawHost =
        String(rawOrigin[..<colonIndex]).components(separatedBy: "@").last?
        .trimmedForPublishing.lowercased() ?? ""
      let rawPath = String(rawOrigin[rawOrigin.index(after: colonIndex)...])
      guard !rawHost.isEmpty, !rawHost.contains("/"), !rawPath.isEmpty, !rawPath.hasPrefix("/"),
        !rawPath.hasSuffix("/"), !rawPath.contains("//")
      else { return nil }
      let parts = rawPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
      guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
      host = rawHost
      pathComponents = parts
      port = nil
      sanitizedURL = "\(rawHost):\(rawPath)"
    }

    let suffixCount = expectedOwnerSegments.count + 1
    guard pathComponents.count >= suffixCount else { return nil }
    let prefixSegments = pathComponents.dropLast(suffixCount)
    let actualOwner =
      pathComponents.dropFirst(prefixSegments.count).dropLast().joined(separator: "/")
    var actualName = pathComponents.last ?? ""
    if actualName.hasSuffix(".git") { actualName.removeLast(4) }
    guard actualOwner.caseInsensitiveCompare(trimmedOwner) == .orderedSame,
      actualName.caseInsensitiveCompare(trimmedName) == .orderedSame
    else { return nil }

    let effectivePort = (basePrefixScheme == "https" && port == 443) ? nil : port
    let portText = effectivePort.map { ":\($0)" } ?? ""
    let prefixPath =
      prefixSegments.isEmpty ? "" : "/" + prefixSegments.joined(separator: "/").lowercased()
    let remoteBase = "\(basePrefixScheme)://\(host)\(portText)\(prefixPath)"
    return remoteBase == authorizedBase ? sanitizedURL : nil
  }
}
