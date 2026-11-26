import Foundation

/// A single, non-interactive command used by the repository-wide publication gate.
/// The service only launches absolute executables from trusted tool directories.
public struct RepositoryPublishPreflightCommand: Hashable, Sendable {
  public enum Stage: String, Codable, Hashable, Sendable {
    case check
    case build
  }

  public let stage: Stage
  public let executablePath: String
  public let arguments: [String]
  public let workingDirectoryPath: String
  public let timeout: TimeInterval
  public let maximumOutputBytes: Int
  public let environmentOverrides: [String: String]

  public init(
    stage: Stage,
    executablePath: String,
    arguments: [String],
    workingDirectoryPath: String,
    timeout: TimeInterval,
    maximumOutputBytes: Int,
    environmentOverrides: [String: String] = [:]
  ) {
    self.stage = stage
    self.executablePath = executablePath
    self.arguments = arguments
    self.workingDirectoryPath = workingDirectoryPath
    self.timeout = max(1, timeout)
    self.maximumOutputBytes = max(1_024, maximumOutputBytes)
    self.environmentOverrides = environmentOverrides
  }
}

/// The bounded result returned by a trusted local command runner.
public struct RepositoryPublishPreflightCommandResult: Hashable, Sendable {
  public enum Termination: String, Codable, Hashable, Sendable {
    case exited
    case timedOut
    case outputTruncated
    case launchFailed
  }

  public let termination: Termination
  public let exitStatus: Int32?
  public let standardOutput: String
  public let standardError: String

  public init(
    termination: Termination,
    exitStatus: Int32? = nil,
    standardOutput: String = "",
    standardError: String = ""
  ) {
    self.termination = termination
    self.exitStatus = exitStatus
    self.standardOutput = standardOutput
    self.standardError = standardError
  }
}

/// Injectable command boundary. Tests can provide deterministic results without
/// relying on locally installed site-generator binaries.
public struct RepositoryPublishPreflightCommandRunner: Sendable {
  public typealias Operation =
    @Sendable (RepositoryPublishPreflightCommand) -> RepositoryPublishPreflightCommandResult

  private let operation: Operation

  public init(operation: @escaping Operation) {
    self.operation = operation
  }

  public func run(_ command: RepositoryPublishPreflightCommand)
    -> RepositoryPublishPreflightCommandResult
  {
    operation(command)
  }
}

public enum RepositoryPublishPreflightSkipReason: String, Codable, Hashable, Sendable {
  case nonZolaProfile
  case zolaConfigurationNotFound
  case unsupportedSiteKind
}

public enum RepositoryPublishPreflightFailure: String, Codable, Hashable, Sendable {
  case repositoryUnavailable
  case zolaUnavailable
  case checkFailed
  case buildFailed
  case timedOut
  case outputTruncated
  case launchFailed
  case temporaryOutputUnavailable
  case configurationUnavailable
  case toolUnavailable
  case dependencyUnavailable
  case unsafeRepositoryLink
  case buildAuthorizationRequired
  case buildInputsUnavailable
}

public enum RepositoryPublishPreflightOutcome: Hashable, Sendable {
  case passed
  case skipped(RepositoryPublishPreflightSkipReason)
  case failed(RepositoryPublishPreflightFailure)
}

/// UI-ready publication-gate evidence. Diagnostic text is bounded and
/// sanitized by the service; it never includes the launch environment.
public struct RepositoryPublishPreflightResult: Hashable, Sendable {
  public let outcome: RepositoryPublishPreflightOutcome
  public let message: String
  public let diagnostics: [String]
  public let authorizationRequest: RepositoryPublishBuildAuthorizationRequest?

  public init(
    outcome: RepositoryPublishPreflightOutcome,
    message: String,
    diagnostics: [String] = [],
    authorizationRequest: RepositoryPublishBuildAuthorizationRequest? = nil
  ) {
    self.outcome = outcome
    self.message = message
    self.diagnostics = diagnostics
    self.authorizationRequest = authorizationRequest
  }

  public var blocksPublication: Bool {
    if case .failed = outcome { return true }
    return false
  }
}
