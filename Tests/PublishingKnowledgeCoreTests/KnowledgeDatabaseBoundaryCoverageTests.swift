import Foundation
import SQLite3
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeDatabaseBoundaryCoverageTests: XCTestCase {
  func testActiveDocumentPagesAndIDLookupPreserveInventoryOrderAndExcludeRecycleBin() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    for i in 0..<21 {
      var record = makeRecord(title: "Page \(i)")
      record.document.importedAt.addTimeInterval(Double(i % 3))
      record.document.updatedAt.addTimeInterval(Double(i % 4))
      try commit(record, into: database)
    }
    let id = try XCTUnwrap(database.documents().first?.id)
    XCTAssertEqual(try database.documents(documentID: id).map(\.id), [id])
    _ = try database.moveToRecycleBin(documentIDs: [id])
    XCTAssertTrue(try database.documents(documentID: id).isEmpty)
    let inventory = try database.documents()
    XCTAssertEqual(inventory.count, 20)
    for updatedFirst in [true, false] {
      let expected = updatedFirst ? inventory.sorted { $0.updatedAt > $1.updatedAt } : inventory
      for offset in [0, 7, 14, 20, 21] {
        let page = try database.documents(page: (updatedFirst, 7, offset))
        XCTAssertEqual(page.map(\.id), expected.dropFirst(offset).prefix(7).map(\.id))
      }
    }
  }

  func testImportBatchAtomicallyAssignsCapturedTextAndFoldersAndCanClearFolders() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let first = makeRecord(title: "First")
    let second = makeRecord(title: "Second")
    let folder = try database.createFolder(name: "Assigned")
    try database.commitImportBatch(
      records: [first, second],
      capturedTextAssignments: [
        .init(revisionID: first.revision.id, storageReference: "captured/first.txt"),
        .init(revisionID: second.revision.id, storageReference: "captured/second.txt"),
      ],
      folderAssignments: [
        .init(documentID: first.document.id, folderID: folder.id),
        .init(documentID: second.document.id, folderID: folder.id),
      ])

    XCTAssertEqual(
      try database.revision(id: first.revision.id)?.capturedTextStorageReference,
      "captured/first.txt")
    XCTAssertEqual(
      try database.revision(id: second.revision.id)?.capturedTextStorageReference,
      "captured/second.txt")
    XCTAssertEqual(try database.document(id: first.document.id)?.folderID, folder.id)
    XCTAssertEqual(try database.document(id: second.document.id)?.folderID, folder.id)
    try database.commitImportBatch(
      records: [], capturedTextAssignments: [],
      folderAssignments: [
        .init(documentID: first.document.id, folderID: nil)
      ])
    XCTAssertNil(try database.document(id: first.document.id)?.folderID)
    XCTAssertEqual(try database.document(id: second.document.id)?.folderID, folder.id)
  }

  func testImportBatchRollsBackEarlierCapturedAssignmentsWhenLaterRevisionIsAlreadyFilled() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let first = makeRecord(title: "Protected")
    let second = makeRecord(title: "Unchanged")
    try commit(first, into: database)
    try commit(second, into: database)
    try database.commitImportBatch(
      records: [],
      capturedTextAssignments: [
        .init(revisionID: first.revision.id, storageReference: "captured/original.txt")
      ], folderAssignments: [])

    XCTAssertThrowsError(
      try database.commitImportBatch(
        records: [],
        capturedTextAssignments: [
          .init(revisionID: second.revision.id, storageReference: "captured/must-rollback.txt"),
          .init(revisionID: first.revision.id, storageReference: "captured/must-not-overwrite.txt"),
        ], folderAssignments: [])
    ) { error in
      guard let libraryError = error as? KnowledgeLibraryError, case .missingRevision = libraryError
      else {
        return XCTFail("Expected missingRevision, got \(error)")
      }
    }
    XCTAssertNil(try database.revision(id: second.revision.id)?.capturedTextStorageReference)
    XCTAssertEqual(
      try database.revision(id: first.revision.id)?.capturedTextStorageReference,
      "captured/original.txt")
    XCTAssertEqual(try database.documents().count, 2)
  }

  func testDefaultPinFailureRollsBackImportAndSharedReceipt() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let record = makeRecord(title: "Rollback")
    let identity = KnowledgeSharedImportIdentity(inboxID: UUID(), payloadHash: "test")
    let receipt = KnowledgeSharedImportReceipt(
      identity: identity,
      targets: [.init(documentID: record.document.id, revisionID: record.revision.id)],
      insertedCount: 1, updatedCount: 0, skippedCount: 0)
    XCTAssertThrowsError(
      try database.commitImportBatch(
        records: [record], capturedTextAssignments: [], folderAssignments: [],
        pinnedDocumentIDs: [record.document.id, UUID()], sharedReceipt: receipt))
    XCTAssertNil(try database.document(id: record.document.id))
    XCTAssertNil(try database.sharedImportReceipt(inboxID: identity.inboxID))
  }

  func testImportBatchRollsBackNewRecordAndCapturedTextOnInvalidFolderOrDocument() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let existing = makeRecord(title: "Existing")
    try commit(existing, into: database)
    let incoming = makeRecord(title: "Rolled back")
    XCTAssertThrowsError(
      try database.commitImportBatch(
        records: [incoming],
        capturedTextAssignments: [
          .init(revisionID: existing.revision.id, storageReference: "captured/rollback")
        ],
        folderAssignments: [.init(documentID: existing.document.id, folderID: UUID())]
      )
    ) { error in
      guard let libraryError = error as? KnowledgeLibraryError, case .missingFolder = libraryError
      else {
        return XCTFail("Expected missingFolder, got \(error)")
      }
    }
    XCTAssertNil(try database.document(id: incoming.document.id))
    XCTAssertNil(try database.revision(id: existing.revision.id)?.capturedTextStorageReference)
    XCTAssertThrowsError(
      try database.commitImportBatch(
        records: [], capturedTextAssignments: [],
        folderAssignments: [.init(documentID: UUID(), folderID: nil)]
      )
    ) { error in
      guard let libraryError = error as? KnowledgeLibraryError, case .missingDocument = libraryError
      else {
        return XCTFail("Expected missingDocument, got \(error)")
      }
    }
    XCTAssertEqual(try database.documents().map(\.id), [existing.document.id])
  }

  func testAnnotationValidationRejectsMissingAndCrossDocumentReferencesWithoutOverwriting() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let first = makeRecord(title: "First")
    let second = makeRecord(title: "Second")
    try commit(first, into: database)
    try commit(second, into: database)
    XCTAssertThrowsError(try database.saveAnnotation(.init(documentID: UUID(), note: "missing"))) {
      error in
      guard let libraryError = error as? KnowledgeLibraryError, case .missingDocument = libraryError
      else {
        return XCTFail("Expected missingDocument, got \(error)")
      }
    }
    XCTAssertThrowsError(
      try database.saveAnnotation(
        .init(
          documentID: first.document.id, revisionID: second.revision.id, note: "wrong revision"
        ))
    ) { error in
      guard let libraryError = error as? KnowledgeLibraryError, case .missingRevision = libraryError
      else {
        return XCTFail("Expected missingRevision, got \(error)")
      }
    }
    XCTAssertThrowsError(
      try database.saveAnnotation(
        .init(
          documentID: first.document.id, revisionID: first.revision.id,
          chunkID: second.chunks[0].id, note: "wrong chunk"
        ))
    ) { error in
      guard let libraryError = error as? KnowledgeLibraryError, case .invalidMetadata = libraryError
      else {
        return XCTFail("Expected invalidMetadata, got \(error)")
      }
    }
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let original = KnowledgeAnnotation(
      documentID: first.document.id, note: "original", createdAt: date, updatedAt: date)
    try database.saveAnnotation(original)
    XCTAssertThrowsError(
      try database.saveAnnotation(
        .init(
          id: original.id, documentID: second.document.id, note: "must not replace"
        ))
    ) { error in
      guard let libraryError = error as? KnowledgeLibraryError, case .invalidMetadata = libraryError
      else {
        return XCTFail("Expected invalidMetadata, got \(error)")
      }
    }
    XCTAssertEqual(try database.annotations(documentID: first.document.id), [original])
    XCTAssertTrue(try database.annotations(documentID: second.document.id).isEmpty)
  }

  func testPinIsIdempotentAndRejectsDanglingLegacyPinInsteadOfReportingSuccess() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let record = makeRecord(title: "Pinned")
    try commit(record, into: database)
    try database.setPinned(true, documentID: record.document.id)
    try database.setPinned(true, documentID: record.document.id)
    XCTAssertEqual(try database.pinnedDocumentIDs(), [record.document.id])

    // Model an older/corrupt cache that contains a pin without its document.
    // Only this isolated fixture temporarily disables referential checks.
    let missingID = UUID()
    try database.execute("PRAGMA foreign_keys = OFF;")
    try database.execute(
      "INSERT INTO knowledge_pinned_documents (document_id) VALUES ('\(missingID.uuidString)');")
    try database.execute("PRAGMA foreign_keys = ON;")
    XCTAssertThrowsError(try database.setPinned(true, documentID: missingID)) { error in
      guard let libraryError = error as? KnowledgeLibraryError, case .missingDocument = libraryError
      else {
        return XCTFail("Expected missingDocument, got \(error)")
      }
    }
    try database.setPinned(false, documentID: missingID)
    XCTAssertEqual(try database.pinnedDocumentIDs(), [record.document.id])
    XCTAssertEqual(try database.documents().map(\.id), [record.document.id])
  }

  func testBatchLocalIndexPolicyRemovesVectorsAndRollsBackInvalidDocumentSet() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let first = makeRecord(title: "First permission")
    let second = makeRecord(title: "Second permission")
    try commit(first, into: database)
    try commit(second, into: database)
    let model = "offline-policy-fixture"
    try database.upsertSemanticEmbeddings(
      [first, second].map { record in
        KnowledgeChunkEmbedding(
          chunkID: record.chunks[0].id, revisionID: record.revision.id,
          vector: KnowledgeSemanticVector(
            modelIdentifier: model, values: [1, 0], minimumSimilarity: 0))
      })
    XCTAssertEqual(try database.semanticEmbeddingChunkIDsByModelIdentifier()[model]?.count, 2)
    let ids: Set<UUID> = [first.document.id, second.document.id]
    try database.setAllowsLocalSemanticIndex(false, documentIDs: ids)
    XCTAssertTrue(try database.documents().allSatisfy { !$0.allowsLocalSemanticIndex })
    XCTAssertNil(try database.semanticEmbeddingChunkIDsByModelIdentifier()[model])
    try database.setAllowsLocalSemanticIndex(true, documentIDs: ids)
    XCTAssertTrue(try database.documents().allSatisfy(\.allowsLocalSemanticIndex))
    XCTAssertNil(try database.semanticEmbeddingChunkIDsByModelIdentifier()[model])
    // This stable missing ID sorts after the fixture's generated UUIDs, so
    // the first metadata update must be rolled back when the second fails.
    let missing = try XCTUnwrap(UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF"))
    XCTAssertThrowsError(
      try database.setAllowsLocalSemanticIndex(
        false, documentIDs: [first.document.id, missing])
    ) { error in
      guard let libraryError = error as? KnowledgeLibraryError,
        case .missingDocument = libraryError
      else { return XCTFail("Expected missingDocument, got \(error)") }
    }
    XCTAssertTrue(try database.documents().allSatisfy(\.allowsLocalSemanticIndex))
    try database.setAllowsRemoteAIUse(true, documentID: first.document.id)
    XCTAssertEqual(try database.document(id: first.document.id)?.allowsRemoteAIUse, true)
    try database.setAllowsRemoteAIUse(false, documentIDs: ids)
    XCTAssertTrue(try database.documents().allSatisfy { !$0.allowsRemoteAIUse })
  }

  func testRepairScanCrossesCursorPageAndRejectsInvalidBudgets() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let provider = OfflineRepairProvider()
    let service = KnowledgeLibraryService(
      rootURL: root,
      semanticEmbeddingService: KnowledgeSemanticEmbeddingService(providers: [provider]),
      searchCancellationCheck: { try Task.checkCancellation() })
    let database = try service.database()
    let record = makeRecord(title: "Paged repair", chunkCount: 513)
    try commit(record, into: database)
    let descriptor = provider.descriptor
    let needingRepair = try database.semanticIndexRecordsNeedingRepair(
      modelIdentifier: descriptor.modelIdentifier, expectedDimension: 2,
      expectedEncodingVersion: descriptor.encodingVersion)
    XCTAssertEqual(Set(needingRepair.map { $0.chunk.id }), Set(record.chunks.map(\.id)))
    XCTAssertEqual(needingRepair.count, 513)
    for (dimension, pageSize) in [(0, 5), (2, 0), (-1, -1)] {
      let page = try database.semanticIndexRepairScanPage(
        modelIdentifier: descriptor.modelIdentifier, expectedDimension: dimension,
        expectedEncodingVersion: descriptor.encodingVersion, afterChunkID: nil,
        maximumScannedRecords: pageSize)
      XCTAssertTrue(page.records.isEmpty)
      XCTAssertNil(page.nextChunkID)
    }
    service.scheduleSemanticBackfill(
      modelIdentifier: descriptor.modelIdentifier, expectedDimension: 2,
      expectedEncodingVersion: descriptor.encodingVersion)
    await scheduledBackfill(in: service, model: descriptor.modelIdentifier)?.value
    XCTAssertTrue(
      try database.semanticIndexRecordsNeedingRepair(
        modelIdentifier: descriptor.modelIdentifier, expectedDimension: 2,
        expectedEncodingVersion: descriptor.encodingVersion
      ).isEmpty)
    XCTAssertEqual(
      try database.semanticEmbeddingChunkIDsByModelIdentifier()[descriptor.modelIdentifier],
      Set(record.chunks.map(\.id)))
  }

  private func scheduledBackfill(in service: KnowledgeLibraryService, model: String) -> Task<
    Void, Never
  >? {
    service.semanticBackfillLock.lock()
    defer { service.semanticBackfillLock.unlock() }
    return service.semanticBackfillTasks[model]
  }

  func testPreparedStatementCacheFinalizeAllCleansUncachedStatements() throws {
    var handle: OpaquePointer?
    XCTAssertEqual(sqlite3_open(":memory:", &handle), SQLITE_OK)
    let db = try XCTUnwrap(handle)
    defer { sqlite3_close(db) }

    let cache = SQLitePreparedStatementCache(capacity: 8)
    let first = try cache.statement(for: "SELECT 1;", database: db)
    let overflow = try cache.statement(for: "SELECT 1;", database: db)
    XCTAssertNotEqual(first, overflow)
    cache.finalizeAll()
  }

  func testNestedFoldersSupportSubfoldersCycleRejectionDefaultRolesAndDeleteReparenting() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let parent = try database.createFolder(name: "AI 研究", defaultCorpusRole: .aiSearchable)
    let child = try database.createFolder(
      name: "Prompt 模板", parentID: parent.id, defaultCorpusRole: .core)
    let grandchild = try database.createFolder(name: "长文拆解", parentID: child.id)

    let record = makeRecord(title: "提示词拆解")
    try commit(record, into: database)
    try database.setFolder(child.id, documentID: record.document.id)

    // Reject self-parenting and cycle moves.
    XCTAssertThrowsError(
      try database.updateFolder(id: parent.id, parentID: parent.id, updateParent: true))
    XCTAssertThrowsError(
      try database.updateFolder(id: parent.id, parentID: grandchild.id, updateParent: true)
    ) { error in
      guard let libError = error as? KnowledgeLibraryError, case .invalidFolderHierarchy = libError
      else { return XCTFail("Expected invalidFolderHierarchy, got \(error)") }
    }

    // Rename preserves hierarchy and default corpus role.
    let renamed = try database.renameFolder(id: child.id, name: "Prompt 精选")
    XCTAssertEqual(renamed.parentID, parent.id)
    XCTAssertEqual(renamed.defaultCorpusRole, .core)

    // Deleting child reparents both grandchild folder and direct documents to parent.
    try database.deleteFolder(id: child.id)
    let remaining = try database.folders()
    XCTAssertEqual(remaining.first(where: { $0.id == grandchild.id })?.parentID, parent.id)
    XCTAssertEqual(try database.document(id: record.document.id)?.folderID, parent.id)

    // Atomic 3-tier corpus role update toggles remote AI and pin state together.
    try database.setCorpusRole(.core, documentIDs: [record.document.id])
    XCTAssertEqual(try database.document(id: record.document.id)?.allowsRemoteAIUse, true)
    XCTAssertTrue(try database.pinnedDocumentIDs().contains(record.document.id))

    try database.setCorpusRole(.aiSearchable, documentIDs: [record.document.id])
    XCTAssertEqual(try database.document(id: record.document.id)?.allowsRemoteAIUse, true)
    XCTAssertFalse(try database.pinnedDocumentIDs().contains(record.document.id))

    try database.setCorpusRole(.personal, documentIDs: [record.document.id])
    XCTAssertEqual(try database.document(id: record.document.id)?.allowsRemoteAIUse, false)
    XCTAssertFalse(try database.pinnedDocumentIDs().contains(record.document.id))
  }

  @MainActor
  func testKnowledgeStoreNestedFolderCountsScopeFilteringAndCorpusRoles() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    await store.reload()

    let createdParent = await store.createFolder(
      name: "技术资料", parentID: nil, defaultCorpusRole: .aiSearchable)
    let parent = try XCTUnwrap(createdParent)
    let createdChild = await store.createFolder(
      name: "SwiftUI", parentID: parent.id, defaultCorpusRole: .core)
    let child = try XCTUnwrap(createdChild)
    let createdNote = await store.createQuickNote(inFolderID: child.id)
    let note = try XCTUnwrap(createdNote)

    // Inherited folder default role (.core) automatically authorizes and pins the new note.
    let storedDoc = try XCTUnwrap(store.documents.first { $0.id == note.id })
    XCTAssertEqual(storedDoc.folderID, child.id)
    XCTAssertEqual(store.corpusRole(for: storedDoc), .core)

    let snapshot = store.navigationSnapshot(savedCollections: [])
    XCTAssertEqual(snapshot.documentCount(forFolderID: parent.id), 1)
    XCTAssertEqual(snapshot.documentCount(forFolderID: child.id), 1)
    XCTAssertEqual(snapshot.documentCount(for: .core), 1)

    // Selecting parent folder includes descendant subfolder documents.
    store.setFolderScope(.folder(parent.id))
    XCTAssertEqual(store.visibleDocuments.map(\.id), [note.id])

    // Kind filter filters visible documents cleanly.
    store.setKindFilter(.webpage)
    XCTAssertTrue(store.visibleDocuments.isEmpty)
    store.setKindFilter(.note)
    XCTAssertEqual(store.visibleDocuments.map(\.id), [note.id])

    // Corpus role scope matches .core and updates when changed to .personal.
    store.setKindFilter(.all)
    store.setFolderScope(.corpusRole(.core))
    XCTAssertEqual(store.visibleDocuments.map(\.id), [note.id])
    await store.setCorpusRole(.personal, documentID: note.id)
    XCTAssertTrue(store.visibleDocuments.isEmpty)
  }

  func testEmptyDocumentIDScopeReturnsEmptyAndMixedCJKSearchMatchesAllTerms() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let swiftOnly = makeRecordWithContent(
      title: "Swift 入门", content: "Swift 基础语法与值类型教程。")
    let swiftConcurrency = makeRecordWithContent(
      title: "Swift 并发实战", content: "深入解析 Swift 异步任务与并发隔离模型。")
    let cjkContinuous = makeRecordWithContent(
      title: "存储原理", content: "苹果数据库架构设计与本地索引实践。")
    try commit(swiftOnly, into: database)
    try commit(swiftConcurrency, into: database)
    try commit(cjkContinuous, into: database)

    // Non-nil empty scope must return zero matches instead of falling back to the entire library.
    XCTAssertTrue(
      try database.search(query: "Swift", limit: 10, onlyRemoteAIAllowed: false, documentIDs: [])
        .isEmpty
    )

    // Continuous CJK substring query matches via LIKE fallback.
    let dbHits = try database.search(
      query: "数据库", limit: 10, onlyRemoteAIAllowed: false, documentIDs: nil)
    XCTAssertEqual(dbHits.map(\.document.id), [cjkContinuous.document.id])

    // Mixed ASCII + CJK multi-term query preserves the CJK constraint instead of dropping it.
    let mixedHits = try database.search(
      query: "Swift 并发", limit: 10, onlyRemoteAIAllowed: false, documentIDs: nil)
    XCTAssertEqual(mixedHits.map(\.document.id), [swiftConcurrency.document.id])
  }

  func testOCRReadingOrderClustersLinesTransitivelyWithoutSortViolation() {
    struct BoxItem: Equatable {
      let label: String
      let box: CGRect
    }
    let items = [
      BoxItem(label: "line1-right", box: CGRect(x: 0.6, y: 0.495, width: 0.2, height: 0.02)),
      BoxItem(label: "line1-mid", box: CGRect(x: 0.35, y: 0.505, width: 0.2, height: 0.02)),
      BoxItem(label: "line1-left", box: CGRect(x: 0.1, y: 0.515, width: 0.2, height: 0.02)),
      BoxItem(label: "line2-right", box: CGRect(x: 0.5, y: 0.2, width: 0.2, height: 0.02)),
      BoxItem(label: "line2-left", box: CGRect(x: 0.1, y: 0.205, width: 0.2, height: 0.02)),
    ]
    let ordered = KnowledgeOCRReadingOrder.ordered(
      items,
      minimumLineTolerance: 0.02,
      boundingBox: \.box
    )
    XCTAssertEqual(
      ordered.map(\.label),
      ["line1-left", "line1-mid", "line1-right", "line2-left", "line2-right"]
    )
  }

  func testSchemaV15AlignsFTSRowIDsScopedSemanticRecordsAndStripsContextPrefixes() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let first = makeRecordWithContent(
      title: "Swift 并发指南",
      content: "深入理解 Actor 隔离与结构化并发。"
    )
    let second = makeRecordWithContent(
      title: "SQLite 索引调优",
      content: "通过覆盖索引和短路径 EXISTS 消除全表扫描。"
    )
    try commit(first, into: database)
    try commit(second, into: database)

    let scoped = try database.semanticIndexRecords(documentIDs: [first.document.id])
    XCTAssertEqual(Set(scoped.map(\.document.id)), [first.document.id])

    let contextQuery = "标题：Swift\n正文上下文：Actor 隔离"
    let contextHits = try database.search(
      query: contextQuery,
      limit: 10,
      onlyRemoteAIAllowed: false
    )
    XCTAssertEqual(contextHits.map(\.document.id), [first.document.id])

    try database.updateMetadata(
      documentID: first.document.id,
      metadata: KnowledgeDocumentMetadata(
        kind: first.document.kind,
        title: "Swift 6 并发指南",
        authors: ["Alice"],
        language: "zh-Hans",
        summary: "并发总结",
        tags: ["Swift"]
      )
    )
    _ = try database.deleteDocument(id: second.document.id)

    let mismatchedCount = try database.withLock {
      try database.scalarIntUnlocked(
        """
        SELECT COUNT(*) FROM knowledge_chunks_fts f
        LEFT JOIN knowledge_chunks c ON c.rowid = f.rowid AND c.id = f.chunk_id
        WHERE c.rowid IS NULL;
        """
      )
    }
    XCTAssertEqual(mismatchedCount, 0)
    let updatedHits = try database.search(
      query: "Swift 6",
      limit: 10,
      onlyRemoteAIAllowed: false
    )
    XCTAssertEqual(updatedHits.map(\.document.id), [first.document.id])
  }

  func testDynamicEmbeddingDeletesUseUncachedStatementsAndPreserveSelectedModels() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let first = makeRecord(title: "Alpha")
    let second = makeRecord(title: "Beta")
    try commit(first, into: database)
    try commit(second, into: database)

    func makeEmbedding(_ record: KnowledgeDatabaseImportRecord, model: String)
      -> KnowledgeChunkEmbedding
    {
      KnowledgeChunkEmbedding(
        chunkID: record.chunks[0].id,
        revisionID: record.revision.id,
        vector: KnowledgeSemanticVector(
          modelIdentifier: model, values: [1, 0], minimumSimilarity: 0))
    }

    try database.upsertSemanticEmbeddings([
      makeEmbedding(first, model: "model-keep"),
      makeEmbedding(first, model: "model-drop"),
      makeEmbedding(second, model: "model-keep"),
      makeEmbedding(second, model: "model-drop"),
    ])

    try database.replaceSemanticEmbeddings(
      documentIDs: [first.document.id, second.document.id],
      embeddings: [],
      preservingModelIdentifiers: ["model-keep"]
    )
    let afterDelete = try database.semanticEmbeddingChunkIDsByModelIdentifier()
    XCTAssertEqual(afterDelete["model-keep"]?.count, 2)
    XCTAssertNil(afterDelete["model-drop"])

    try database.replaceAllSemanticEmbeddings(
      [makeEmbedding(first, model: "model-new")],
      preservingModelIdentifiers: ["model-keep"]
    )
    let afterReplace = try database.semanticEmbeddingChunkIDsByModelIdentifier()
    XCTAssertEqual(afterReplace["model-keep"]?.count, 2)
    XCTAssertEqual(afterReplace["model-new"]?.count, 1)
  }

  func testMixedCJKSearchPropagatesTaskCancellationInsteadOfSwallowingIt() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let record = makeRecordWithContent(
      title: "中文知识条目",
      content: "Swift 并发和中文搜索示例"
    )
    try commit(record, into: database)
    let ftsResults = try database.search(
      query: "Swift",
      limit: 10,
      onlyRemoteAIAllowed: false
    )
    XCTAssertFalse(ftsResults.isEmpty)

    let cancelledTask = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try database.preferredMixedCJKSearchResults(
        ftsResults: ftsResults,
        query: "Swift 未命中中文词",
        limit: 10,
        onlyRemoteAIAllowed: false,
        documentIDs: nil
      )
    }

    do {
      _ = try await cancelledTask.value
      XCTFail("Expected CancellationError to propagate from preferredMixedCJKSearchResults")
    } catch is CancellationError {
      // Expected: cancelled mixed-CJK narrowing must propagate CancellationError.
    }
  }

  private func makeRecordWithContent(title: String, content: String)
    -> KnowledgeDatabaseImportRecord
  {
    let documentID = UUID()
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let revision = KnowledgeDocumentRevision(
      documentID: documentID, originalContentHash: "orig-\(title)",
      normalizedContentHash: "norm-\(title)", parserVersion: 1, importedAt: date,
      normalizedStorageReference: "normalized/\(documentID.uuidString).txt")
    let document = KnowledgeDocument(
      id: documentID, kind: .article, title: title,
      importedAt: date, updatedAt: date, currentRevisionID: revision.id)
    let chunk = KnowledgeChunk(
      documentID: documentID, revisionID: revision.id, ordinal: 0,
      content: content, tokenEstimate: 10, contentHash: "chunk-\(title)")
    return .init(document: document, revision: revision, chunks: [chunk], embeddings: [])
  }

  private struct OfflineRepairProvider: KnowledgeSemanticEmbeddingProvider {
    let descriptor = KnowledgeSemanticEmbeddingDescriptor(
      modelIdentifier: "offline-repair-fixture", dimension: 2, minimumSimilarity: 0,
      maximumTokenCount: 64, weightsVersion: "fixture", preprocessingVersion: "fixture")

    func vector(for input: KnowledgeSemanticEmbeddingInput) -> KnowledgeSemanticVector? {
      KnowledgeSemanticVector(
        modelIdentifier: descriptor.modelIdentifier, values: [1, 1],
        minimumSimilarity: 0, encodingVersion: descriptor.encodingVersion)
    }
  }

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func makeRecord(title: String, chunkCount: Int = 1) -> KnowledgeDatabaseImportRecord {
    let documentID = UUID()
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let revision = KnowledgeDocumentRevision(
      documentID: documentID, originalContentHash: "original-\(title)",
      normalizedContentHash: "normalized-\(title)", parserVersion: 1, importedAt: date,
      normalizedStorageReference: "normalized/\(documentID.uuidString).txt")
    let document = KnowledgeDocument(
      id: documentID, kind: .article, title: title,
      importedAt: date, updatedAt: date, currentRevisionID: revision.id)
    let chunks = (0..<chunkCount).map { index in
      KnowledgeChunk(
        documentID: documentID, revisionID: revision.id, ordinal: index,
        content: "Offline searchable fixture \(index)", tokenEstimate: 5,
        contentHash: "chunk-\(index)")
    }
    return .init(document: document, revision: revision, chunks: chunks, embeddings: [])
  }

  private func commit(_ record: KnowledgeDatabaseImportRecord, into database: KnowledgeDatabase)
    throws
  {
    try database.commit(
      document: record.document, revision: record.revision,
      chunks: record.chunks, embeddings: record.embeddings)
  }
}
