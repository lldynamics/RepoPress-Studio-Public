import Foundation
import XCTest
import os

@testable import PublishingCoreSupport

final class ManagedURLSessionTests: XCTestCase {
  func testSessionIsLazyAndSharedByOwnerCopies() {
    let factory = SessionFactoryProbe()
    let owner = ManagedURLSession { factory.makeSession() }
    let copy = owner
    XCTAssertFalse(owner.hasCreatedSession)
    XCTAssertEqual(factory.creationCount, 0)
    XCTAssertTrue(owner.session === copy.session)
    XCTAssertEqual(factory.creationCount, 1)
  }

  func testOnlyLastOwnedReferenceInvalidatesSession() async {
    let invalidated = expectation(description: "Last owner invalidates session")
    let delegate = InvalidationObserver(invalidated: invalidated)
    let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
    var owner: ManagedURLSession? = ManagedURLSession(session: session, ownsSession: true)
    var copy = owner
    owner = nil
    XCTAssertEqual(delegate.invalidationCount, 0)
    XCTAssertNotNil(copy)
    copy = nil
    await fulfillment(of: [invalidated], timeout: 3)
    XCTAssertEqual(delegate.invalidationCount, 1)
  }

  func testBorrowedSessionIsNeverInvalidatedByTransportOwner() async {
    let invalidated = expectation(description: "Borrowed session stays valid")
    invalidated.isInverted = true
    let delegate = InvalidationObserver(invalidated: invalidated)
    let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
    autoreleasepool {
      let owner = ManagedURLSession(session: session)
      XCTAssertTrue(owner.session === session)
    }
    await fulfillment(of: [invalidated], timeout: 0.05)
    XCTAssertEqual(delegate.invalidationCount, 0)
    delegate.stopObserving()
    session.invalidateAndCancel()
  }

  func testRealSessionDelegateReceivesInvalidationWhenOwnerEnds() async {
    let invalidated = expectation(description: "Owned session invalidated")
    autoreleasepool {
      let delegate = InvalidationObserver(invalidated: invalidated)
      let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
      let owner = ManagedURLSession(session: session, ownsSession: true)
      withExtendedLifetime(owner) {}
    }
    await fulfillment(of: [invalidated], timeout: 3)
  }
}

private final class SessionFactoryProbe: Sendable {
  private let count = OSAllocatedUnfairLock(initialState: 0)
  var creationCount: Int { count.withLock { $0 } }
  func makeSession() -> URLSession {
    count.withLock { $0 += 1 }
    return URLSession(configuration: .ephemeral)
  }
}

private final class InvalidationObserver: NSObject, URLSessionDelegate, @unchecked Sendable {
  private let countLock = NSLock()
  private var count = 0
  private var isObserving = true
  var invalidationCount: Int { countLock.withLock { count } }
  func stopObserving() { countLock.withLock { isObserving = false } }
  let invalidated: XCTestExpectation
  init(invalidated: XCTestExpectation) { self.invalidated = invalidated }
  func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
    let shouldFulfill = countLock.withLock {
      count += 1
      return isObserving
    }
    if shouldFulfill { invalidated.fulfill() }
  }
}
