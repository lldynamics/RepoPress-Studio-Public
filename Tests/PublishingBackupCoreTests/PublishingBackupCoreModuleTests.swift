import CryptoKit
import Foundation
import PublishingBackupCore
import XCTest

final class PublishingBackupCoreModuleTests: XCTestCase {
  func testRestoreFilesystemRejectsExcessiveTraversalWithoutDeletingContents() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let recoveryTree = root.appendingPathComponent("recovery")
    let deepestDirectory = (0..<66).reduce(recoveryTree) { path, _ in
      path.appendingPathComponent("level", isDirectory: true)
    }
    try FileManager.default.createDirectory(at: deepestDirectory, withIntermediateDirectories: true)
    let retainedFile = deepestDirectory.appendingPathComponent("draft.md")
    let contents = Data("Retain this draft".utf8)
    try contents.write(to: retainedFile)
    let fileSystem = try WorkspaceRestoreFileSystem(rootURL: root)

    XCTAssertThrowsError(try fileSystem.kind(at: retainedFile)) {
      XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadInvalidFileName)
    }
    XCTAssertThrowsError(
      try fileSystem.validate(recoveryTree, expecting: .directory, recursive: true)
    ) {
      XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadCorruptFile)
    }
    XCTAssertThrowsError(try fileSystem.remove(recoveryTree)) {
      XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadCorruptFile)
    }
    XCTAssertEqual(try Data(contentsOf: retainedFile), contents)
  }

  func testRestoreFilesystemRejectsHardlinkedDraftWithoutEditingEitherCopy() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("draft.md")
    let link = root.appendingPathComponent("copy.md")
    let contents = Data("Keep this draft intact".utf8)
    try contents.write(to: original)
    try FileManager.default.linkItem(at: original, to: link)
    let fileSystem = try WorkspaceRestoreFileSystem(rootURL: root)

    XCTAssertThrowsError(try fileSystem.validate(link, expecting: .file)) {
      XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadCorruptFile)
    }
    XCTAssertEqual(try Data(contentsOf: original), contents)
    XCTAssertEqual(try Data(contentsOf: link), contents)
  }

  func testSafeRelativePublishPathRejectsTraversalAbsoluteAndControlCharacters() {
    XCTAssertTrue(WorkspaceExchangeCodec.isSafeRelativePublishPath("images/2026/cover.png"))
    XCTAssertTrue(WorkspaceExchangeCodec.isSafeRelativePublishPath("assets/diagram.svg"))

    XCTAssertFalse(WorkspaceExchangeCodec.isSafeRelativePublishPath(""))
    XCTAssertFalse(WorkspaceExchangeCodec.isSafeRelativePublishPath("/images/cover.png"))
    XCTAssertFalse(WorkspaceExchangeCodec.isSafeRelativePublishPath("../secret.png"))
    XCTAssertFalse(WorkspaceExchangeCodec.isSafeRelativePublishPath("images/../secret.png"))
    XCTAssertFalse(WorkspaceExchangeCodec.isSafeRelativePublishPath("images/./cover.png"))
    XCTAssertFalse(WorkspaceExchangeCodec.isSafeRelativePublishPath("images//cover.png"))
    XCTAssertFalse(WorkspaceExchangeCodec.isSafeRelativePublishPath("images\\cover.png"))
    XCTAssertFalse(WorkspaceExchangeCodec.isSafeRelativePublishPath("images/bad\nname.png"))
  }

  func testVersionOneEncodeDecodeRoundTripAndItemCounts() throws {
    let profile = makeProfile()
    let attachmentBytes = Data("svg-content".utf8)
    let attachment = WorkspaceExchangeAttachment(
      id: UUID(),
      originalFilename: "hero.svg",
      mimeType: "image/svg+xml",
      relativePublishPath: "images/hero.svg",
      role: "cover",
      altText: "Hero diagram",
      caption: "Architecture overview",
      bytes: attachmentBytes,
      sha256: sha256Hex(attachmentBytes)
    )
    let timestamp = Date(timeIntervalSince1970: 1_730_000_000)
    let draft = WorkspaceExchangeDraft(
      id: UUID(),
      scope: "site",
      sourceProfileID: profile.id,
      title: "Leaf Backup Test",
      date: timestamp,
      slug: "leaf-backup-test",
      tags: ["swift", "architecture"],
      categories: ["engineering"],
      authors: ["RepoPress"],
      visibility: "public",
      summary: "Verifies bounded exchange round-trip.",
      bodyMarkdown: "# Leaf Backup Test\n",
      targetWordCount: 1_200,
      coverAttachmentID: attachment.id,
      createdAt: timestamp,
      updatedAt: timestamp,
      attachments: [attachment]
    )
    let payload = WorkspaceExchangePayload(profiles: [profile], drafts: [draft])
    XCTAssertEqual(
      WorkspaceExchangeCodec.itemCounts(for: payload),
      WorkspaceExchangeItemCounts(profiles: 1, drafts: 1, attachments: 1)
    )

    let encoded = try WorkspaceExchangeCodec.encode(payload, createdAt: timestamp, version: 1)
    let decoded = try WorkspaceExchangeCodec.decode(encoded)

    XCTAssertEqual(decoded.manifest.version, 1)
    XCTAssertEqual(decoded.manifest.itemCounts, WorkspaceExchangeCodec.itemCounts(for: payload))
    XCTAssertEqual(decoded.payload, payload)
  }

  func testTamperedAttachmentDigestAndUnsupportedVersionAreRejected() throws {
    let profile = makeProfile()
    let timestamp = Date(timeIntervalSince1970: 1_730_000_100)
    let badAttachment = WorkspaceExchangeAttachment(
      id: UUID(),
      originalFilename: "tampered.png",
      mimeType: "image/png",
      relativePublishPath: "images/tampered.png",
      role: "inline",
      bytes: Data([0x89, 0x50, 0x4E, 0x47]),
      sha256: String(repeating: "0", count: 64)
    )
    let draft = WorkspaceExchangeDraft(
      id: UUID(),
      scope: "site",
      sourceProfileID: profile.id,
      title: "Tampered",
      date: timestamp,
      slug: "tampered",
      tags: [],
      categories: [],
      authors: [],
      visibility: "public",
      summary: "",
      bodyMarkdown: "Body",
      createdAt: timestamp,
      updatedAt: timestamp,
      attachments: [badAttachment]
    )
    let payload = WorkspaceExchangePayload(profiles: [profile], drafts: [draft])

    XCTAssertThrowsError(
      try WorkspaceExchangeCodec.encode(payload, createdAt: timestamp)
    ) { error in
      XCTAssertEqual(
        error as? WorkspaceExchangeError,
        .invalidAttachmentHash("tampered.png")
      )
    }

    let validPayload = WorkspaceExchangePayload(profiles: [profile], drafts: [])
    XCTAssertThrowsError(
      try WorkspaceExchangeCodec.encode(validPayload, createdAt: timestamp, version: 99)
    ) { error in
      XCTAssertEqual(error as? WorkspaceExchangeError, .unsupportedVersion(99))
    }
  }

  func testScopeAndProfileReferenceInvariantsAreEnforced() {
    let timestamp = Date(timeIntervalSince1970: 1_730_000_200)
    let siteDraftWithoutProfile = WorkspaceExchangeDraft(
      id: UUID(),
      scope: "site",
      sourceProfileID: nil,
      title: "Missing Profile",
      date: timestamp,
      slug: "missing-profile",
      tags: [],
      categories: [],
      authors: [],
      visibility: "public",
      summary: "",
      bodyMarkdown: "Body",
      createdAt: timestamp,
      updatedAt: timestamp,
      attachments: []
    )
    XCTAssertThrowsError(
      try WorkspaceExchangeCodec.encode(
        WorkspaceExchangePayload(profiles: [], drafts: [siteDraftWithoutProfile]),
        createdAt: timestamp
      )
    )

    let generalDraftWithProfile = WorkspaceExchangeDraft(
      id: UUID(),
      scope: "general",
      sourceProfileID: UUID(),
      title: "Unexpected Profile",
      date: timestamp,
      slug: "unexpected-profile",
      tags: [],
      categories: [],
      authors: [],
      visibility: "private",
      summary: "",
      bodyMarkdown: "Body",
      createdAt: timestamp,
      updatedAt: timestamp,
      attachments: []
    )
    XCTAssertThrowsError(
      try WorkspaceExchangeCodec.encode(
        WorkspaceExchangePayload(profiles: [], drafts: [generalDraftWithProfile]),
        createdAt: timestamp
      )
    )
  }

  func testVersionTwoPreservesOriginAndFrontMatterMetadata() throws {
    let timestamp = Date(timeIntervalSince1970: 1_730_000_300)
    let origin = WorkspaceExchangeOrigin(platform: "macos", draftID: UUID())
    let frontMatter = WorkspaceExchangeFrontMatter(
      syntax: "yaml",
      rawBlock: "---\ntitle: Leaf\n---",
      sourceSiteKind: "hugo"
    )
    let draft = WorkspaceExchangeDraft(
      id: UUID(),
      scope: "general",
      title: "Version Two",
      date: timestamp,
      slug: "version-two",
      tags: ["portable"],
      categories: [],
      authors: [],
      visibility: "public",
      summary: "",
      bodyMarkdown: "Portable content",
      sourceDraft: false,
      origin: origin,
      frontMatter: frontMatter,
      customFrontMatterPresetFields: ["layout": "post"],
      createdAt: timestamp,
      updatedAt: timestamp,
      attachments: []
    )
    let payload = WorkspaceExchangePayload(profiles: [], drafts: [draft])

    XCTAssertThrowsError(
      try WorkspaceExchangeCodec.encode(payload, createdAt: timestamp, version: 1)
    )

    let encoded = try WorkspaceExchangeCodec.encode(payload, createdAt: timestamp, version: 2)
    let decoded = try WorkspaceExchangeCodec.decode(encoded)
    XCTAssertEqual(decoded.manifest.version, 2)
    XCTAssertEqual(decoded.payload.drafts.first?.origin, origin)
    XCTAssertEqual(decoded.payload.drafts.first?.frontMatter, frontMatter)
    XCTAssertEqual(
      decoded.payload.drafts.first?.customFrontMatterPresetFields,
      ["layout": "post"]
    )
  }

  private func makeProfile() -> WorkspaceExchangeProfile {
    WorkspaceExchangeProfile(
      id: UUID(),
      name: "Engineering Blog",
      siteKind: "astro",
      repoOwner: "repopress",
      repoName: "site",
      branch: "main"
    )
  }

  private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
