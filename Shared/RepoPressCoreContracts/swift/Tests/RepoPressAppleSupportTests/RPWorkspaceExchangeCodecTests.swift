import CryptoKit
import Foundation
@testable import RepoPressAppleSupport
import XCTest

final class RPWorkspaceExchangeCodecTests: XCTestCase {
  private func fixtureData(_ name: String) throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
  }

  private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private func makeProfile(
    id: UUID = UUID(),
    siteKind: String = "zola",
    repoOwner: String = "owner",
    repoName: String = "repo",
    branch: String = "main"
  ) -> RPWorkspaceExchangeProfile {
    RPWorkspaceExchangeProfile(
      id: id,
      name: "Test Site",
      siteKind: siteKind,
      repoOwner: repoOwner,
      repoName: repoName,
      branch: branch
    )
  }

  private func makeDraft(
    id: UUID = UUID(),
    scope: String = "general",
    sourceProfileID: UUID? = nil,
    sourceDraft: Bool? = nil,
    editingActivity: PortableEditingActivityBundle? = nil,
    attachments: [RPWorkspaceExchangeAttachment] = [],
    coverAttachmentID: UUID? = nil,
    date: Date = Date(timeIntervalSince1970: 1_730_000_000)
  ) -> RPWorkspaceExchangeDraft {
    RPWorkspaceExchangeDraft(
      id: id,
      scope: scope,
      sourceProfileID: sourceProfileID,
      title: "Sample",
      date: date,
      slug: "sample",
      tags: ["swift"],
      categories: ["dev"],
      authors: ["RepoPress"],
      visibility: "public",
      summary: "Summary",
      bodyMarkdown: "Body",
      sourceDraft: sourceDraft,
      customFrontMatterPresetFields: nil,
      editingActivity: editingActivity,
      coverAttachmentID: coverAttachmentID,
      createdAt: date,
      updatedAt: date,
      attachments: attachments
    )
  }

  func testGoldenFixturesV1V2V3DecodeAndReencodeWithExactPayloadDigests() throws {
    struct Fixture {
      let name: String
      let version: Int
      let digest: String
    }

    let expectations = [
      Fixture(name: "portable-workspace-v1", version: 1, digest: "58bb2856281f5f4fab30858bd7c451a34d8f8655809f3851741d9ec62e12f3d7"),
      Fixture(name: "portable-workspace-v2", version: 2, digest: "b3771e7dd2e14aeaffe2f86e3cee9f985d4213f9bc395463a2efe06660084297"),
      Fixture(name: "portable-workspace-v3", version: 3, digest: "8a15bb118697062895a0193dc720d903366e7ea7e4e4604a4a7648119a1288e0"),
    ]
    for item in expectations {
      let package = try RPWorkspaceExchangeCodec.decode(fixtureData(item.name))
      XCTAssertEqual(package.manifest.version, item.version, item.name)
      XCTAssertEqual(package.manifest.payloadSHA256, item.digest, item.name)
      let reencoded = try RPWorkspaceExchangeCodec.encode(package.payload, createdAt: package.manifest.createdAt)
      let roundTrip = try RPWorkspaceExchangeCodec.decode(reencoded)
      XCTAssertEqual(roundTrip.manifest.version, item.version, item.name)
      XCTAssertEqual(roundTrip.manifest.payloadSHA256, item.digest, item.name)
      XCTAssertEqual(roundTrip.payload, package.payload, item.name)
    }

    let v3 = try RPWorkspaceExchangeCodec.decode(fixtureData("portable-workspace-v3"))
    let kinds = Set(v3.payload.drafts.first?.editingActivity?.records.map(\.kind) ?? [])
    XCTAssertEqual(kinds, ["event", "daily-counter"])
  }

  func testVersionInferenceAndDowngradeRejection() throws {
    let v3 = try RPWorkspaceExchangeCodec.decode(fixtureData("portable-workspace-v3"))
    XCTAssertThrowsError(try RPWorkspaceExchangeCodec.encode(v3.payload, version: 2)) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidFormat)
    }
    XCTAssertThrowsError(try RPWorkspaceExchangeCodec.encode(v3.payload, version: 4)) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .unsupportedVersion(4))
    }

    var v2Payload = v3.payload
    v2Payload.drafts[0].editingActivity = nil
    XCTAssertThrowsError(try RPWorkspaceExchangeCodec.encode(v2Payload, version: 1)) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidFormat)
    }
    let encodedV2 = try RPWorkspaceExchangeCodec.encode(v2Payload)
    XCTAssertEqual(try RPWorkspaceExchangeCodec.decode(encodedV2).manifest.version, 2)
  }

  func testAllRecognizedSiteKindsAndRepositoryPathSegmentValidation() throws {
    for kind in RPWorkspaceExchangeCodec.recognizedSiteKinds {
      let payload = RPWorkspaceExchangePayload(
        profiles: [makeProfile(siteKind: kind, repoOwner: "org/subteam", repoName: "site-repo")],
        drafts: []
      )
      let data = try RPWorkspaceExchangeCodec.encode(payload)
      XCTAssertEqual(try RPWorkspaceExchangeCodec.decode(data).payload.profiles.first?.siteKind, kind)
    }

    for badProfile in [
      makeProfile(siteKind: "unknown-ssg"),
      makeProfile(repoOwner: "../escape"),
      makeProfile(repoOwner: "org//team"),
      makeProfile(repoName: "owner/repo"),
      makeProfile(repoName: ".."),
    ] {
      XCTAssertThrowsError(
        try RPWorkspaceExchangeCodec.encode(.init(profiles: [badProfile], drafts: []))
      ) { error in
        XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidFormat)
      }
    }
  }

  func testEmptyPackageLimitsReferencesAndIntegrityErrors() throws {
    XCTAssertThrowsError(try RPWorkspaceExchangeCodec.encode(.init(profiles: [], drafts: []))) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .emptyPackage)
    }

    let profile = makeProfile()
    let badSiteDraft = makeDraft(scope: "site", sourceProfileID: nil)
    XCTAssertThrowsError(try RPWorkspaceExchangeCodec.encode(.init(profiles: [profile], drafts: [badSiteDraft]))) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidReference(.missingSiteProfileID))
    }

    let badGeneralDraft = makeDraft(scope: "general", sourceProfileID: UUID())
    XCTAssertThrowsError(try RPWorkspaceExchangeCodec.encode(.init(profiles: [], drafts: [badGeneralDraft]))) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidReference(.unexpectedGeneralProfileID))
    }

    let dupProfile = RPWorkspaceExchangePayload(profiles: [profile, profile], drafts: [])
    XCTAssertThrowsError(try RPWorkspaceExchangeCodec.encode(dupProfile)) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidReference(.duplicateProfileOrDraftID))
    }

    let bytes = Data([1, 2, 3])
    let tamperedAttachment = RPWorkspaceExchangeAttachment(
      id: UUID(),
      originalFilename: "cover.png",
      mimeType: "image/png",
      relativePublishPath: "images/cover.png",
      role: "cover",
      bytes: bytes,
      sha256: String(repeating: "0", count: 64)
    )
    let tamperedDraft = makeDraft(attachments: [tamperedAttachment], coverAttachmentID: tamperedAttachment.id)
    XCTAssertThrowsError(try RPWorkspaceExchangeCodec.encode(.init(profiles: [], drafts: [tamperedDraft]))) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidAttachmentHash("cover.png"))
    }

    let validDigest = sha256(bytes)
    let first = RPWorkspaceExchangeAttachment(
      id: UUID(),
      originalFilename: "a.png",
      mimeType: "image/png",
      relativePublishPath: "images/a.png",
      role: "cover",
      bytes: bytes,
      sha256: validDigest
    )
    let draftWithCover = makeDraft(attachments: [first], coverAttachmentID: first.id)
    XCTAssertNoThrow(try RPWorkspaceExchangeCodec.encode(.init(profiles: [], drafts: [draftWithCover])))

    var unknownRole = first
    unknownRole.role = "unknown"
    let invalidRoleDraft = makeDraft(attachments: [unknownRole])
    XCTAssertThrowsError(try RPWorkspaceExchangeCodec.encode(.init(profiles: [], drafts: [invalidRoleDraft]))) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidFormat)
    }

    let duplicatePath = RPWorkspaceExchangeAttachment(
      id: UUID(),
      originalFilename: "b.png",
      mimeType: "image/png",
      relativePublishPath: "IMAGES/a.png",
      role: "inline",
      bytes: bytes,
      sha256: validDigest
    )
    XCTAssertThrowsError(
      try RPWorkspaceExchangeCodec.encode(.init(profiles: [], drafts: [makeDraft(attachments: [first, duplicatePath])]))
    ) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidReference(.duplicateAttachmentPublishPath))
    }

    let secondCover = RPWorkspaceExchangeAttachment(
      id: UUID(),
      originalFilename: "c.png",
      mimeType: "image/png",
      relativePublishPath: "images/c.png",
      role: "cover",
      bytes: bytes,
      sha256: validDigest
    )
    XCTAssertThrowsError(
      try RPWorkspaceExchangeCodec.encode(.init(profiles: [], drafts: [makeDraft(attachments: [first, secondCover])]))
    ) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidReference(.multipleCoverAttachments))
    }

    let inline = RPWorkspaceExchangeAttachment(
      id: UUID(),
      originalFilename: "inline.png",
      mimeType: "image/png",
      relativePublishPath: "images/inline.png",
      role: "inline",
      bytes: bytes,
      sha256: validDigest
    )
    XCTAssertThrowsError(
      try RPWorkspaceExchangeCodec.encode(.init(profiles: [], drafts: [makeDraft(attachments: [inline], coverAttachmentID: inline.id)]))
    ) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidReference(.invalidCoverAttachment))
    }

    let badPathAttachment = RPWorkspaceExchangeAttachment(
      id: UUID(),
      originalFilename: "bad.png",
      mimeType: "image/png",
      relativePublishPath: "../escape.png",
      role: "inline",
      bytes: bytes,
      sha256: validDigest
    )
    XCTAssertThrowsError(
      try RPWorkspaceExchangeCodec.encode(.init(profiles: [], drafts: [makeDraft(attachments: [badPathAttachment])]))
    ) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidPath("../escape.png"))
    }
  }

  func testValidatePackageAndJSONShapeStrictRejections() throws {
    let v2 = try RPWorkspaceExchangeCodec.decode(fixtureData("portable-workspace-v2"))
    XCTAssertNoThrow(try RPWorkspaceExchangeCodec.validatePackage(v2))
    var mutated = v2
    mutated.payload.drafts[0].title = "Tampered"
    XCTAssertThrowsError(try RPWorkspaceExchangeCodec.validatePackage(mutated)) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidPayloadHash)
    }

    let data = try fixtureData("portable-workspace-v3")
    for mutation in 0..<7 {
      var root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
      var manifest = try XCTUnwrap(root["manifest"] as? [String: Any])
      var payload = try XCTUnwrap(root["payload"] as? [String: Any])
      var drafts = try XCTUnwrap(payload["drafts"] as? [[String: Any]])
      switch mutation {
      case 0: drafts[0]["unknownKey"] = "nope"
      case 1: drafts[0]["customFrontMatterPresetFields"] = ["toc": NSNull()]
      case 2: drafts[0]["date"] = "2026-09-23T00:00:00.000Z"
      case 3: drafts[0].removeValue(forKey: "sourceDraft")
      case 4: manifest["version"] = true
      case 5: manifest["version"] = false
      default: manifest["createdAt"] = "2026-09-23 04:00:00Z"
      }
      payload["drafts"] = drafts
      root["manifest"] = manifest
      root["payload"] = payload
      let bytes = try JSONSerialization.data(withJSONObject: root)
      XCTAssertThrowsError(try RPWorkspaceExchangeCodec.decode(bytes), "mutation \(mutation)")
    }

    XCTAssertThrowsError(
      try RPWorkspaceExchangeCodec.encode(.init(profiles: [], drafts: [makeDraft(date: .distantPast)]))
    ) { error in
      XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .invalidFormat)
    }
  }

  func testPresetValidatorAcceptsPortableLiteralsAndRejectsUnsafeInputs() throws {
    try RPWorkspaceExchangePresetValidator.validatePreset([
      "toc": "true",
      "layout": "post",
      "count": "42",
      "ratio": "-3.5e2",
      "weights": "[1, 2, \"三\"]",
      "empty_list": "[]",
      "quoted": "'it''s ok'",
      "custom_label": "\"非 ASCII 元数据\"",
    ])

    let invalidPresets: [[String: String]] = [
      ["draft_flag": "false"],
      ["toc": "true", "TOC": "false"],
      ["bad key": "true"],
      ["note": "line1\nline2"],
      ["note": "   "],
      ["note": "null"],
      ["note": "yes"],
      ["note": "value # inline"],
      ["note": "key: value"],
      ["nested": "[[1]]"],
      ["quoted": "'broken'quote'"],
    ]
    for fields in invalidPresets {
      XCTAssertThrowsError(try RPWorkspaceExchangePresetValidator.validatePreset(fields)) { error in
        XCTAssertEqual(error as? RPWorkspaceExchangeCodecError, .unsafeFrontMatter)
      }
    }
  }

  func testSafeRelativePublishPathAndCancellation() async throws {
    XCTAssertTrue(RPWorkspaceExchangeCodec.isSafeRelativePublishPath("images/2026/cover.png"))
    for bad in ["", "/abs.png", "a/../b.png", "a/./b.png", "a//b.png", "a\\b.png", "a\nb.png"] {
      XCTAssertFalse(RPWorkspaceExchangeCodec.isSafeRelativePublishPath(bad), bad)
    }

    let v1Data = try fixtureData("portable-workspace-v1")
    let task = Task { () throws -> RPWorkspaceExchangePackage in
      try await Task.sleep(nanoseconds: 10_000_000)
      return try RPWorkspaceExchangeCodec.decode(v1Data)
    }
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("Expected cancellation")
    } catch is CancellationError {}
  }
}
