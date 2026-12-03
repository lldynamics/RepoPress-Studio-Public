import Foundation

/// A public-facing rejection shared by the browser transport and editing session.
/// Underlying filesystem, repository and credential errors stay on the host.
public struct BrowserWorkbenchFailure: LocalizedError, Sendable {
  public let status: Int
  public let message: String
  public var errorDescription: String? { message }

  public init(status: Int, message: String) {
    self.status = status
    self.message = message
  }
}
