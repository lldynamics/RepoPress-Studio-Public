import Foundation
import PublishingAICore
import PublishingBackupCore
import PublishingDomainContracts
import PublishingKnowledgeCore
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class WorkspaceExchangeImportVerificationTests: XCTestCase {
  func testVerificationWorkerDecodesPackageOffMainThread() async throws {
    let data = try makeSourceData(attachmentRoot: FileManager.default.temporaryDirectory)
    let (package, ranOnMainThread) = try await WorkspaceExchangeTransferService.perform {
      (try WorkspaceExchangeCodec.decode(data), Thread.isMainThread)
    }
    XCTAssertFalse(ranOnMainThread)
    XCTAssertEqual(package.manifest.version, 2)
    XCTAssertEqual(package.payload.drafts.count, 1)
  }

  func testImportRejectsChangedPreviewManifestBeforePreparingFiles() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "ExchangeManifestVerification")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(root: root)
    let data = try makeSourceData(attachmentRoot: root)
    var preview = try await store.previewWorkspaceExchange(data: data)
    preview.package.manifest.payloadSHA256 = String(repeating: "0", count: 64)
    let originalDrafts = store.drafts
    let originalProfiles = store.profiles

    do {
      _ = try await store.importWorkspaceExchange(preview, profileMappings: [:])
      XCTFail("Expected changed manifest rejection")
    } catch WorkspaceExchangeError.invalidPayloadHash {
      XCTAssertEqual(store.drafts, originalDrafts)
      XCTAssertEqual(store.profiles, originalProfiles)
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: root.appendingPathComponent("Attachments").path))
    }
  }

  func testImportRechecksSourcePayloadHashBeforePreparingFiles() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "ExchangeSourceVerification")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(root: root)
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "Source", slug: "source",
      bodyMarkdown: "Verified body")
    let data = try WorkspaceExchangeTransferService.makeData(
      profiles: [], drafts: [draft], attachmentRootURL: root)
    var preview = try await store.previewWorkspaceExchange(data: data)
    var json = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: data) as? [String: Any])
    var payload = try XCTUnwrap(json["payload"] as? [String: Any])
    var sourceDrafts = try XCTUnwrap(payload["drafts"] as? [[String: Any]])
    sourceDrafts[0]["bodyMarkdown"] = "Tampered body"
    payload["drafts"] = sourceDrafts
    json["payload"] = payload
    preview.sourceData = try JSONSerialization.data(withJSONObject: json)
    let originalDrafts = store.drafts
    let originalProfiles = store.profiles

    do {
      _ = try await store.importWorkspaceExchange(preview, profileMappings: [:])
      XCTFail("Expected source hash rejection")
    } catch WorkspaceExchangeError.invalidPayloadHash {
      XCTAssertEqual(store.drafts, originalDrafts)
      XCTAssertEqual(store.profiles, originalProfiles)
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: root.appendingPathComponent("Attachments").path))
    }
  }

  func testExportNormalizesLeadingSlashAttachmentPathAndImportSetsRepositoryPathAndExtension()
    async throws
  {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "ExchangeAttachmentPathNormalization"
    )
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {}
    }
    let sourceAttachmentStore = ManagedAttachmentFileStore(
      rootDirectoryURL: root.appendingPathComponent("SourceAttachments", isDirectory: true),
      sanitizesSensitiveImageMetadata: false
    )
    let rawImageURL = root.appendingPathComponent("cover.png")
    let rawBytes = Data("synthetic-png-bytes".utf8)
    try rawBytes.write(to: rawImageURL)
    let attachmentID = UUID()
    let storedURL = try sourceAttachmentStore.storeFile(at: rawImageURL, attachmentID: attachmentID)

    var sourceProfile = SiteProfile(name: "Source Site", siteKind: .zola)
    sourceProfile.imagePathPattern = "static/images/{filename}"
    sourceProfile.publicImagePathPattern = "/images/{filename}"
    let attachment = DraftAttachment(
      id: attachmentID,
      originalFilename: "cover.png",
      relativePublishPath: "/images/cover.png",
      repositoryPath: "static/images/cover.png",
      byteSize: Int64(rawBytes.count),
      sourceFilePath: storedURL.path
    )
    let draft = ArticleDraft(
      siteProfileID: sourceProfile.id,
      scope: .site(sourceProfile.id),
      title: "Attachment Path Normalization",
      slug: "attachment-path-normalization",
      bodyMarkdown: "![cover](/images/cover.png)",
      attachments: [attachment]
    )

    let data = try WorkspaceExchangeTransferService.makeData(
      profiles: [sourceProfile],
      drafts: [draft],
      attachmentRootURL: sourceAttachmentStore.rootDirectoryURL
    )
    let package = try WorkspaceExchangeCodec.decode(data)
    let exportedAttachment = try XCTUnwrap(package.payload.drafts.first?.attachments.first)
    XCTAssertEqual(exportedAttachment.relativePublishPath, "images/cover.png")

    var targetProfile = SiteProfile(name: "Target Site", siteKind: .zola)
    targetProfile.imagePathPattern = "static/images/{slug}/{filename}"
    let targetAttachmentStore = ManagedAttachmentFileStore(
      rootDirectoryURL: root.appendingPathComponent("TargetAttachments", isDirectory: true),
      sanitizesSensitiveImageMetadata: false
    )
    let prepared = try WorkspaceExchangeTransferService.prepareImport(
      package: package,
      profileMappings: [sourceProfile.id: .existing(targetProfile.id)],
      activeProfileID: targetProfile.id,
      existingProfiles: [targetProfile],
      attachmentStore: targetAttachmentStore,
      temporaryDirectory: root
    )
    defer {
      do {
        try FileManager.default.removeItem(at: prepared.stagingURL)
      } catch {}
    }

    let importedDraft = try XCTUnwrap(prepared.drafts.first)
    let importedAttachment = try XCTUnwrap(importedDraft.attachments.first)
    XCTAssertEqual(
      importedAttachment.repositoryPath,
      targetProfile.imageRepositoryPath(filename: "cover.png", draft: importedDraft)
    )
    XCTAssertFalse(importedAttachment.repositoryPath.isEmpty)
    let importedFilePath = try XCTUnwrap(importedAttachment.sourceFilePath)
    XCTAssertEqual(URL(fileURLWithPath: importedFilePath).pathExtension.lowercased(), "png")
  }

  private func makeSourceData(attachmentRoot: URL) throws -> Data {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "Source", slug: "source",
      bodyMarkdown: "Verified synthetic body")
    return try WorkspaceExchangeTransferService.makeData(
      profiles: [], drafts: [draft], attachmentRootURL: attachmentRoot)
  }

  private func makeStore(root: URL) -> WorkbenchStore {
    WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("Knowledge")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("Attachments")),
      rssReaderFileURL: root.appendingPathComponent("RSSReader/reader.sqlite"),
      workspaceBackupDirectoryURL: root.appendingPathComponent("Backups"),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(
        defaults: UserDefaults(suiteName: "ExchangeVerification." + UUID().uuidString)!))
  }
}

@MainActor
final class EditingActivityTransportTests: XCTestCase {
  private func fixture() -> PortableEditingActivityBundle {
    let stamp = Date(timeIntervalSince1970: 1_793_400_000.125)
    let zone = TimeZone(identifier: "Asia/Shanghai") ?? .gmt
    return .init(records: [
      .init(
        id: UUID().uuidString.lowercased(), kind: "event", metric: "swift-character-v1",
        platform: "ios", originDraftID: UUID(), originProfileID: UUID(), deviceID: UUID(),
        dayKey: PortableEditingActivityBundle.dayKey(for: stamp, timeZone: zone),
        timeZoneID: zone.identifier,
        occurredAtSeconds: stamp.timeIntervalSince1970, inserted: 7, deleted: 2,
        beforeDigest: String(repeating: "a", count: 64),
        afterDigest: String(repeating: "b", count: 64))
    ])
  }
  private func draft(bundle: PortableEditingActivityBundle) -> ArticleDraft {
    let profile = SiteProfile.defaultProfile
    var draft = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "Synthetic activity", slug: "activity",
      bodyMarkdown: "中文 baseline")
    draft.workspaceExchangeMetadata = .init(
      origin: .init(platform: "ios", draftID: bundle.records[0].originDraftID),
      editingActivity: bundle)
    return draft
  }

  private func makeStore(root: URL) -> WorkbenchStore {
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
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
  }

  func testV3RoundTripKeepsOriginMetricAndImportBaseline() throws {
    let activity = fixture()
    let source = draft(bundle: activity)
    let root = FileManager.default.temporaryDirectory
    let bytes = try WorkspaceExchangeTransferService.makeData(
      profiles: [], drafts: [source], attachmentRootURL: root)
    let package = try WorkspaceExchangeCodec.decode(bytes)
    XCTAssertEqual(package.manifest.version, 3)
    let portable = try XCTUnwrap(package.payload.drafts.first)
    let imported = try WorkspaceExchangeFrontMatterAdapter.draft(
      from: portable, profile: .defaultProfile, scope: .general, id: UUID())
    XCTAssertNil(imported.writingActivity)
    XCTAssertEqual(imported.workspaceExchangeMetadata?.editingActivity, activity)
    XCTAssertEqual(try DraftEditingActivityTransport.exported(imported), activity)
    XCTAssertThrowsError(
      try WorkspaceExchangeTransferService.makeData(
        profiles: [], drafts: [source], attachmentRootURL: root, formatVersion: 2))
    var local = imported
    local.bodyMarkdown += " new word"
    local.recordLocalBodySave(replacing: imported)
    let combined = try XCTUnwrap(DraftEditingActivityTransport.exported(local))
    XCTAssertEqual(combined.records.filter { $0.metric == "swift-character-v1" }, activity.records)
    XCTAssertEqual(combined.records.filter { $0.metric == "mac-writing-unit-v1" }.count, 1)
    XCTAssertEqual(try combined.merging(activity), combined)
  }

  func testLegacyV1V2RemainUnknownAndPrivateHistoryStaysRedacted() throws {
    let root = FileManager.default.temporaryDirectory
    let profile = SiteProfile.defaultProfile
    let clean = ArticleDraft(
      siteProfileID: profile.id, scope: .general, title: "Legacy", bodyMarkdown: "baseline")
    for version in [1, 2] {
      let data = try WorkspaceExchangeTransferService.makeData(
        profiles: [], drafts: [clean], attachmentRootURL: root, formatVersion: version)
      XCTAssertNil(try WorkspaceExchangeCodec.decode(data).payload.drafts.first?.editingActivity)
    }
    var privateBundle = fixture()
    privateBundle.privateHistory = true
    XCTAssertNil(try DraftEditingActivityTransport.exported(draft(bundle: privateBundle)))
  }

  func testConflictingStableEventRejectedBeforeImportMutation() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "ActivityImportConflict")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(root: root)
    let bundle = fixture()
    let source = draft(bundle: bundle)
    let data = try WorkspaceExchangeTransferService.makeData(
      profiles: [], drafts: [source], attachmentRootURL: root)
    let preview = try await store.previewWorkspaceExchange(data: data)
    let importedCount = try await store.importWorkspaceExchange(preview, profileMappings: [:])
    XCTAssertEqual(importedCount, 1)
    let baseline = store.drafts
    var conflict = bundle
    conflict.records[0].inserted = 8
    let incoming = draft(bundle: conflict)
    let bad = try WorkspaceExchangeTransferService.makeData(
      profiles: [], drafts: [incoming], attachmentRootURL: root)
    let badPreview = try await store.previewWorkspaceExchange(data: bad)
    do {
      _ = try await store.importWorkspaceExchange(badPreview, profileMappings: [:])
      XCTFail("conflicting event accepted")
    } catch { XCTAssertEqual(store.drafts, baseline) }
    let same = try await store.previewWorkspaceExchange(data: data)
    XCTAssertEqual(same.comparisonRows.first?.match, .sameOriginIdentical)
    let count = try await store.importWorkspaceExchange(
      same, profileMappings: [:], skippedDraftIDs: [source.id])
    XCTAssertEqual(count, 0)
    XCTAssertEqual(store.drafts, baseline)
  }

  func testConflictingStableEventRetainedInHistoryRejectsBothAppendPaths() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "ActivityHistoryConflict")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(root: root)
    let bundle = fixture()
    let original = draft(bundle: bundle)
    var conflict = bundle
    conflict.records[0].inserted = 8
    let incoming = draft(bundle: conflict)
    let exchangeData = try WorkspaceExchangeTransferService.makeData(
      profiles: [], drafts: [incoming], attachmentRootURL: root)
    let exchangePreview = try await store.previewWorkspaceExchange(data: exchangeData)
    let backupURL = root.appendingPathComponent("activity.psworkspacebackup")
    let profile = SiteProfile.defaultProfile
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [incoming], releaseRecords: [])
    _ = try WorkspaceBackupService().createBackup(
      at: backupURL, snapshot: snapshot, knowledgeRootURL: root.appendingPathComponent("Knowledge"),
      applicationVersion: "test", selectedCategories: [.workbench])
    let backupPreview = try await store.workspaceBackupArticleSelectionPreview(from: backupURL)
    let baselineDrafts = store.drafts
    let baselineProfiles = store.profiles
    XCTAssertFalse(baselineDrafts.contains { $0.id == original.id })

    let histories: [(versions: [DraftVersionSnapshot], recycled: [RecycledDraft])] = [
      ([DraftVersionSnapshot(draft: original, reason: .manual)], []),
      ([], [RecycledDraft(draft: original)]),
    ]
    for history in histories {
      store.publishingStore.draftVersions = history.versions
      store.publishingStore.recycledDrafts = history.recycled

      do {
        _ = try await store.importWorkspaceExchange(exchangePreview, profileMappings: [:])
        XCTFail("Exchange accepted a conflicting event retained in history")
      } catch PortableEditingActivityError.conflictingIdentity {
        XCTAssertEqual(store.drafts, baselineDrafts)
        XCTAssertEqual(store.profiles, baselineProfiles)
        XCTAssertEqual(store.draftVersions, history.versions)
        XCTAssertEqual(store.recycledDrafts, history.recycled)
      }

      do {
        _ = try await store.restoreWorkspaceBackupArticles(
          preview: backupPreview, selectedDraftIDs: [incoming.id])
        XCTFail("Article restore accepted a conflicting event retained in history")
      } catch PortableEditingActivityError.conflictingIdentity {
        XCTAssertEqual(store.drafts, baselineDrafts)
        XCTAssertEqual(store.profiles, baselineProfiles)
        XCTAssertEqual(store.draftVersions, history.versions)
        XCTAssertEqual(store.recycledDrafts, history.recycled)
        XCTAssertFalse(
          FileManager.default.fileExists(
            atPath: store.managedAttachmentFileStore.rootDirectoryURL.path))
      }
    }
  }

  func testNativeBackupV6RestoreAndFailureRollbackPreserveRecords() throws {
    enum Injected: Error { case failure }
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "ActivityBackup")
    defer { try? FileManager.default.removeItem(at: root) }
    var source = draft(bundle: fixture())
    let profile = SiteProfile.defaultProfile
    source.writingActivity = [
      DraftWritingActivityDay(
        dayKey: "2026-10-31", netWritingUnits: 3, bodySaveCount: 1, addedWritingUnits: 4,
        removedWritingUnits: 1)
    ]
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [source], releaseRecords: [])
    let backup = root.appendingPathComponent("activity.psworkspacebackup")
    let service = WorkspaceBackupService()
    let created = try service.createBackup(
      at: backup, snapshot: snapshot, knowledgeRootURL: root.appendingPathComponent("Knowledge"),
      applicationVersion: "test", selectedCategories: [.workbench])
    XCTAssertEqual(created.formatVersion, 6)
    let articlePreview = try service.inspectArticlesForRestore(at: backup)
    let appended = try service.prepareArticleRestore(
      preview: articlePreview, selectedDraftIDs: [source.id], editingProfileID: profile.id,
      attachmentRootURL: root.appendingPathComponent("AppendAttachments"))
    defer { try? FileManager.default.removeItem(at: appended.stagingURL) }
    XCTAssertNil(appended.drafts.first?.writingActivity)
    XCTAssertEqual(
      appended.drafts.first?.workspaceExchangeMetadata?.editingActivity,
      try DraftEditingActivityTransport.exported(source))
    let selected = root.appendingPathComponent("selected.psworkspacebackup")
    _ = try service.stageSelectiveRestore(from: backup, categories: [.workbench], to: selected)
    XCTAssertEqual(try service.inspectBackup(at: selected).formatVersion, 6)
    let file = root.appendingPathComponent("Live/workbench.json")
    _ = try WorkbenchPersistence(fileURL: file).save(
      WorkbenchSnapshot(
        profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: []))
    let old = try Data(contentsOf: file)
    _ = try service.stageRestore(from: selected, persistenceFileURL: file)
    let failing = WorkspaceBackupService(restoreMutationHook: {
      if $0 == .newDataInstalled { throw Injected.failure }
    })
    XCTAssertThrowsError(
      try failing.applyPendingRestore(
        persistenceFileURL: file, knowledgeRootURL: root.appendingPathComponent("Live/Knowledge"),
        rssDatabaseURL: root.appendingPathComponent("Live/RSS/reader.sqlite"),
        attachmentRootURL: root.appendingPathComponent("Live/Attachments"),
        currentApplicationVersion: "test"))
    XCTAssertEqual(try Data(contentsOf: file), old)
    _ = try service.stageRestore(from: selected, persistenceFileURL: file)
    _ = try service.applyPendingRestore(
      persistenceFileURL: file, knowledgeRootURL: root.appendingPathComponent("Live/Knowledge"),
      rssDatabaseURL: root.appendingPathComponent("Live/RSS/reader.sqlite"),
      attachmentRootURL: root.appendingPathComponent("Live/Attachments"),
      currentApplicationVersion: "test")
    let restored = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self, from: Data(contentsOf: file))
    XCTAssertEqual(
      restored.drafts.first?.workspaceExchangeMetadata?.editingActivity,
      source.workspaceExchangeMetadata?.editingActivity)
    XCTAssertEqual(restored.drafts.first?.writingActivity, source.writingActivity)
  }
}
