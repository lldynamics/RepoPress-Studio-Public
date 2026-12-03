import Foundation
import PublishingCoreSupport

public struct GitCommandResult: Sendable, Hashable {
  public var terminationStatus: Int32
  /// Standard output preserved separately for callers that parse Git's
  /// machine-readable output. Use `output` for diagnostics and logs because
  /// this field intentionally retains the raw command output.
  public var standardOutput: String
  /// Standard error preserved separately for diagnostics after sensitive
  /// values have been redacted.
  public var standardError: String
  /// Combined, reader-facing diagnostic output retained for source
  /// compatibility with existing callers.
  public var output: String
  public var didTimeOut: Bool
  public var wasOutputTruncated: Bool

  /// Source-compatible initializer for callers that previously supplied one
  /// combined output string. The value is treated as standard output.
  public init(
    terminationStatus: Int32,
    output: String,
    didTimeOut: Bool = false,
    wasOutputTruncated: Bool = false
  ) {
    self.terminationStatus = terminationStatus
    self.standardOutput = output
    self.standardError = ""
    self.output = GitCommandLogRedactor.redactedDiagnosticText(output)
    self.didTimeOut = didTimeOut
    self.wasOutputTruncated = wasOutputTruncated
  }

  public init(
    terminationStatus: Int32,
    standardOutput: String,
    standardError: String,
    didTimeOut: Bool = false,
    wasOutputTruncated: Bool = false
  ) {
    self.terminationStatus = terminationStatus
    self.standardOutput = standardOutput
    self.standardError = GitCommandLogRedactor.redactedDiagnosticText(standardError)
    self.output = GitCommandLogRedactor.redactedDiagnosticText(
      Self.combinedDiagnosticOutput(
        standardOutput: standardOutput,
        standardError: self.standardError
      )
    )
    self.didTimeOut = didTimeOut
    self.wasOutputTruncated = wasOutputTruncated
  }

  init(
    terminationStatus: Int32,
    standardOutput: String,
    standardError: String,
    diagnosticOutput: String,
    didTimeOut: Bool,
    wasOutputTruncated: Bool
  ) {
    self.terminationStatus = terminationStatus
    self.standardOutput = standardOutput
    self.standardError = GitCommandLogRedactor.redactedDiagnosticText(standardError)
    self.output = GitCommandLogRedactor.redactedDiagnosticText(diagnosticOutput)
    self.didTimeOut = didTimeOut
    self.wasOutputTruncated = wasOutputTruncated
  }

  private static func combinedDiagnosticOutput(
    standardOutput: String,
    standardError: String
  ) -> String {
    [standardOutput, standardError]
      .map(\.trimmedForPublishing)
      .filter { !$0.isEmpty }
      .joined(separator: "\n")
  }
}

public enum GitCommandInputDelimiter: String, Sendable {
  case newline = "\n"
  case nul = "\0"
}
