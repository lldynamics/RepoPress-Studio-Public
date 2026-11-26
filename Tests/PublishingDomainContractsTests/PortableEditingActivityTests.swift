import Foundation
import XCTest

@testable import PublishingDomainContracts

final class PortableEditingActivityTests: XCTestCase {
  func testCounterRevisionsMergeIdempotentlyAndRejectContradictions() throws {
    let draft = UUID()
    let day = "2026-10-31"
    let a = PortableEditingActivityRecord(
      id: PortableEditingActivityRecord.counterID(draftID: draft, dayKey: day),
      kind: "daily-counter", metric: "mac-writing-unit-v1", platform: "macos", originDraftID: draft,
      dayKey: day, inserted: 3, deleted: 1, revision: 1, net: 2)
    var b = a
    b.revision = 2
    b.inserted = 5
    b.deleted = 2
    b.net = 3
    let old = PortableEditingActivityBundle(records: [a])
    let new = PortableEditingActivityBundle(records: [b])
    XCTAssertEqual(try old.merging(new).merging(old), new)
    XCTAssertEqual(try new.merging(new), new)
    var conflict = b
    conflict.inserted = 6
    conflict.net = 4
    XCTAssertThrowsError(try new.merging(.init(records: [conflict])))
    var decrease = b
    decrease.revision = 3
    decrease.inserted = 1
    decrease.net = -1
    XCTAssertThrowsError(try new.merging(.init(records: [decrease])))
    var unknown = b
    unknown.revision = 3
    unknown.inserted = nil
    unknown.deleted = nil
    XCTAssertNil(try new.merging(.init(records: [unknown])).records.first?.inserted)
  }

  func testStrictWireDecodeRejectsUnknownNullAndInvalidCivilDay() throws {
    let bundle = PortableEditingActivityBundle()
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(bundle)) as? [String: Any])
    object["unrecognized"] = true
    XCTAssertThrowsError(
      try JSONDecoder().decode(
        PortableEditingActivityBundle.self, from: JSONSerialization.data(withJSONObject: object)))
    object.removeValue(forKey: "unrecognized")
    object["privateHistory"] = NSNull()
    XCTAssertThrowsError(
      try JSONDecoder().decode(
        PortableEditingActivityBundle.self, from: JSONSerialization.data(withJSONObject: object)))
    XCTAssertNil(PortableEditingActivityBundle.date(for: "2026-02-30", timeZone: .gmt))
    XCTAssertNil(PortableEditingActivityBundle.date(for: "2026-2-03", timeZone: .gmt))
  }
}
