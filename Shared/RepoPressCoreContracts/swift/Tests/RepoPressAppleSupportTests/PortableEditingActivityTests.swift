import CryptoKit
import Foundation
@testable import RepoPressAppleSupport
import XCTest

final class PortableEditingActivityTests: XCTestCase {
  private func digest(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  private func validEvent(
    id: UUID = UUID(),
    draftID: UUID = UUID(),
    profileID: UUID = UUID(),
    deviceID: UUID = UUID(),
    dayKey: String = "2026-09-23",
    timeZoneID: String = "Asia/Shanghai",
    occurredAtSeconds: Double = 1_790_121_600.25,
    wasPrivate: Bool = false,
    inserted: Int = 12,
    deleted: Int = 3
  ) -> PortableEditingActivityRecord {
    PortableEditingActivityRecord(
      id: id.uuidString.lowercased(),
      kind: "event",
      metric: "swift-character-v1",
      platform: "ios",
      originDraftID: draftID,
      originProfileID: profileID,
      deviceID: deviceID,
      dayKey: dayKey,
      timeZoneID: timeZoneID,
      occurredAtSeconds: occurredAtSeconds,
      wasPrivate: wasPrivate,
      inserted: inserted,
      deleted: deleted,
      beforeDigest: digest("before"),
      afterDigest: digest("after")
    )
  }

  private func validCounter(
    draftID: UUID = UUID(),
    profileID: UUID = UUID(),
    dayKey: String = "2026-09-24",
    revision: Int = 1,
    inserted: Int? = 50,
    deleted: Int? = 10,
    net: Int = 40
  ) -> PortableEditingActivityRecord {
    PortableEditingActivityRecord(
      id: PortableEditingActivityRecord.counterID(draftID: draftID, dayKey: dayKey),
      kind: "daily-counter",
      metric: "mac-writing-unit-v1",
      platform: "macos",
      originDraftID: draftID,
      originProfileID: profileID,
      dayKey: dayKey,
      wasPrivate: false,
      inserted: inserted,
      deleted: deleted,
      revision: revision,
      net: net
    )
  }

  func testEventAndDailyCounterRoundTripAndDateHelpers() throws {
    let event = validEvent()
    let counter = validCounter()
    let bundle = PortableEditingActivityBundle(privateHistory: false, records: [event, counter])
    let data = try JSONEncoder().encode(bundle)
    let decoded = try JSONDecoder().decode(PortableEditingActivityBundle.self, from: data)
    XCTAssertEqual(decoded, bundle)

    let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
    XCTAssertEqual(
      PortableEditingActivityBundle.dayKey(
        for: Date(timeIntervalSince1970: 1_790_121_600.25),
        timeZone: shanghai
      ),
      "2026-09-23"
    )
    XCTAssertNotNil(PortableEditingActivityBundle.date(for: "2026-09-23", timeZone: shanghai))
    XCTAssertNil(PortableEditingActivityBundle.date(for: "2026-02-30", timeZone: .gmt))
    XCTAssertNil(PortableEditingActivityBundle.date(for: "2026-9-23", timeZone: .gmt))
    XCTAssertNil(PortableEditingActivityBundle.date(for: "0000-01-01", timeZone: .gmt))
  }

  func testRecordValidationRejectsMalformedEventAndCounterPayloads() throws {
    var badDay = validEvent()
    badDay.dayKey = "2026-02-30"
    XCTAssertThrowsError(try badDay.validate())

    var mismatchDay = validEvent()
    mismatchDay.dayKey = "2026-09-24"
    XCTAssertThrowsError(try mismatchDay.validate())

    var uppercaseID = validEvent()
    uppercaseID.id = uppercaseID.id.uppercased()
    XCTAssertThrowsError(try uppercaseID.validate())

    var badTime = validEvent()
    badTime.occurredAtSeconds = 300_000_000_000
    XCTAssertThrowsError(try badTime.validate())

    var badDigest = validEvent()
    badDigest.afterDigest = digest("after").uppercased()
    XCTAssertThrowsError(try badDigest.validate())

    var badCounterID = validCounter()
    badCounterID.id = String(repeating: "a", count: 64)
    XCTAssertThrowsError(try badCounterID.validate())

    var badNet = validCounter(inserted: 20, deleted: 5, net: 10)
    XCTAssertThrowsError(try badNet.validate())
    badNet.net = 15
    badNet.revision = 0
    XCTAssertThrowsError(try badNet.validate())

    var unknownKind = validEvent()
    unknownKind.kind = "custom"
    XCTAssertThrowsError(try unknownKind.validate())

    var halfCount = validCounter(inserted: 10, deleted: nil, net: 10)
    XCTAssertThrowsError(try halfCount.validate())
    halfCount.deleted = 0
    XCTAssertNoThrow(try halfCount.validate())

    // Decoding rejects unknown keys and JSON nulls.
    let validData = try JSONEncoder().encode(PortableEditingActivityBundle(records: [validEvent()]))
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: validData) as? [String: Any])
    json["extra"] = 1
    XCTAssertThrowsError(try JSONDecoder().decode(PortableEditingActivityBundle.self, from: JSONSerialization.data(withJSONObject: json)))
    json.removeValue(forKey: "extra")
    var records = try XCTUnwrap(json["records"] as? [[String: Any]])
    records[0]["revision"] = NSNull()
    json["records"] = records
    XCTAssertThrowsError(try JSONDecoder().decode(PortableEditingActivityBundle.self, from: JSONSerialization.data(withJSONObject: json)))
  }

  func testBundleValidationAndMergingRules() throws {
    let event = validEvent()
    let duplicate = PortableEditingActivityBundle(records: [event, event])
    XCTAssertThrowsError(try duplicate.validated()) { error in
      XCTAssertEqual(error as? PortableEditingActivityError, .conflictingIdentity)
    }

    var wrongVersion = PortableEditingActivityBundle(records: [event])
    wrongVersion.version = 2
    XCTAssertThrowsError(try wrongVersion.validated()) { error in
      XCTAssertEqual(error as? PortableEditingActivityError, .unsupportedVersion)
    }

    // Identical events merge idempotently; conflicting payload for same ID fails.
    let bundleA = PortableEditingActivityBundle(privateHistory: false, records: [event])
    XCTAssertEqual(try bundleA.merging(bundleA), bundleA)
    var modifiedEvent = event
    modifiedEvent.inserted = 99
    XCTAssertThrowsError(try bundleA.merging(.init(privateHistory: false, records: [modifiedEvent]))) { error in
      XCTAssertEqual(error as? PortableEditingActivityError, .conflictingIdentity)
    }

    // Monotonic daily counter revision upgrade succeeds, regression throws.
    let draftID = UUID()
    let profileID = UUID()
    let counterV1 = validCounter(draftID: draftID, profileID: profileID, revision: 1, inserted: 10, deleted: 2, net: 8)
    let counterV2 = validCounter(draftID: draftID, profileID: profileID, revision: 2, inserted: 20, deleted: 4, net: 16)
    let merged = try PortableEditingActivityBundle(privateHistory: false, records: [counterV1])
      .merging(.init(privateHistory: true, records: [counterV2]))
    XCTAssertTrue(merged.privateHistory)
    XCTAssertEqual(merged.records, [counterV2])

    let regressedCounter = validCounter(draftID: draftID, profileID: profileID, revision: 3, inserted: 15, deleted: 4, net: 11)
    XCTAssertThrowsError(try merged.merging(.init(records: [regressedCounter]))) { error in
      XCTAssertEqual(error as? PortableEditingActivityError, .conflictingIdentity)
    }
  }
}
