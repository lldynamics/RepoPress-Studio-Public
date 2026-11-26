import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class RSSMenuBarPeekInsertionBindingTests: XCTestCase {
  func testRepeatedSceneEchoDoesNotWritePreference() {
    var value = false
    var writes = 0
    let binding = RSSMenuBarPeekInsertionBinding.idempotent(
      Binding(
        get: { value },
        set: {
          value = $0
          writes += 1
        }))
    for _ in 0..<100 { binding.wrappedValue = false }
    XCTAssertEqual(writes, 0)
    binding.wrappedValue = true
    for _ in 0..<100 { binding.wrappedValue = true }
    XCTAssertEqual(writes, 1)
    binding.wrappedValue = false
    XCTAssertEqual(writes, 2)
    XCTAssertFalse(value)
  }

  func testExternalPreferenceChangesRemainVisible() {
    var value = false
    var writes = 0
    let binding = RSSMenuBarPeekInsertionBinding.idempotent(
      Binding(
        get: { value },
        set: {
          value = $0
          writes += 1
        }))
    value = true
    XCTAssertTrue(binding.wrappedValue)
    binding.wrappedValue = true
    XCTAssertEqual(writes, 0)
    binding.wrappedValue = false
    XCTAssertFalse(value)
    XCTAssertEqual(writes, 1)
  }

  func testEffectiveBindingSuppressesSceneAndPreservesPreferenceWhenModuleDisabled() {
    var value = true
    var writes = 0
    let disabledBinding = RSSMenuBarPeekInsertionBinding.effective(
      preference: Binding(
        get: { value },
        set: {
          value = $0
          writes += 1
        }
      ),
      isModuleEnabled: false
    )
    XCTAssertFalse(disabledBinding.wrappedValue)
    disabledBinding.wrappedValue = false
    disabledBinding.wrappedValue = true
    XCTAssertTrue(value)
    XCTAssertEqual(writes, 0)

    let reenabledBinding = RSSMenuBarPeekInsertionBinding.effective(
      preference: Binding(
        get: { value },
        set: {
          value = $0
          writes += 1
        }
      ),
      isModuleEnabled: true
    )
    XCTAssertTrue(reenabledBinding.wrappedValue)
    reenabledBinding.wrappedValue = false
    XCTAssertFalse(value)
    XCTAssertEqual(writes, 1)
  }
}
