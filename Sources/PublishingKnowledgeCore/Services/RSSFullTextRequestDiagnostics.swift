import Foundation
import os

/// Bounded diagnostics for shared extraction work. Source URLs, article IDs,
/// credentials, response bodies and error descriptions never enter this value.
public struct RSSFullTextRequestDiagnostic: Equatable, Sendable {
  public enum Outcome: String, Sendable {
    case ready, rejected, cancelled, networkFailure, httpFailure, persistenceFailure, otherFailure
  }

  public let requestID: UUID
  public let outcome: Outcome
  public let durationMilliseconds: Double

  var logMessage: String {
    "RSS full-text request \(requestID.uuidString): \(outcome.rawValue), \(durationMilliseconds) ms"
  }

  static func outcome(for error: Error) -> Outcome {
    if error is CancellationError { return .cancelled }
    if let error = error as? URLError {
      return error.code == .cancelled ? .cancelled : .networkFailure
    }
    if let error = error as? RSSReaderError {
      switch error {
      case .network, .invalidHTTPResponse: return .networkFailure
      case .httpStatus: return .httpFailure
      case .persistence: return .persistenceFailure
      default: return .otherFailure
      }
    }
    return .otherFailure
  }

  private static let logger = Logger(subsystem: "com.repopress", category: "RSSFullText")

  static func log(_ event: Self) {
    switch event.outcome {
    case .ready, .rejected, .cancelled:
      logger.debug("\(event.logMessage, privacy: .public)")
    case .networkFailure, .httpFailure, .persistenceFailure, .otherFailure:
      logger.error("\(event.logMessage, privacy: .public)")
    }
  }
}

/// Fixed-size counters and the latest event; no growing history is retained.
public struct RSSFullTextRequestDiagnosticSummary: Equatable, Sendable {
  public private(set) var completedCount = 0
  public private(set) var failureCount = 0
  public private(set) var cancellationCount = 0
  public private(set) var rejectionCount = 0
  public private(set) var lastEvent: RSSFullTextRequestDiagnostic?

  mutating func record(_ event: RSSFullTextRequestDiagnostic) {
    completedCount += 1
    switch event.outcome {
    case .ready: break
    case .cancelled: cancellationCount += 1
    case .rejected: rejectionCount += 1
    case .networkFailure, .httpFailure, .persistenceFailure, .otherFailure: failureCount += 1
    }
    lastEvent = event
  }
}
