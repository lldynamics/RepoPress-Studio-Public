import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

#if canImport(Darwin)
  import Darwin
#endif

public enum LocalSitePreviewDiagnosticSeverity: String, Codable, Hashable, Sendable {
  case info
  case warning
  case error

  public var isBlocking: Bool { self == .error }
}

public enum LocalSitePreviewDependencyStatus: String, Codable, Hashable, Sendable {
  case available
  case warning
  case missing
  case invalid

  public var isBlocking: Bool {
    self == .missing || self == .invalid
  }
}

public struct LocalSitePreviewDependencyDiagnostic: Codable, Hashable, Identifiable, Sendable {
  public let id: String
  public let name: String
  public let requirement: String
  public let status: LocalSitePreviewDependencyStatus
  public let resolvedPath: String?
  public let detail: String
  public let suggestedAction: String?

  public init(
    id: String,
    name: String,
    requirement: String,
    status: LocalSitePreviewDependencyStatus,
    resolvedPath: String? = nil,
    detail: String,
    suggestedAction: String? = nil
  ) {
    self.id = id
    self.name = name
    self.requirement = requirement
    self.status = status
    self.resolvedPath = resolvedPath
    self.detail = detail
    self.suggestedAction = suggestedAction
  }
}

public struct LocalSitePreviewIssue: Codable, Hashable, Identifiable, Sendable {
  public let id: String
  public let title: String
  public let message: String
  public let severity: LocalSitePreviewDiagnosticSeverity

  public init(
    id: String,
    title: String,
    message: String,
    severity: LocalSitePreviewDiagnosticSeverity
  ) {
    self.id = id
    self.title = title
    self.message = message
    self.severity = severity
  }
}

public struct LocalSitePreviewDiagnostics: Codable, Hashable, Sendable {
  public let siteKind: SiteKind
  public let detectedSiteKind: SiteKind?
  public let rootPath: String
  public let packageManager: String?
  public let scriptName: String?
  public let dependencies: [LocalSitePreviewDependencyDiagnostic]
  public let issues: [LocalSitePreviewIssue]
  public let isReadyToStart: Bool

  public init(
    siteKind: SiteKind,
    rootPath: String,
    detectedSiteKind: SiteKind? = nil,
    packageManager: String? = nil,
    scriptName: String? = nil,
    dependencies: [LocalSitePreviewDependencyDiagnostic] = [],
    issues: [LocalSitePreviewIssue] = [],
    isReadyToStart: Bool? = nil
  ) {
    self.siteKind = siteKind
    self.detectedSiteKind = detectedSiteKind
    self.rootPath = rootPath
    self.packageManager = packageManager
    self.scriptName = scriptName
    self.dependencies = dependencies
    self.issues = issues
    self.isReadyToStart =
      isReadyToStart ?? !dependencies.contains(where: { $0.status.isBlocking })
      && !issues.contains(where: { $0.severity.isBlocking })
  }

  public var blockingMessages: [String] {
    dependencies.filter { $0.status.isBlocking }.map(\.detail)
      + issues.filter { $0.severity.isBlocking }.map(\.message)
  }

  public var statusTitle: String {
    statusTitle(locale: .autoupdatingCurrent)
  }

  public func statusTitle(locale: Locale) -> String {
    if isReadyToStart {
      return issues.contains(where: { $0.severity == .warning })
        || dependencies.contains(where: { $0.status == .warning })
        ? CoreL10n.text("可以启动（有提示）", locale: locale)
        : CoreL10n.text("依赖检查通过", locale: locale)
    }
    return CoreL10n.text("需要处理启动问题", locale: locale)
  }
}

public struct LocalSitePreviewPortAllocation: Hashable, Sendable {
  public let port: Int
  public let usesDynamicPort: Bool

  public init(port: Int, usesDynamicPort: Bool) {
    self.port = port
    self.usesDynamicPort = usesDynamicPort
  }
}

public struct LocalSitePreviewExecutionIdentity: Codable, Hashable, Sendable {
  public let profileID: UUID
  public let canonicalRootPath: String
  public let siteKind: SiteKind
  public let executablePath: String
  public let resolvedExecutablePath: String
  public let arguments: [String]
  public let command: String
  public let manifestRelativePaths: [String]
  public let manifestDigest: String
  public let fingerprint: String

  public init(
    profileID: UUID,
    canonicalRootPath: String,
    siteKind: SiteKind,
    executablePath: String,
    resolvedExecutablePath: String,
    arguments: [String],
    command: String,
    manifestRelativePaths: [String],
    manifestDigest: String,
    fingerprint: String
  ) {
    self.profileID = profileID
    self.canonicalRootPath = canonicalRootPath
    self.siteKind = siteKind
    self.executablePath = executablePath
    self.resolvedExecutablePath = resolvedExecutablePath
    self.arguments = arguments
    self.command = command
    self.manifestRelativePaths = manifestRelativePaths
    self.manifestDigest = manifestDigest
    self.fingerprint = fingerprint
  }
}

public struct LocalSitePreviewAuthorizationRequest: Hashable, Identifiable, Sendable {
  public var id: String { fingerprint }

  public let profileID: UUID
  public let fingerprint: String
  public let repositoryPath: String
  public let command: String
  public let siteKind: SiteKind

  public init(
    profileID: UUID,
    fingerprint: String,
    repositoryPath: String,
    command: String,
    siteKind: SiteKind
  ) {
    self.profileID = profileID
    self.fingerprint = fingerprint
    self.repositoryPath = repositoryPath
    self.command = command
    self.siteKind = siteKind
  }
}

public enum LocalSitePreviewStartDisposition: Hashable, Sendable {
  case started
  case needsConfirmation(LocalSitePreviewAuthorizationRequest)
  case failed(String)
}

/// One bounded readiness policy shared by the browser hand-off and the
/// background loopback probe. Quartz first copies a repository and then builds
/// it, so its page may legitimately appear later than an ordinary dev server.
public enum LocalSitePreviewStartupBudget {
  public static let normalMaximumReadinessAttempts = 12
  public static let normalBackgroundReachabilityAttempts = 5
  public static let quartzCopyTimeoutSeconds = 120
  public static let quartzBuildTimeoutSeconds = 120
  public static let quartzStartupGraceSeconds = 5

  public static func maximumReadinessAttempts(for siteKind: SiteKind) -> Int {
    if siteKind == .jinfang { return 120 + normalMaximumReadinessAttempts }
    guard siteKind == .quartz else { return normalMaximumReadinessAttempts }
    // Initial retry delays are shorter than one second. Leave enough attempts
    // for the wall-clock deadline, rather than ending during startup grace.
    return quartzCopyTimeoutSeconds + quartzBuildTimeoutSeconds + quartzStartupGraceSeconds
      + normalMaximumReadinessAttempts
  }

  public static func maximumReadinessWait(for siteKind: SiteKind) -> Duration {
    if siteKind == .jinfang { return .seconds(120) }
    guard siteKind == .quartz else { return .seconds(normalMaximumReadinessAttempts) }
    return .seconds(
      quartzCopyTimeoutSeconds + quartzBuildTimeoutSeconds + quartzStartupGraceSeconds
    )
  }
}

public struct LocalSitePreviewPortAllocator: Sendable {
  private let isPortAvailableHandler: @Sendable (Int) -> Bool
  private let dynamicPortHandler: @Sendable () -> Int?

  public init() {
    self.init(
      isPortAvailable: { port in Self.isPortAvailable(port) },
      dynamicPort: { Self.allocateDynamicPort() }
    )
  }

  init(
    isPortAvailable: @escaping @Sendable (Int) -> Bool,
    dynamicPort: @escaping @Sendable () -> Int?
  ) {
    isPortAvailableHandler = isPortAvailable
    dynamicPortHandler = dynamicPort
  }

  public func allocate(
    preferredPort: Int,
    forceDynamicPort: Bool = false
  ) -> LocalSitePreviewPortAllocation? {
    if !forceDynamicPort, isPortAvailableHandler(preferredPort) {
      return LocalSitePreviewPortAllocation(port: preferredPort, usesDynamicPort: false)
    }
    // Closing the allocation socket releases its port. Try another candidate if
    // the immediate recheck detects a competing listener; this is not a lease.
    for _ in 0..<3 {
      guard let dynamicPort = dynamicPortHandler() else { return nil }
      if isPortAvailableHandler(dynamicPort) {
        return LocalSitePreviewPortAllocation(port: dynamicPort, usesDynamicPort: true)
      }
    }
    return nil
  }

  public static func isPortAvailable(_ port: Int) -> Bool {
    #if canImport(Darwin)
      guard (1...65_535).contains(port) else { return false }
      let descriptor = socket(AF_INET, SOCK_STREAM, 0)
      guard descriptor >= 0 else { return false }
      defer { close(descriptor) }

      var address = sockaddr_in()
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      address.sin_family = sa_family_t(AF_INET)
      address.sin_port = in_port_t(port).bigEndian
      address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

      let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
          bind(descriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
      }
      return result == 0
    #else
      return false
    #endif
  }

  public static func allocateDynamicPort() -> Int? {
    #if canImport(Darwin)
      let descriptor = socket(AF_INET, SOCK_STREAM, 0)
      guard descriptor >= 0 else { return nil }
      defer { close(descriptor) }

      var address = sockaddr_in()
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      address.sin_family = sa_family_t(AF_INET)
      address.sin_port = 0
      address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

      let bindResult = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
          bind(descriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
      }
      guard bindResult == 0 else { return nil }

      var boundAddress = sockaddr_in()
      var addressLength = socklen_t(MemoryLayout<sockaddr_in>.size)
      let nameResult = withUnsafeMutablePointer(to: &boundAddress) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
          getsockname(descriptor, sockaddrPointer, &addressLength)
        }
      }
      guard nameResult == 0 else { return nil }
      return Int(UInt16(bigEndian: boundAddress.sin_port))
    #else
      return nil
    #endif
  }
}

public enum LocalSitePreviewError: LocalizedError, Sendable {
  case invalidRoot(String)
  case dependencyDiagnostics(LocalSitePreviewDiagnostics)
  case portUnavailable(Int)
  case authorizationRequired
  case executionPlanChanged
  case authorizationStoreUnavailable(String)
  case launchFailed(String)

  public var errorDescription: String? {
    switch self {
    case .invalidRoot(let rootPath):
      return CoreL10n.format("本地预览仓库目录不可用：%@", rootPath)
    case .dependencyDiagnostics(let diagnostics):
      let messages = diagnostics.blockingMessages
      if messages.isEmpty {
        return CoreL10n.text("本地预览依赖检查未通过。")
      }
      return CoreL10n.format("本地预览依赖检查未通过：%@", messages.joined(separator: "；"))
    case .portUnavailable(let port):
      return CoreL10n.format("本地预览端口 %d 已被占用，请重新分配端口后再试。", port)
    case .authorizationRequired:
      return CoreL10n.text("本地预览需要先确认当前仓库和启动命令。")
    case .executionPlanChanged:
      return CoreL10n.text("本地预览计划已变更，请重新检查并确认后再启动。")
    case .authorizationStoreUnavailable(let message):
      return CoreL10n.format("无法保存本地预览授权：%@", message)
    case .launchFailed(let message):
      return CoreL10n.format("本地预览启动失败：%@", message)
    }
  }
}
