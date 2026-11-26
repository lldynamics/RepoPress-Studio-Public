import Foundation
import os

/// URLSession retains its delegate until invalidation. This owner is shared by
/// transport value copies and creates the session only when networking starts.
/// Caller-injected sessions remain under the caller's lifecycle control.
package final class ManagedURLSession: Sendable {
  private let cachedSession: OSAllocatedUnfairLock<URLSession?>
  private let createSession: @Sendable () -> URLSession
  private let ownsSession: Bool

  package init(createSession: @escaping @Sendable () -> URLSession) {
    cachedSession = OSAllocatedUnfairLock(initialState: nil)
    self.createSession = createSession
    ownsSession = true
  }

  package init(session: URLSession, ownsSession: Bool = false) {
    cachedSession = OSAllocatedUnfairLock(initialState: session)
    createSession = { session }
    self.ownsSession = ownsSession
  }

  package var session: URLSession {
    cachedSession.withLock { current in
      if let current { return current }
      let session = createSession()
      current = session
      return session
    }
  }

  package var hasCreatedSession: Bool {
    cachedSession.withLock { $0 != nil }
  }

  deinit {
    if ownsSession {
      cachedSession.withLock { $0 }?.finishTasksAndInvalidate()
    }
  }
}
