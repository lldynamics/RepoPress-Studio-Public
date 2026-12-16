import Foundation
@testable import RepoPressAppleSupport
import XCTest

final class RPWorkspaceExchangeComparisonCoreTests: XCTestCase {
  private func makeAttachment(
    id: UUID = UUID(),
    path: String,
    role: String = "inline",
    sha256: String = String(repeating: "a", count: 64),
    altText: String? = nil,
    caption: String? = nil
  ) -> RPWorkspaceExchangeAttachment {
    RPWorkspaceExchangeAttachment(
      id: id,
      originalFilename: URL(fileURLWithPath: path).lastPathComponent,
      mimeType: "image/png",
      relativePublishPath: path,
      role: role,
      altText: altText,
      caption: caption,
      bytes: Data([1, 2, 3]),
      sha256: sha256
    )
  }

  private func makeDraft(
    id: UUID = UUID(),
    date: Date = Date(timeIntervalSince1970: 1_730_000_000),
    attachments: [RPWorkspaceExchangeAttachment] = [],
    coverAttachmentID: UUID? = nil
  ) -> RPWorkspaceExchangeDraft {
    RPWorkspaceExchangeDraft(
      id: id,
      scope: "general",
      sourceProfileID: nil,
      title: "Title",
      date: date,
      slug: "slug",
      tags: ["swift"],
      categories: ["notes"],
      authors: ["Author"],
      visibility: "public",
      summary: "Summary",
      bodyMarkdown: "Body",
      sourceDraft: true,
      origin: RPWorkspaceExchangeOrigin(platform: "ios", draftID: id),
      frontMatter: RPWorkspaceExchangeFrontMatter(syntax: "yaml", rawBlock: "---\ntitle: \"Title\"\n---", sourceSiteKind: "zola"),
      customFrontMatterPresetFields: ["toc": "true"],
      targetWordCount: 1_000,
      editingActivity: nil,
      coverAttachmentID: coverAttachmentID,
      createdAt: date,
      updatedAt: date,
      attachments: attachments
    )
  }

  func testRepositoryIdentityNormalizesOwnerAndRepoButKeepsBranchCaseSensitive() {
    let base = RPWorkspaceExchangeProfile(
      id: UUID(), name: "Site", siteKind: "zola",
      repoOwner: "  Org/Sub ", repoName: " MySite ", branch: "Main"
    )
    let same = RPWorkspaceExchangeProfile(
      id: UUID(), name: "Renamed", siteKind: "zola",
      repoOwner: "org/sub", repoName: "mysite", branch: "Main"
    )
    let differentBranchCase = RPWorkspaceExchangeProfile(
      id: UUID(), name: "Site", siteKind: "zola",
      repoOwner: "org/sub", repoName: "mysite", branch: "main"
    )
    let collisionA = RPWorkspaceExchangeProfile(
      id: UUID(), name: "Site", siteKind: "zola",
      repoOwner: "a/b", repoName: "c", branch: "main"
    )
    let collisionB = RPWorkspaceExchangeProfile(
      id: UUID(), name: "Site", siteKind: "zola",
      repoOwner: "a", repoName: "b/c", branch: "main"
    )
    let missingOwner = RPWorkspaceExchangeProfile(
      id: UUID(), name: "Local", siteKind: "zola",
      repoOwner: " ", repoName: "repo", branch: "main"
    )

    XCTAssertNotNil(RPWorkspaceExchangeComparisonCore.repositoryIdentity(base))
    XCTAssertEqual(
      RPWorkspaceExchangeComparisonCore.repositoryIdentity(base),
      RPWorkspaceExchangeComparisonCore.repositoryIdentity(same)
    )
    XCTAssertNotEqual(
      RPWorkspaceExchangeComparisonCore.repositoryIdentity(base),
      RPWorkspaceExchangeComparisonCore.repositoryIdentity(differentBranchCase)
    )
    XCTAssertNotEqual(
      RPWorkspaceExchangeComparisonCore.repositoryIdentity(collisionA),
      RPWorkspaceExchangeComparisonCore.repositoryIdentity(collisionB)
    )
    XCTAssertNil(RPWorkspaceExchangeComparisonCore.repositoryIdentity(missingOwner))
  }

  func testContentDigestNormalizesIDsOrderingEmptyPresetsAndRetainsCoverBinding() throws {
    let firstA = makeAttachment(path: "images/a.png", role: "cover", altText: nil, caption: "")
    let firstB = makeAttachment(path: "images/b.png", role: "inline", altText: "", caption: nil)
    let base = makeDraft(
      date: Date(timeIntervalSince1970: 1_730_000_000.125),
      attachments: [firstA, firstB],
      coverAttachmentID: firstA.id
    )

    let secondA = makeAttachment(path: "images/a.png", role: "cover", altText: "", caption: nil)
    let secondB = makeAttachment(path: "images/b.png", role: "inline", altText: nil, caption: "")
    var reordered = makeDraft(
      date: Date(timeIntervalSince1970: 1_730_000_000.900),
      attachments: [secondB, secondA],
      coverAttachmentID: secondA.id
    )
    reordered.createdAt = Date(timeIntervalSince1970: 1_750_000_000)
    reordered.updatedAt = Date(timeIntervalSince1970: 1_760_000_000)

    XCTAssertEqual(
      try RPWorkspaceExchangeComparisonCore.contentDigest(base),
      try RPWorkspaceExchangeComparisonCore.contentDigest(reordered)
    )
    XCTAssertEqual(RPWorkspaceExchangeComparisonCore.changedFields(incoming: base, local: reordered), [])

    // Empty preset dictionary matches nil.
    var emptyPreset = base
    emptyPreset.customFrontMatterPresetFields = [:]
    var nilPreset = base
    nilPreset.customFrontMatterPresetFields = nil
    XCTAssertEqual(
      try RPWorkspaceExchangeComparisonCore.contentDigest(emptyPreset),
      try RPWorkspaceExchangeComparisonCore.contentDigest(nilPreset)
    )
    XCTAssertEqual(RPWorkspaceExchangeComparisonCore.changedFields(incoming: emptyPreset, local: nilPreset), [])

    // Swapping cover attachment to the other attachment changes digest and reports .attachments.
    var swappedCover = reordered
    swappedCover.coverAttachmentID = secondB.id
    XCTAssertNotEqual(
      try RPWorkspaceExchangeComparisonCore.contentDigest(base),
      try RPWorkspaceExchangeComparisonCore.contentDigest(swappedCover)
    )
    XCTAssertEqual(
      RPWorkspaceExchangeComparisonCore.changedFields(incoming: swappedCover, local: base),
      [.attachments]
    )
  }

  func testChangedFieldsCoversEveryDigestContributingField() throws {
    let att1 = makeAttachment(path: "images/a.png", role: "cover")
    let baseline = makeDraft(attachments: [att1], coverAttachmentID: att1.id)
    let event = PortableEditingActivityRecord(
      id: UUID().uuidString.lowercased(),
      kind: "event",
      metric: "swift-character-v1",
      platform: "ios",
      originDraftID: baseline.id,
      originProfileID: UUID(),
      deviceID: UUID(),
      dayKey: "2026-09-23",
      timeZoneID: "UTC",
      occurredAtSeconds: 1_790_121_600,
      wasPrivate: false,
      inserted: 5,
      deleted: 1,
      beforeDigest: String(repeating: "a", count: 64),
      afterDigest: String(repeating: "b", count: 64)
    )

    let mutations: [(RPWorkspaceExchangeChangedField, (inout RPWorkspaceExchangeDraft) -> Void)] = [
      (.title, { $0.title = "Updated" }),
      (.date, { $0.date = Date(timeIntervalSince1970: 1_740_000_000) }),
      (.slug, { $0.slug = "updated-slug" }),
      (.tags, { $0.tags = ["changed"] }),
      (.categories, { $0.categories = ["changed"] }),
      (.authors, { $0.authors = ["Changed"] }),
      (.visibility, { $0.visibility = "private" }),
      (.summary, { $0.summary = "Changed" }),
      (.bodyMarkdown, { $0.bodyMarkdown = "Changed body" }),
      (.scope, { $0.scope = "site" }),
      (.sourceDraft, { $0.sourceDraft = false }),
      (.frontMatter, { $0.frontMatter = nil }),
      (.customFrontMatterPresetFields, { $0.customFrontMatterPresetFields = ["toc": "false"] }),
      (.targetWordCount, { $0.targetWordCount = 2_000 }),
      (.editingActivity, { $0.editingActivity = PortableEditingActivityBundle(records: [event]) }),
      (.attachments, { $0.attachments[0].mimeType = "image/jpeg" }),
    ]

    var allChanged = baseline
    for (_, mutate) in mutations { mutate(&allChanged) }
    XCTAssertEqual(
      RPWorkspaceExchangeComparisonCore.changedFields(incoming: allChanged, local: baseline),
      RPWorkspaceExchangeChangedField.allCases
    )

    for (expectedField, mutate) in mutations {
      var modified = baseline
      mutate(&modified)
      XCTAssertNotEqual(
        try RPWorkspaceExchangeComparisonCore.contentDigest(modified),
        try RPWorkspaceExchangeComparisonCore.contentDigest(baseline),
        "Expected digest change for \(expectedField.rawValue)"
      )
      XCTAssertEqual(
        RPWorkspaceExchangeComparisonCore.changedFields(incoming: modified, local: baseline),
        [expectedField],
        "Expected exact changedField for \(expectedField.rawValue)"
      )
    }
  }
}
