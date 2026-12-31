import CryptoKit
import Foundation
import PublishingBackupCore
import PublishingDomainContracts
import PublishingKnowledgeCore
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class WorkspaceExchangeMetadataRoundTripTests: XCTestCase {
  func testAttachmentMetadataSurvivesImportPersistenceAndExport() async throws {
    let samples: [(String?, String?)] = [
      ("  中文替代文字 👩🏽‍💻 e\u{301}  ", "第一行\n第二行：图片说明 🏝️"),
      (nil, nil),
      ("", ""),
    ]

    for (altText, caption) in samples {
      var payload = try WorkspaceExchangeCodec.decode(WorkspaceExchangeImportFixture.data()).payload
      payload.drafts[0].attachments[0].altText = altText
      payload.drafts[0].attachments[0].caption = caption
      let sourceDraft = try XCTUnwrap(payload.drafts.first)
      let sourceAttachment = try XCTUnwrap(sourceDraft.attachments.first)
      let sourceProfileID = try XCTUnwrap(payload.profiles.first?.id)
      let data = try WorkspaceExchangeCodec.encode(payload)

      let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
        prefix: "ExchangeMetadataRoundTrip")
      defer { try? FileManager.default.removeItem(at: rootURL) }
      let persistenceURL = rootURL.appendingPathComponent("workbench.json")
      let knowledgeURL = rootURL.appendingPathComponent("KnowledgeLibrary")
      let attachmentRoot = rootURL.appendingPathComponent("ManagedAttachments", isDirectory: true)

      do {
        let store = WorkbenchStore(
          persistence: WorkbenchPersistence(fileURL: persistenceURL),
          knowledgeLibraryService: KnowledgeLibraryService(rootURL: knowledgeURL),
          managedAttachmentFileStore: ManagedAttachmentFileStore(rootDirectoryURL: attachmentRoot),
          keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
          deploymentTokenStore: .inMemoryDeployment()
        )
        let preview = try await store.previewWorkspaceExchange(data: data)
        let imported = try await store.importWorkspaceExchange(
          preview, profileMappings: [sourceProfileID: .importAsNewProfile])
        XCTAssertEqual(imported, 1)
      }

      let reopened = WorkbenchStore(
        persistence: WorkbenchPersistence(fileURL: persistenceURL),
        knowledgeLibraryService: KnowledgeLibraryService(rootURL: knowledgeURL),
        managedAttachmentFileStore: ManagedAttachmentFileStore(rootDirectoryURL: attachmentRoot),
        keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
        deploymentTokenStore: .inMemoryDeployment()
      )
      let restored = try XCTUnwrap(reopened.drafts.first { $0.title == sourceDraft.title })
      let restoredAttachment = try XCTUnwrap(restored.attachments.first)
      XCTAssertEqual(Array(restoredAttachment.altText.utf8), Array((altText ?? "").utf8))
      XCTAssertEqual(Array(restoredAttachment.caption.utf8), Array((caption ?? "").utf8))

      let exported = try await reopened.makeWorkspaceExchangeData()
      let exportedPackage = try WorkspaceExchangeCodec.decode(exported)
      let exportedDraft = try XCTUnwrap(
        exportedPackage.payload.drafts.first { $0.id == restored.id })
      let exportedAttachment = try XCTUnwrap(exportedDraft.attachments.first)
      // Native models use empty strings for absent optional exchange metadata.
      XCTAssertEqual(Array((exportedAttachment.altText ?? "").utf8), Array((altText ?? "").utf8))
      XCTAssertEqual(Array((exportedAttachment.caption ?? "").utf8), Array((caption ?? "").utf8))
      XCTAssertEqual(exportedAttachment.bytes, sourceAttachment.bytes)
      XCTAssertEqual(exportedAttachment.sha256, sourceAttachment.sha256)
      XCTAssertEqual(exportedAttachment.relativePublishPath, sourceAttachment.relativePublishPath)
      XCTAssertEqual(exportedDraft.bodyMarkdown, sourceDraft.bodyMarkdown)
      XCTAssertEqual(exportedDraft.coverAttachmentID, exportedAttachment.id)
      XCTAssertNotEqual(restored.id, sourceDraft.id)
      XCTAssertNotEqual(exportedAttachment.id, sourceAttachment.id)
    }
  }
}

final class WorkspaceExchangeFrontMatterSafetyTests: XCTestCase {
  func testExportRequiresExplicitConsentForPresetOrImportedFrontMatter() throws {
    var profile = SiteProfile.defaultProfile
    profile.frontMatterStyle = .yaml
    let original = ArticleDraft.empty(profile: profile)
    let root = FileManager.default.temporaryDirectory

    var presetDraft = original
    presetDraft.customFrontMatterPresetFields = ["toc": "true"]
    let source = "---\ntitle: \"原文\"\ndate: \"2026-01-01\"\ndraft: true\ncustom: true\n---"
    let parsed = MarkdownFrontMatterEditingService().applying(
      source, to: original, profile: profile)
    XCTAssertNil(parsed.issue)
    let importedDraft = parsed.draft
    XCTAssertNotNil(importedDraft.importedFrontMatter)

    for draft in [presetDraft, importedDraft] {
      XCTAssertThrowsError(
        try WorkspaceExchangeTransferService.makeData(
          profiles: [profile], drafts: [draft], attachmentRootURL: root, formatVersion: 1)
      ) { error in
        XCTAssertEqual(
          error as? WorkspaceExchangeExportSafetyError,
          .frontMatterOmissionRequiresConfirmation)
      }

      let data = try WorkspaceExchangeTransferService.makeData(
        profiles: [profile], drafts: [draft], attachmentRootURL: root,
        allowOmittingFrontMatter: true, formatVersion: 1)
      let package = try WorkspaceExchangeCodec.decode(data)
      XCTAssertEqual(package.payload.drafts.first?.id, draft.id)
      XCTAssertEqual(package.payload.drafts.first?.bodyMarkdown, draft.bodyMarkdown)
    }

    XCTAssertNoThrow(
      try WorkspaceExchangeTransferService.makeData(
        profiles: [profile], drafts: [original], attachmentRootURL: root))
    XCTAssertEqual(presetDraft.customFrontMatterPresetFields, ["toc": "true"])
    XCTAssertNotNil(importedDraft.importedFrontMatter)
  }
}

final class WorkspaceExchangeComparisonTests: XCTestCase {
  private func wire(
    origin: WorkspaceExchangeOrigin? = nil, sourceDraft: Bool? = true,
    attachment: WorkspaceExchangeAttachment? = nil, coverID: UUID? = nil
  ) -> WorkspaceExchangeDraft {
    WorkspaceExchangeDraft(
      id: UUID(), scope: "general", title: "草稿", date: Date(timeIntervalSince1970: 0),
      slug: "same", tags: [], categories: [], authors: [], visibility: "public",
      summary: "", bodyMarkdown: "原始正文", sourceDraft: sourceDraft, origin: origin,
      coverAttachmentID: coverID, createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 0), attachments: attachment.map { [$0] } ?? [])
  }

  func testDigestIgnoresIDsButRetainsRoleAndCoverPresence() throws {
    let attachment = WorkspaceExchangeAttachment(
      id: UUID(), originalFilename: "a.png", mimeType: "image/png",
      relativePublishPath: "images/a.png", role: "cover", bytes: Data(), sha256: "digest")
    let original = wire(attachment: attachment, coverID: attachment.id)
    var remapped = original
    remapped.id = UUID()
    remapped.attachments[0].id = UUID()
    remapped.coverAttachmentID = remapped.attachments[0].id
    remapped.createdAt = Date()
    remapped.updatedAt = Date()
    XCTAssertEqual(
      try WorkspaceExchangeComparisonService.contentDigest(original),
      try WorkspaceExchangeComparisonService.contentDigest(remapped))
    remapped.coverAttachmentID = nil
    XCTAssertNotEqual(
      try WorkspaceExchangeComparisonService.contentDigest(original),
      try WorkspaceExchangeComparisonService.contentDigest(remapped))
    var inline = remapped
    inline.attachments[0].role = "inline"
    XCTAssertNotEqual(
      try WorkspaceExchangeComparisonService.contentDigest(inline),
      try WorkspaceExchangeComparisonService.contentDigest(remapped))
  }

  func testOnlyUniqueReliableOriginCanProveIdenticalAndDuplicatesStayUnknown() throws {
    let profile = SiteProfile.defaultProfile
    let local = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "草稿",
      date: Date(timeIntervalSince1970: 0), slug: "same", bodyMarkdown: "原始正文")
    let data = try WorkspaceExchangeTransferService.makeData(
      profiles: [profile], drafts: [local],
      attachmentRootURL: FileManager.default.temporaryDirectory)
    let package = try WorkspaceExchangeCodec.decode(data)
    let rows = try WorkspaceExchangeComparisonService.rows(
      package: package, existingProfiles: [profile], existingDrafts: [local],
      attachmentRootURL: FileManager.default.temporaryDirectory)
    XCTAssertEqual(rows.first?.match, .sameOriginIdentical)
    XCTAssertNotNil(rows.first?.localEvidenceSHA256)
    var changed = local
    changed.bodyMarkdown = "修改后的正文"
    let different = try WorkspaceExchangeComparisonService.rows(
      package: package, existingProfiles: [profile], existingDrafts: [changed],
      attachmentRootURL: FileManager.default.temporaryDirectory)
    XCTAssertEqual(different.first?.match, .sameOriginDifferent)
    XCTAssertTrue(different.first?.changedFields.contains("正文") == true)
    XCTAssertNotEqual(rows.first?.localEvidenceSHA256, different.first?.localEvidenceSHA256)
    var copy = local
    copy.id = UUID()
    copy.workspaceExchangeMetadata = WorkspaceExchangeMetadata(
      origin: package.payload.drafts.first?.origin)
    let ambiguous = try WorkspaceExchangeComparisonService.rows(
      package: package, existingProfiles: [profile], existingDrafts: [local, copy],
      attachmentRootURL: FileManager.default.temporaryDirectory)
    XCTAssertEqual(ambiguous.first?.match, .unknown)
    XCTAssertNil(ambiguous.first?.localEvidenceSHA256)
    var legacy = package
    legacy.manifest.version = 1
    legacy.payload.drafts[0].origin = nil
    legacy.payload.drafts[0].sourceDraft = nil
    let possible = try WorkspaceExchangeComparisonService.rows(
      package: legacy, existingProfiles: [profile], existingDrafts: [local],
      attachmentRootURL: FileManager.default.temporaryDirectory)
    XCTAssertEqual(possible.first?.match, .possible)
  }

  func testMissingActualAttachmentNeverProvesIdentical() throws {
    let profile = SiteProfile.defaultProfile
    var local = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "草稿",
      date: Date(timeIntervalSince1970: 0), slug: "same", bodyMarkdown: "原始正文")
    local.attachments = [
      DraftAttachment(
        originalFilename: "missing.png", relativePublishPath: "images/a.png", repositoryPath: "",
        sourceFilePath: "/missing/attachment.png")
    ]
    let payload = WorkspaceExchangePayload(
      profiles: [],
      drafts: [
        wire(
          origin: WorkspaceExchangeOrigin(platform: "macos", draftID: local.id))
      ])
    let package = try WorkspaceExchangeCodec.decode(
      WorkspaceExchangeCodec.encode(payload, version: 2))
    let rows = try WorkspaceExchangeComparisonService.rows(
      package: package, existingProfiles: [profile], existingDrafts: [local],
      attachmentRootURL: FileManager.default.temporaryDirectory)
    XCTAssertEqual(rows.first?.match, .unknown)
    XCTAssertNil(rows.first?.localEvidenceSHA256)
  }
  func testMaskedIncomingOrLocalPrivateContentNeverProducesDifferencesOrSkipEvidence() throws {
    let profile = SiteProfile.defaultProfile
    let local = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "私密标题", slug: "private",
      visibility: .private, bodyMarkdown: "不能泄露的正文")
    let package = try WorkspaceExchangeCodec.decode(
      WorkspaceExchangeTransferService.makeData(
        profiles: [profile], drafts: [local],
        attachmentRootURL: FileManager.default.temporaryDirectory))
    for incomingIsPrivate in [true, false] {
      var source = package
      source.payload.drafts[0].visibility = incomingIsPrivate ? "private" : "public"
      let rows = try WorkspaceExchangeComparisonService.rows(
        package: source, existingProfiles: [profile], existingDrafts: [local],
        attachmentRootURL: FileManager.default.temporaryDirectory, masksPrivateContent: true)
      let row = try XCTUnwrap(rows.first)
      XCTAssertEqual(row.match, .unknown)
      XCTAssertTrue(row.containsPrivateContent)
      XCTAssertEqual(row.title, local.title)  // Existing privacy policy keeps titles visible.
      XCTAssertNil(row.localBody)
      XCTAssertNil(row.incomingBody)
      XCTAssertNil(row.localFrontMatter)
      XCTAssertNil(row.incomingFrontMatter)
      XCTAssertNil(row.localEvidenceSHA256)
      XCTAssertTrue(row.changedFields.isEmpty)
    }
    var publicLocal = local
    publicLocal.visibility = .public
    let incomingMasked = try WorkspaceExchangeComparisonService.rows(
      package: package, existingProfiles: [profile], existingDrafts: [publicLocal],
      attachmentRootURL: FileManager.default.temporaryDirectory, masksPrivateContent: true)
    XCTAssertEqual(incomingMasked.first?.match, .unknown)
    XCTAssertNil(incomingMasked.first?.localEvidenceSHA256)
    let revealed = try WorkspaceExchangeComparisonService.rows(
      package: package, existingProfiles: [profile], existingDrafts: [local],
      attachmentRootURL: FileManager.default.temporaryDirectory, masksPrivateContent: false)
    XCTAssertEqual(revealed.first?.match, .sameOriginIdentical)
    XCTAssertEqual(revealed.first?.localBody, local.bodyMarkdown)
  }

  func testDerivedWordCountDoesNotInvalidateVerifiedEvidence() throws {
    let profile = SiteProfile.defaultProfile
    let local = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "草稿",
      date: Date(timeIntervalSince1970: 0), slug: "same", bodyMarkdown: "原始正文")
    let data = try WorkspaceExchangeTransferService.makeData(
      profiles: [profile], drafts: [local],
      attachmentRootURL: FileManager.default.temporaryDirectory)
    let package = try WorkspaceExchangeCodec.decode(data)
    let before = try WorkspaceExchangeComparisonService.rows(
      package: package, existingProfiles: [profile], existingDrafts: [local],
      attachmentRootURL: FileManager.default.temporaryDirectory)
    var refreshed = local
    XCTAssertTrue(refreshed.storeWordCount(123, for: refreshed.bodyMarkdown))
    XCTAssertNotEqual(local, refreshed)
    let after = try WorkspaceExchangeComparisonService.rows(
      package: package, existingProfiles: [profile], existingDrafts: [refreshed],
      attachmentRootURL: FileManager.default.temporaryDirectory)
    XCTAssertEqual(before.first?.match, .sameOriginIdentical)
    XCTAssertEqual(after.first?.match, .sameOriginIdentical)
    XCTAssertEqual(before.first?.localEvidenceSHA256, after.first?.localEvidenceSHA256)
  }

  func testFailedCandidateReadsConsumeBudgetAndCancellationPropagates() throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "ExchangeReadBudget")
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("small.bin")
    try Data(repeating: 7, count: 8).write(to: file)
    let profile = SiteProfile.defaultProfile
    let attachment = DraftAttachment(
      originalFilename: "small.bin", relativePublishPath: "assets/small.bin", repositoryPath: "",
      byteSize: 8, sourceFilePath: file.path)
    var failing = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "失败候选", slug: "failed",
      attachments: [attachment])
    failing.attachments.append(
      DraftAttachment(
        originalFilename: "missing.bin", relativePublishPath: "assets/missing.bin",
        repositoryPath: "",
        sourceFilePath: root.appendingPathComponent("missing.bin").path))
    var charged = 0
    XCTAssertThrowsError(
      try WorkspaceExchangeTransferService.makeData(
        profiles: [profile], drafts: [failing], attachmentRootURL: root,
        attachmentReadByteLimit: 8, didReadAttachmentBytes: { charged += $0 }))
    XCTAssertEqual(charged, 8)
    let valid = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "可验证候选", slug: "valid",
      attachments: [attachment])
    XCTAssertThrowsError(
      try WorkspaceExchangeTransferService.makeData(
        profiles: [profile], drafts: [valid], attachmentRootURL: root,
        didReadAttachmentBytes: { _ in throw CancellationError() })
    ) { error in
      XCTAssertTrue(error is CancellationError)
    }
    let empty = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "无附件", slug: "empty")
    let validPackage = try WorkspaceExchangeCodec.decode(
      WorkspaceExchangeTransferService.makeData(
        profiles: [profile], drafts: [valid, empty], attachmentRootURL: root))
    let failedSource = wire(origin: WorkspaceExchangeOrigin(platform: "macos", draftID: failing.id))
    var repeated = failedSource
    repeated.id = UUID()
    let payload = WorkspaceExchangePayload(
      profiles: validPackage.payload.profiles,
      drafts: [failedSource, repeated] + validPackage.payload.drafts)
    let package = WorkspaceExchangePackage(manifest: validPackage.manifest, payload: payload)
    let rows = try WorkspaceExchangeComparisonService.rows(
      package: package, existingProfiles: [profile], existingDrafts: [failing, valid, empty],
      attachmentRootURL: root, maximumComparisonAttachmentBytes: 8)
    XCTAssertEqual(rows.map(\.match), [.unknown, .unknown, .unknown, .sameOriginIdentical])
  }
}

@MainActor
final class WorkspaceExchangeSkipSafetyTests: XCTestCase {
  func testEnablingPrivacyMaskAfterPreviewInvalidatesAnExplicitSkip() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "ExchangePrivacySkip")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("Knowledge")),
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("Attachments")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    store.createGeneralDraft()
    var local = try XCTUnwrap(store.drafts.first)
    local.visibility = .private
    local.bodyMarkdown = "私密正文"
    store.updateDraft(local)
    store.updatePrivacySettings(PrivacyProtectionSettings(masksPrivateContent: false))
    let data = try await store.makeWorkspaceExchangeData()
    let preview = try await store.previewWorkspaceExchange(data: data)
    XCTAssertNotNil(preview.comparisonRows.first(where: { $0.id == local.id })?.localEvidenceSHA256)
    store.updatePrivacySettings(PrivacyProtectionSettings(masksPrivateContent: true))
    let mappings = Dictionary(
      uniqueKeysWithValues: preview.package.payload.profiles.map {
        ($0.id, WorkspaceExchangeProfileMapping.importAsNewProfile)
      })
    do {
      _ = try await store.importWorkspaceExchange(
        preview, profileMappings: mappings, skippedDraftIDs: [local.id])
      XCTFail("Expected masked preview rejection")
    } catch WorkspaceExchangeError.previewChanged {
      XCTAssertTrue(store.privateContentDisplay(for: local).isMasked)
    }
  }

  func testChangingContentAfterPreviewInvalidatesAnExplicitSkip() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "ExchangeSkipSafety")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("Knowledge")),
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("Attachments")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    store.createGeneralDraft()
    let data = try await store.makeWorkspaceExchangeData()
    let preview = try await store.previewWorkspaceExchange(data: data)
    guard let source = preview.package.payload.drafts.first,
      let local = store.drafts.first(where: { $0.id == source.id })
    else { return XCTFail("Expected isolated fixture draft") }
    var changed = local
    changed.bodyMarkdown += "\n本机变化"
    store.updateDraft(changed)
    let mappings = Dictionary(
      uniqueKeysWithValues: preview.package.payload.profiles.map {
        ($0.id, WorkspaceExchangeProfileMapping.importAsNewProfile)
      })
    do {
      _ = try await store.importWorkspaceExchange(
        preview, profileMappings: mappings, skippedDraftIDs: [source.id])
      XCTFail("Expected stale preview rejection")
    } catch WorkspaceExchangeError.previewChanged {
      XCTAssertTrue(
        store.drafts.contains { $0.id == local.id && $0.bodyMarkdown == changed.bodyMarkdown })
    }
  }
}

final class WorkspaceExchangeV2Tests: XCTestCase {
  private func sample(draftFlag: Bool = true) throws -> (SiteProfile, ArticleDraft) {
    var profile = SiteProfile.defaultProfile
    profile.frontMatterStyle = .yaml
    profile.includeDraftFlagInFrontMatter = true
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    let date = try XCTUnwrap(formatter.date(from: "2026-01-01"))
    let original = ArticleDraft(
      siteProfileID: profile.id, title: "原文", date: date, slug: "source",
      draft: draftFlag, bodyMarkdown: "正文 👩🏽‍💻 e\u{301}")
    let block =
      "---\n# 保留注释\ntitle: \"原文\"\ndate: \"2026-01-01\"\nslug: \"source\"\ndraft: \(draftFlag)\ncustom: \"自定义 🏝️\"\n---"
    let result = MarkdownFrontMatterEditingService().applying(block, to: original, profile: profile)
    XCTAssertNil(result.issue)
    return (profile, result.draft)
  }

  private func export(_ draft: ArticleDraft, profile: SiteProfile) throws
    -> WorkspaceExchangePackage
  {
    try WorkspaceExchangeCodec.decode(
      WorkspaceExchangeTransferService.makeData(
        profiles: [profile], drafts: [draft],
        attachmentRootURL: FileManager.default.temporaryDirectory))
  }

  func testDefaultExportUsesV2AndMaterializesSourceEditsWithoutMutatingOriginal() throws {
    let (profile, original) = try sample()
    var edited = original
    edited.title = "新的标题"
    edited.customFrontMatterPresetFields = ["toc": "true"]
    edited.targetWordCount = 1234
    let package = try export(edited, profile: profile)
    let wire = try XCTUnwrap(package.payload.drafts.first)
    XCTAssertEqual(package.manifest.version, 2)
    XCTAssertEqual(wire.sourceDraft, true)
    XCTAssertEqual(wire.origin, WorkspaceExchangeOrigin(platform: "macos", draftID: edited.id))
    XCTAssertTrue(wire.frontMatter?.rawBlock.contains("新的标题") == true)
    XCTAssertTrue(wire.frontMatter?.rawBlock.contains("# 保留注释") == true)
    XCTAssertTrue(wire.frontMatter?.rawBlock.contains("自定义 🏝️") == true)
    XCTAssertEqual(wire.customFrontMatterPresetFields, ["toc": "true"])
    XCTAssertEqual(wire.targetWordCount, 1234)
    XCTAssertEqual(edited.importedFrontMatter, original.importedFrontMatter)
  }

  func testImportedPublishedSourceKeepsRawAndUsesSourceStateForLocalBaseline() throws {
    let (profile, original) = try sample(draftFlag: false)
    let package = try export(original, profile: profile)
    let source = try XCTUnwrap(package.payload.drafts.first)
    let imported = try WorkspaceExchangeFrontMatterAdapter.draft(
      from: source, profile: profile, scope: .site(profile.id), id: UUID())
    XCTAssertTrue(imported.draft)
    XCTAssertEqual(imported.status, .draft)
    XCTAssertEqual(imported.importedFrontMatter?.rawBlock, source.frontMatter?.rawBlock)
    let rendered = try XCTUnwrap(
      ArticleFrontMatterPreservation.rendered(draft: imported, profile: profile))
    XCTAssertTrue(rendered.contains("draft: true"))
    XCTAssertEqual(imported.workspaceExchangeMetadata?.origin, source.origin)
    let reexported = try export(imported, profile: profile)
    XCTAssertEqual(reexported.payload.drafts.first?.origin, source.origin)
    XCTAssertNotEqual(
      try WorkspaceExchangeComparisonService.contentDigest(source),
      try WorkspaceExchangeComparisonService.contentDigest(
        XCTUnwrap(reexported.payload.drafts.first)))
  }

  func testV2RejectsMissingStateWrongBoolUnknownNestedKeysAndV1Extension() throws {
    let (profile, draft) = try sample()
    let original = try WorkspaceExchangeTransferService.makeData(
      profiles: [profile], drafts: [draft],
      attachmentRootURL: FileManager.default.temporaryDirectory)
    for variant in 0...3 {
      var root = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
      var payload = try XCTUnwrap(root["payload"] as? [String: Any])
      var drafts = try XCTUnwrap(payload["drafts"] as? [[String: Any]])
      if variant == 0 { drafts[0].removeValue(forKey: "sourceDraft") }
      if variant == 1 { drafts[0]["sourceDraft"] = 1 }
      if variant == 2 {
        var origin = try XCTUnwrap(drafts[0]["origin"] as? [String: Any])
        origin["unexpected"] = "x"
        drafts[0]["origin"] = origin
      }
      if variant == 3 {
        var manifest = try XCTUnwrap(root["manifest"] as? [String: Any])
        manifest["version"] = 1
        root["manifest"] = manifest
      }
      payload["drafts"] = drafts
      root["payload"] = payload
      XCTAssertThrowsError(
        try WorkspaceExchangeCodec.decode(JSONSerialization.data(withJSONObject: root)))
    }
  }

  func testCannotRebaseUnprovenDateSourceKindCoverOrMissingGeneralProfile() throws {
    let (profile, draft) = try sample()
    let package = try export(draft, profile: profile)
    var source = try XCTUnwrap(package.payload.drafts.first)
    source.frontMatter?.sourceSiteKind = profile.siteKind == .zola ? "hugo" : "zola"
    XCTAssertThrowsError(
      try WorkspaceExchangeFrontMatterAdapter.draft(
        from: source, profile: profile, scope: .site(profile.id)))
    source = try XCTUnwrap(package.payload.drafts.first)
    let invalidDateBlock =
      source.frontMatter?.rawBlock.replacingOccurrences(
        of: "2026-01-01", with: "not-a-date") ?? ""
    source.frontMatter?.rawBlock = invalidDateBlock
    XCTAssertThrowsError(
      try WorkspaceExchangeFrontMatterAdapter.draft(
        from: source, profile: profile, scope: .site(profile.id)))
    var general = draft
    general.assignToGeneralDraft()
    XCTAssertThrowsError(
      try WorkspaceExchangeTransferService.makeData(
        profiles: [], drafts: [general], attachmentRootURL: FileManager.default.temporaryDirectory))
  }

  func testV1StillDecodesAndExplicitCompatibilityExportOmitsNewFields() throws {
    let (profile, draft) = try sample()
    let data = try WorkspaceExchangeTransferService.makeData(
      profiles: [profile], drafts: [draft],
      attachmentRootURL: FileManager.default.temporaryDirectory,
      allowOmittingFrontMatter: true, formatVersion: 1)
    let package = try WorkspaceExchangeCodec.decode(data)
    XCTAssertEqual(package.manifest.version, 1)
    XCTAssertNil(package.payload.drafts.first?.sourceDraft)
    XCTAssertNil(package.payload.drafts.first?.origin)
    XCTAssertNil(package.payload.drafts.first?.frontMatter)
  }

  func testV2HistoryRestoresMetadataTogetherAndLegacySnapshotsCannotReplaceIt() throws {
    let (profile, draft) = try sample()
    let source = try XCTUnwrap(export(draft, profile: profile).payload.drafts.first)
    var snapshot = try WorkspaceExchangeFrontMatterAdapter.draft(
      from: source, profile: profile, scope: .site(profile.id))
    snapshot.targetWordCount = 900
    snapshot.customFrontMatterPresetFields = ["toc": "true"]
    var current = snapshot
    current.bodyMarkdown = "当前正文"
    current.targetWordCount = 1800
    current.customFrontMatterPresetFields = ["toc": "false"]
    let service = DraftVersionComparisonService()
    let restored = service.restoringContent(from: snapshot, into: current)
    XCTAssertEqual(restored.targetWordCount, 900)
    XCTAssertEqual(restored.customFrontMatterPresetFields, ["toc": "true"])
    XCTAssertEqual(restored.importedFrontMatter, snapshot.importedFrontMatter)
    var legacy = draft
    legacy.bodyMarkdown = "旧正文"
    XCTAssertEqual(service.restoringContent(from: legacy, into: current), current)
    let oldCurrent = draft
    let oldResult = service.restoringContent(from: legacy, into: oldCurrent)
    XCTAssertEqual(oldResult.bodyMarkdown, "旧正文")
  }
}

@MainActor
final class WorkspaceExchangeV2PersistenceTests: XCTestCase {
  func testFrontMatterAndCustomFieldsSurviveNativePersistenceAndReexport() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "ExchangeV2Persistence")
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = SiteProfile.defaultProfile
    profile.frontMatterStyle = .yaml
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    let date = try XCTUnwrap(formatter.date(from: "2026-01-01"))
    let original = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "持久化", date: date, slug: "persist")
    let raw =
      "---\n# 原头注释 👩🏽‍💻\ntitle: \"持久化\"\ndate: \"2026-01-01\"\nslug: \"persist\"\ndraft: true\noriginal_custom: \"保留\"\n---"
    let applied = MarkdownFrontMatterEditingService().applying(raw, to: original, profile: profile)
    XCTAssertNil(applied.issue)
    var draft = applied.draft
    draft.customFrontMatterPresetFields = ["toc": "true", "feature": "\"中文\""]
    draft.targetWordCount = 450
    let data = try WorkspaceExchangeTransferService.makeData(
      profiles: [profile], drafts: [draft], attachmentRootURL: root)
    let persistenceURL = root.appendingPathComponent("workbench.json")
    func makeStore() -> WorkbenchStore {
      WorkbenchStore(
        persistence: WorkbenchPersistence(fileURL: persistenceURL),
        knowledgeLibraryService: KnowledgeLibraryService(
          rootURL: root.appendingPathComponent("Knowledge")),
        managedAttachmentFileStore: ManagedAttachmentFileStore(
          rootDirectoryURL: root.appendingPathComponent("Attachments")),
        keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
        deploymentTokenStore: .inMemoryDeployment())
    }
    let store = makeStore()
    let preview = try await store.previewWorkspaceExchange(data: data)
    _ = try await store.importWorkspaceExchange(
      preview, profileMappings: [profile.id: .importAsNewProfile])
    let reopened = makeStore()
    let saved = try XCTUnwrap(reopened.drafts.first { $0.title == draft.title })
    XCTAssertNotEqual(saved.id, draft.id)
    XCTAssertEqual(saved.importedFrontMatter?.rawBlock, raw)
    XCTAssertEqual(saved.targetWordCount, 450)
    XCTAssertEqual(saved.customFrontMatterPresetFields, draft.customFrontMatterPresetFields)
    let result = try WorkspaceExchangeCodec.decode(await reopened.makeWorkspaceExchangeData())
    let exported = try XCTUnwrap(result.payload.drafts.first { $0.id == saved.id })
    XCTAssertEqual(exported.frontMatter?.rawBlock, raw)
    XCTAssertEqual(exported.origin, WorkspaceExchangeOrigin(platform: "macos", draftID: draft.id))
    XCTAssertEqual(exported.customFrontMatterPresetFields, draft.customFrontMatterPresetFields)
    XCTAssertEqual(exported.targetWordCount, 450)
  }
}

@MainActor
final class WorkspaceExchangeCancellationCleanupTests: XCTestCase {
  func testCancellationAfterPreparationDiscardsOnlyOwnedStagingAndPromotedFiles() async throws {
    let fixtureURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Fixtures/portable-workspace-v1.json")
    let package = try WorkspaceExchangeCodec.decode(Data(contentsOf: fixtureURL))
    let sourceID = try XCTUnwrap(package.payload.profiles.first?.id)
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "ExchangeCancelledDelivery")
    defer { try? FileManager.default.removeItem(at: root) }
    let attachments = root.appendingPathComponent("Attachments", isDirectory: true)
    try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: false)
    let unrelated = attachments.appendingPathComponent("unrelated.keep")
    try Data("existing workspace file".utf8).write(to: unrelated)
    let attachmentStore = ManagedAttachmentFileStore(
      rootDirectoryURL: attachments, sanitizesSensitiveImageMetadata: false)
    let targetID = UUID()
    do {
      _ = try await WorkspaceExchangeTransferService.perform(
        onDiscard: {
          WorkspaceExchangeTransferService.discardPreparedImport(
            $0, attachmentStore: attachmentStore)
        },
        {
          let prepared = try WorkspaceExchangeTransferService.prepareImport(
            package: package, profileMappings: [sourceID: .existing(targetID)],
            activeProfileID: targetID, attachmentStore: attachmentStore, temporaryDirectory: root)
          // Reproduce cancellation after a successful file operation, before the
          // prepared value has been delivered to the caller's cleanup scope.
          withUnsafeCurrentTask { $0?.cancel() }
          return prepared
        })
      XCTFail("Expected cancellation")
    } catch is CancellationError {
      XCTAssertEqual(try Data(contentsOf: unrelated), Data("existing workspace file".utf8))
      XCTAssertEqual(
        try FileManager.default.contentsOfDirectory(atPath: attachments.path), ["unrelated.keep"])
      let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
      XCTAssertEqual(remaining, ["Attachments"])
    }
  }
}

final class WorkspaceExchangeSharedFixtureTests: XCTestCase {
  func testSharedV2FixtureCanBeReadAndReencodedWithoutLosingPortableContent() throws {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Fixtures/portable-workspace-v2.json")
    let package = try WorkspaceExchangeCodec.decode(Data(contentsOf: url))
    XCTAssertEqual(package.manifest.version, 2)
    XCTAssertEqual(
      package.manifest.payloadSHA256,
      "b3771e7dd2e14aeaffe2f86e3cee9f985d4213f9bc395463a2efe06660084297")
    let source = try XCTUnwrap(package.payload.drafts.first)
    XCTAssertEqual(source.origin?.platform, "macos")
    XCTAssertEqual(source.sourceDraft, false)
    XCTAssertEqual(source.targetWordCount, 2400)
    XCTAssertEqual(source.customFrontMatterPresetFields?["custom_label"], "\"非 ASCII 元数据\"")
    XCTAssertTrue(source.frontMatter?.rawBlock.contains("名称: 原样字段") == true)
    XCTAssertEqual(source.attachments.first?.caption, "跨端黄金样例")
    XCTAssertEqual(source.attachments.first?.id, source.coverAttachmentID)

    let encoded = try WorkspaceExchangeCodec.encode(package.payload, version: 2)
    let decoded = try WorkspaceExchangeCodec.decode(encoded)
    XCTAssertEqual(decoded.payload, package.payload)
    XCTAssertEqual(decoded.manifest.payloadSHA256, package.manifest.payloadSHA256)
  }

  func testSharedV2FixtureCanBeAdaptedWithoutRewritingItsOriginalHeader() throws {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Fixtures/portable-workspace-v2.json")
    let package = try WorkspaceExchangeCodec.decode(Data(contentsOf: url))
    let source = try XCTUnwrap(package.payload.drafts.first)
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .zola
    profile.frontMatterStyle = .yaml
    profile.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
    profile.includeDraftFlagInFrontMatter = true
    let draft = try WorkspaceExchangeFrontMatterAdapter.draft(
      from: source, profile: profile, scope: .site(profile.id), id: UUID())
    XCTAssertTrue(draft.draft)
    XCTAssertEqual(draft.importedFrontMatter?.rawBlock, source.frontMatter?.rawBlock)
    XCTAssertEqual(draft.workspaceExchangeMetadata?.origin, source.origin)
    let rendered = try XCTUnwrap(
      ArticleFrontMatterPreservation.rendered(draft: draft, profile: profile))
    XCTAssertTrue(rendered.contains("draft: true"))
    XCTAssertTrue(rendered.contains("名称: 原样字段"))
  }
}

enum WorkspaceExchangeImportFixture {
  // The shared v1 golden file fixes the wire digest, but its PNG has a malformed
  // IDAT length. Exercise the default privacy checks with the valid NAS test image.
  static func data() throws -> Data {
    let fixtureURL = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Fixtures/portable-workspace-v1.json")
    let golden = try WorkspaceExchangeCodec.decode(Data(contentsOf: fixtureURL))
    var payload = golden.payload
    var cover = try XCTUnwrap(payload.drafts.first?.attachments.first)
    cover.bytes = tinyPNG
    cover.sha256 = SHA256.hash(data: tinyPNG).map { String(format: "%02x", $0) }.joined()
    payload.drafts[0].attachments[0] = cover
    return try WorkspaceExchangeCodec.encode(payload, createdAt: golden.manifest.createdAt)
  }

  static let tinyPNG = Data([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
    0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
    0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
    0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
    0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
    0x44, 0xAE, 0x42, 0x60, 0x82,
  ])
}

@MainActor
final class WorkspaceExchangeNASInteropTests: XCTestCase {
  private static let tinyPNG = WorkspaceExchangeImportFixture.tinyPNG

  private func repositoryRootURL() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private func resolveNodeExecutableURL() -> URL? {
    let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
    var candidates =
      envPath
      .split(separator: ":")
      .map { URL(fileURLWithPath: String($0)).appendingPathComponent("node") }
    candidates.append(URL(fileURLWithPath: "/opt/homebrew/bin/node"))
    candidates.append(URL(fileURLWithPath: "/usr/local/bin/node"))
    let fileManager = FileManager.default
    return candidates.first { fileManager.isExecutableFile(atPath: $0.path) }
  }

  private func runNodeScript(
    nodeURL: URL,
    script: String,
    arguments: [String]
  ) throws {
    let process = Process()
    process.executableURL = nodeURL
    process.arguments = ["--input-type=module", "-e", script] + arguments
    let outputPipe = Pipe()
    let errorPipe = Pipe()
    process.standardOutput = outputPipe
    process.standardError = errorPipe
    try process.run()
    let stdout = outputPipe.fileHandleForReading.readDataToEndOfFile()
    let stderr = errorPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      let outText = String(decoding: stdout, as: UTF8.self)
      let errText = String(decoding: stderr, as: UTF8.self)
      let detail = "Node exited with \(process.terminationStatus): \(errText)\n\(outText)"
      throw NSError(
        domain: "WorkspaceExchangeNASInteropTests",
        code: Int(process.terminationStatus),
        userInfo: [NSLocalizedDescriptionKey: detail]
      )
    }
  }

  private func makeIsolatedStore(root: URL) -> WorkbenchStore {
    WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("Knowledge")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("Attachments")),
      rssReaderFileURL: root.appendingPathComponent("RSS/reader.sqlite"),
      workspaceBackupDirectoryURL: root.appendingPathComponent("Backups"),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
  }

  private func removeTemporaryDirectory(_ url: URL) {
    do { try FileManager.default.removeItem(at: url) } catch {}
  }

  func testNodeExportedExchangePackageDecodesAndImportsInSwiftWorkbench() async throws {
    guard let nodeURL = resolveNodeExecutableURL() else {
      throw XCTSkip("Node.js is unavailable in this test environment.")
    }
    let moduleURL = repositoryRootURL()
      .appendingPathComponent("Sources/RepoPressWorkbenchServer/workspace-exchange.mjs")
    XCTAssertTrue(FileManager.default.fileExists(atPath: moduleURL.path))

    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "ExchangeNodeToSwift")
    defer { removeTemporaryDirectory(root) }
    let outputURL = root.appendingPathComponent("nas-export.rpworkspaceexchange")
    let pngBase64 = Self.tinyPNG.base64EncodedString()

    let script = """
      import { writeFileSync } from 'node:fs';
      import { pathToFileURL } from 'node:url';
      const [modulePath, outPath, pngB64] = process.argv.slice(1);
      const { exportWorkspaceExchange } = await import(pathToFileURL(modulePath).href);
      const pngBytes = Buffer.from(pngB64, 'base64');
      const docs = {
        'site:pub': {
          id: 'pub', isLocalDraft: false, siteDraft: false, isPrivate: false,
          title: 'NAS 跨端导出测试', slug: 'nas-cross-device',
          date: '2026-10-01T08:00:00Z', updatedAt: '2026-10-02T09:30:00Z',
          summary: '验证 NAS 导出包可直接被 macOS Swift 解码与导入。',
          tags: ['NAS', '跨端'], categories: ['工作流'], authors: ['作者甲'],
          body: '正文内容 👩🏽‍💻\\n\\n![示例图](images/nas-sample.png)\\n',
          attachments: [{ repositoryPath: 'static/images/nas-sample.png', relativePath: 'images/nas-sample.png' }]
        },
        'site:priv': {
          id: 'priv', isLocalDraft: false, siteDraft: true, isPrivate: true,
          title: 'NAS 私密草稿', slug: 'nas-private',
          date: '2026-10-01T08:00:00Z', updatedAt: '2026-10-02T09:30:00Z',
          summary: '私密摘要', tags: ['私密'], categories: [], authors: [],
          body: '机密正文内容', attachments: []
        },
        'local:note': {
          id: 'note', isLocalDraft: true, siteDraft: true, isPrivate: false,
          title: '移动端随记', slug: 'mobile-note',
          date: '2026-10-02T07:00:00Z', updatedAt: '2026-10-02T07:15:00Z',
          summary: '', tags: ['移动'], categories: [], authors: [],
          body: '从手机浏览器记录的草稿。', attachments: []
        }
      };
      const goals = { 'wordGoal:nas-site:pub': '1500', 'wordGoal:nas-site:note': '600' };
      const markdownStore = {
        siteID: 'nas-site',
        siteName: 'RepoPress NAS',
        list: () => ({
          drafts: [
            { id: 'pub', localDraft: false },
            { id: 'priv', localDraft: false },
            { id: 'note', localDraft: true }
          ]
        }),
        open: (id, { localDraft } = {}) => docs[(localDraft ? 'local:' : 'site:') + id]
      };
      const mediaStore = {
        readPreviewImage: () => ({ bytes: pngBytes, mimeType: 'image/png' })
      };
      const database = { getState: k => goals[k] ?? null };
      const exported = exportWorkspaceExchange({
        includeSite: true, includeLocal: true, includeAttachments: true,
        markdownStore, mediaStore, database,
        siteConfig: { id: 'AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA', name: 'NAS 写作站', ssg: 'hugo' }
      });
      writeFileSync(outPath, exported.content, 'utf8');
      """
    try runNodeScript(
      nodeURL: nodeURL,
      script: script,
      arguments: [moduleURL.path, outputURL.path, pngBase64]
    )

    let exportedData = try Data(contentsOf: outputURL)
    let decoded = try WorkspaceExchangeCodec.decode(exportedData)
    XCTAssertEqual(decoded.manifest.version, 2)
    XCTAssertEqual(
      decoded.manifest.itemCounts,
      WorkspaceExchangeItemCounts(profiles: 1, drafts: 3, attachments: 1)
    )
    let profile = try XCTUnwrap(decoded.payload.profiles.first)
    XCTAssertEqual(profile.name, "NAS 写作站")
    XCTAssertEqual(profile.siteKind, "hugo")

    let pubWire = try XCTUnwrap(decoded.payload.drafts.first { $0.slug == "nas-cross-device" })
    XCTAssertEqual(pubWire.scope, "site")
    XCTAssertEqual(pubWire.sourceDraft, false)
    XCTAssertEqual(pubWire.targetWordCount, 1500)
    XCTAssertEqual(pubWire.attachments.count, 1)
    XCTAssertEqual(pubWire.attachments.first?.bytes, Self.tinyPNG)
    XCTAssertEqual(pubWire.attachments.first?.relativePublishPath, "images/nas-sample.png")

    let privWire = try XCTUnwrap(decoded.payload.drafts.first { $0.slug == "nas-private" })
    XCTAssertEqual(privWire.visibility, "private")
    XCTAssertEqual(privWire.sourceDraft, true)

    let noteWire = try XCTUnwrap(decoded.payload.drafts.first { $0.slug == "mobile-note" })
    XCTAssertEqual(noteWire.scope, "general")
    XCTAssertNil(noteWire.sourceProfileID)
    XCTAssertEqual(noteWire.targetWordCount, 600)

    let store = makeIsolatedStore(root: root)
    let preview = try await store.previewWorkspaceExchange(data: exportedData)
    let importedCount = try await store.importWorkspaceExchange(
      preview,
      profileMappings: [profile.id: .importAsNewProfile]
    )
    XCTAssertEqual(importedCount, 3)

    let reopened = makeIsolatedStore(root: root)
    let importedPub = try XCTUnwrap(reopened.drafts.first { $0.title == "NAS 跨端导出测试" })
    XCTAssertEqual(importedPub.tags, ["NAS", "跨端"])
    XCTAssertEqual(importedPub.targetWordCount, 1500)
    XCTAssertEqual(importedPub.attachments.count, 1)
    XCTAssertEqual(importedPub.attachments.first?.relativePublishPath, "images/nas-sample.png")

    let importedPriv = try XCTUnwrap(reopened.drafts.first { $0.title == "NAS 私密草稿" })
    XCTAssertEqual(importedPriv.visibility, .private)

    let importedNote = try XCTUnwrap(reopened.drafts.first { $0.title == "移动端随记" })
    XCTAssertEqual(importedNote.scope, .general)
    XCTAssertEqual(importedNote.targetWordCount, 600)
  }

  func testSwiftV2AndV3PackagesDecodePreviewAndImportInNodeNAS() async throws {
    guard let nodeURL = resolveNodeExecutableURL() else {
      throw XCTSkip("Node.js is unavailable in this test environment.")
    }
    let moduleURL = repositoryRootURL()
      .appendingPathComponent("Sources/RepoPressWorkbenchServer/workspace-exchange.mjs")
    XCTAssertTrue(FileManager.default.fileExists(atPath: moduleURL.path))

    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "ExchangeSwiftToNode")
    defer { removeTemporaryDirectory(root) }

    let coverURL = root.appendingPathComponent("cover.png")
    try Self.tinyPNG.write(to: coverURL)

    var profile = SiteProfile.defaultProfile
    profile.name = "Desktop Studio Site"
    profile.siteKind = .zola
    profile.frontMatterStyle = .yaml

    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    let draftDate = try XCTUnwrap(formatter.date(from: "2026-10-15"))

    let cover = DraftAttachment(
      originalFilename: "cover.png",
      relativePublishPath: "images/cover.png",
      repositoryPath: "",
      altText: "封面图",
      caption: "Swift 导出附件",
      byteSize: Int64(Self.tinyPNG.count),
      sourceFilePath: coverURL.path
    )
    var publicDraft = ArticleDraft(
      siteProfileID: profile.id,
      scope: .site(profile.id),
      title: "桌面端导出文章",
      date: draftDate,
      slug: "desktop-export",
      tags: ["macOS", "同步"],
      categories: ["工程"],
      authors: ["桌面作者"],
      visibility: .public,
      summary: "从 Swift 编码并交由 Node NAS 解码导入。",
      coverAttachmentID: cover.id,
      bodyMarkdown: "来自 macOS 桌面端的正文。\n\n![封面图](images/cover.png)\n",
      attachments: [cover]
    )
    publicDraft.targetWordCount = 2400
    publicDraft.customFrontMatterPresetFields = ["toc": "true"]

    let privateDraft = ArticleDraft(
      siteProfileID: profile.id,
      scope: .site(profile.id),
      title: "桌面端私密笔记",
      date: draftDate,
      slug: "desktop-private",
      visibility: .private,
      bodyMarkdown: "不可在差异对比中泄漏的私密内容。"
    )

    let v2Data = try WorkspaceExchangeTransferService.makeData(
      profiles: [profile],
      drafts: [publicDraft, privateDraft],
      attachmentRootURL: root
    )
    let v2Package = try WorkspaceExchangeCodec.decode(v2Data)
    XCTAssertEqual(v2Package.manifest.version, 2)

    let activityStamp = Date(timeIntervalSince1970: 1_793_400_000.125)
    let zone = TimeZone(identifier: "Asia/Shanghai") ?? .gmt
    let activityBundle = PortableEditingActivityBundle(records: [
      PortableEditingActivityRecord(
        id: UUID().uuidString.lowercased(),
        kind: "event",
        metric: "swift-character-v1",
        platform: "ios",
        originDraftID: publicDraft.id,
        originProfileID: profile.id,
        deviceID: UUID(),
        dayKey: PortableEditingActivityBundle.dayKey(for: activityStamp, timeZone: zone),
        timeZoneID: zone.identifier,
        occurredAtSeconds: activityStamp.timeIntervalSince1970,
        inserted: 42,
        deleted: 5,
        beforeDigest: String(repeating: "a", count: 64),
        afterDigest: String(repeating: "b", count: 64)
      )
    ])
    var v3Draft = ArticleDraft(
      siteProfileID: profile.id,
      scope: .general,
      title: "带编辑活动的 v3 草稿",
      date: draftDate,
      slug: "v3-activity-draft",
      bodyMarkdown: "v3 跨端兼容校验正文。"
    )
    v3Draft.workspaceExchangeMetadata = WorkspaceExchangeMetadata(
      origin: WorkspaceExchangeOrigin(platform: "macos", draftID: v3Draft.id),
      editingActivity: activityBundle
    )
    let v3Data = try WorkspaceExchangeTransferService.makeData(
      profiles: [],
      drafts: [v3Draft],
      attachmentRootURL: root
    )
    let v3Package = try WorkspaceExchangeCodec.decode(v3Data)
    XCTAssertEqual(v3Package.manifest.version, 3)

    let v2URL = root.appendingPathComponent("swift-v2.rpworkspaceexchange")
    let v3URL = root.appendingPathComponent("swift-v3.rpworkspaceexchange")
    let reportURL = root.appendingPathComponent("node-report.json")
    try v2Data.write(to: v2URL)
    try v3Data.write(to: v3URL)

    let script = """
      import { readFileSync, writeFileSync } from 'node:fs';
      import { pathToFileURL } from 'node:url';
      const [modulePath, v2Path, v3Path, outPath] = process.argv.slice(1);
      const {
        decodeWorkspaceExchange,
        previewWorkspaceExchange,
        importWorkspaceExchange
      } = await import(pathToFileURL(modulePath).href);
      const v2Raw = readFileSync(v2Path, 'utf8');
      const v3Raw = readFileSync(v3Path, 'utf8');
      const decodedV2 = decodeWorkspaceExchange(v2Raw);
      const decodedV3 = decodeWorkspaceExchange(v3Raw);
      const savedDocs = [];
      const savedGoals = {};
      const importedMedia = [];
      const markdownStore = {
        siteID: 'interop-site',
        list: () => ({ drafts: [] }),
        open: () => { throw new Error('unexpected'); },
        create: (title, id, { localDraft } = {}) => ({
          id, version: 'v1', title, localDraft: Boolean(localDraft)
        }),
        save: payload => { savedDocs.push(payload); return payload; }
      };
      const mediaStore = {
        listMedia: () => ({ scope: 'site', directories: ['static/images'] }),
        importMedia: async item => { importedMedia.push(item); return item; }
      };
      const database = {
        setState: (k, v) => { savedGoals[k] = v; },
        logOperation: () => {}
      };
      const preview = previewWorkspaceExchange({ data: v2Raw, markdownStore });
      const { default: assert } = await import('node:assert/strict');
      for (const [data, previewSHA256] of [[v2Raw, undefined], [v3Raw, preview.previewSHA256]]) {
        await assert.rejects(importWorkspaceExchange({
          data, previewSHA256, destination: 'siteDraft', confirmed: true,
          markdownStore, mediaStore, database
        }), { status: 409 });
      }
      assert.equal(savedDocs.length, 0);
      assert.equal(importedMedia.length, 0);
      assert.deepEqual(savedGoals, {});
      const imported = await importWorkspaceExchange({
        data: v2Raw, previewSHA256: preview.previewSHA256, destination: 'siteDraft', confirmed: true,
        markdownStore, mediaStore, database
      });
      writeFileSync(outPath, JSON.stringify({
        v2Version: decodedV2.manifest.version,
        v2DraftCount: decodedV2.payload.drafts.length,
        v3Version: decodedV3.manifest.version,
        v3OccurredAt: decodedV3.payload.drafts[0].editingActivity?.records?.[0]?.occurredAtSeconds,
        previewSummary: preview.summary,
        privateMasked: preview.items.find(i => i.slug === 'desktop-private')?.privateMasked,
        privateChangedCount: preview.items.find(i => i.slug === 'desktop-private')?.changedFields?.length,
        importedCount: imported.imported.length,
        attachmentsWritten: imported.attachmentsWritten,
        importedMediaB64: importedMedia[0]?.data || '',
        publicSaved: savedDocs.find(d => d.slug === 'desktop-export'),
        privateSaved: savedDocs.find(d => d.slug === 'desktop-private'),
        goalValues: Object.values(savedGoals)
      }), 'utf8');
      """
    try runNodeScript(
      nodeURL: nodeURL,
      script: script,
      arguments: [moduleURL.path, v2URL.path, v3URL.path, reportURL.path]
    )

    let reportData = try Data(contentsOf: reportURL)
    let report = try XCTUnwrap(
      JSONSerialization.jsonObject(with: reportData) as? [String: Any]
    )
    XCTAssertEqual(report["v2Version"] as? Int, 2)
    XCTAssertEqual(report["v2DraftCount"] as? Int, 2)
    XCTAssertEqual(report["v3Version"] as? Int, 3)
    XCTAssertEqual(
      try XCTUnwrap(report["v3OccurredAt"] as? Double),
      1_793_400_000.125,
      accuracy: 0.0001
    )
    XCTAssertEqual(report["privateMasked"] as? Bool, true)
    XCTAssertEqual(report["privateChangedCount"] as? Int, 0)
    XCTAssertEqual(report["importedCount"] as? Int, 2)
    XCTAssertEqual(report["attachmentsWritten"] as? Int, 1)
    XCTAssertEqual(report["importedMediaB64"] as? String, Self.tinyPNG.base64EncodedString())

    let publicSaved = try XCTUnwrap(report["publicSaved"] as? [String: Any])
    XCTAssertEqual(publicSaved["title"] as? String, "桌面端导出文章")
    XCTAssertEqual(publicSaved["siteDraft"] as? Bool, true)
    XCTAssertEqual(publicSaved["isPrivate"] as? Bool, false)

    let privateSaved = try XCTUnwrap(report["privateSaved"] as? [String: Any])
    XCTAssertEqual(privateSaved["isPrivate"] as? Bool, true)

    let goalValues = try XCTUnwrap(report["goalValues"] as? [String])
    XCTAssertEqual(goalValues, ["2400"])
  }
}
