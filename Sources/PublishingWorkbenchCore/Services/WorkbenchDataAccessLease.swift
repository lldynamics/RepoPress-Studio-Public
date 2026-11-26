import Darwin
import Foundation

/// The GUI holds shared access for its lifetime. An external mutation needs
/// exclusive access, so it cannot race editor buffers that have not been saved.
/// This supplements (and never replaces) the persistence store's revision CAS.
public final class WorkbenchDataAccessLease: Sendable {
  private let descriptor: Int32

  public enum Access: Sendable {
    case application
    case externalWrite
  }

  public enum Failure: Error, LocalizedError {
    case unavailable
    case busy

    public var errorDescription: String? {
      switch self {
      case .unavailable: return "Cannot lock this workspace for external access."
      case .busy: return "Workspace is in use. Close RepoPress before external writes and retry."
      }
    }
  }

  public init(rootURL: URL, access: Access) throws {
    let path = rootURL.appendingPathComponent("workbench.external-access.lock").path
    let fd = Darwin.open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
    guard fd >= 0 else { throw Failure.unavailable }
    let operation = access == .application ? LOCK_SH : LOCK_EX
    guard flock(fd, operation | LOCK_NB) == 0 else {
      Darwin.close(fd)
      throw Failure.busy
    }
    descriptor = fd
  }

  deinit {
    _ = flock(descriptor, LOCK_UN)
    Darwin.close(descriptor)
  }
}
