import Foundation

public struct JinfangProvenanceSignatureReport: Codable, Equatable, Sendable {
  public let ok: Bool
  public let dryRun: Bool?
  public let merkleRoot: String?
  public let provenanceSha256: String?
  public let pgpSigned: Bool?
  public let pgpError: String?
  public let sigPath: String?
  public let otsStamped: Bool?
  public let otsError: String?
  public let otsPath: String?
  public let error: String?

  public init(
    ok: Bool,
    dryRun: Bool? = nil,
    merkleRoot: String? = nil,
    provenanceSha256: String? = nil,
    pgpSigned: Bool? = nil,
    pgpError: String? = nil,
    sigPath: String? = nil,
    otsStamped: Bool? = nil,
    otsError: String? = nil,
    otsPath: String? = nil,
    error: String? = nil
  ) {
    self.ok = ok
    self.dryRun = dryRun
    self.merkleRoot = merkleRoot
    self.provenanceSha256 = provenanceSha256
    self.pgpSigned = pgpSigned
    self.pgpError = pgpError
    self.sigPath = sigPath
    self.otsStamped = otsStamped
    self.otsError = otsError
    self.otsPath = otsPath
    self.error = error
  }
}

public enum JinfangProvenanceSigningError: Error, Equatable, Sendable {
  case notJinfangRepository
  case missingStudioScript
  case missingNodeRuntime
  case executionFailed(String)
}

/// Invokes `node ./scripts/studio.mjs sign-provenance` inside a verified Jinfang
/// repository using the bounded process-group runner.
public struct JinfangProvenanceSigningService: Sendable {
  public static let defaultTimeout: TimeInterval = 120
  public static let defaultMaximumOutputBytes = 256 * 1_024

  private let commandRunner: RepositoryPublishPreflightCommandRunner
  private let trustedExecutable: @Sendable (String) -> String?
  private let timeout: TimeInterval
  private let maximumOutputBytes: Int

  public init(
    commandRunner: RepositoryPublishPreflightCommandRunner = .production,
    trustedExecutable: @escaping @Sendable (String) -> String? =
      RepositoryPublishPreflightService.resolveTrustedExecutable,
    timeout: TimeInterval = JinfangProvenanceSigningService.defaultTimeout,
    maximumOutputBytes: Int = JinfangProvenanceSigningService.defaultMaximumOutputBytes
  ) {
    self.commandRunner = commandRunner
    self.trustedExecutable = trustedExecutable
    self.timeout = max(5, timeout)
    self.maximumOutputBytes = max(4_096, maximumOutputBytes)
  }

  public func signProvenance(
    in rootURL: URL,
    gpgKeyID: String? = nil,
    stampOpenTimestamps: Bool = false,
    dryRun: Bool = false
  ) throws -> JinfangProvenanceSignatureReport {
    let root = rootURL.standardizedFileURL.resolvingSymlinksInPath()
    guard JinfangSiteRepository.matches(rootURL: root) else {
      throw JinfangProvenanceSigningError.notJinfangRepository
    }
    let scriptURL = root.appendingPathComponent("scripts/studio.mjs")
    guard
      let values = try? scriptURL.resourceValues(
        forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
      ),
      values.isSymbolicLink != true,
      values.isRegularFile == true
    else {
      throw JinfangProvenanceSigningError.missingStudioScript
    }
    guard let nodePath = trustedExecutable("node") else {
      throw JinfangProvenanceSigningError.missingNodeRuntime
    }

    var arguments = ["./scripts/studio.mjs", "sign-provenance"]
    if let key = gpgKeyID?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
      arguments.append(contentsOf: ["--key", key])
    }
    if stampOpenTimestamps {
      arguments.append("--stamp-ots")
    }
    if dryRun {
      arguments.append("--dry-run")
    }

    let command = RepositoryPublishPreflightCommand(
      stage: .build,
      executablePath: nodePath,
      arguments: arguments,
      workingDirectoryPath: root.path,
      timeout: timeout,
      maximumOutputBytes: maximumOutputBytes
    )
    let result = commandRunner.run(command)
    let outputData = Data(result.standardOutput.utf8)
    if let decoded = try? JSONDecoder().decode(
      JinfangProvenanceSignatureReport.self, from: outputData)
    {
      if decoded.ok {
        return decoded
      }
      let reason =
        decoded.error ?? decoded.pgpError ?? decoded.otsError ?? "Provenance signing failed"
      throw JinfangProvenanceSigningError.executionFailed(reason)
    }

    let fallbackReason =
      [result.standardError, result.standardOutput]
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty } ?? "Provenance signing failed"
    throw JinfangProvenanceSigningError.executionFailed(fallbackReason)
  }
}
