import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeDatabaseBoundaryCoverageTests: XCTestCase {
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
