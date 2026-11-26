import Foundation
import SQLite3
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeSemanticIndexContractTests: XCTestCase {
  func testSemanticSearchExcludesWrongEncodingAndMissingInputHash() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("semantic-index-contract-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceURL = rootURL.appendingPathComponent("source.md")
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    try "# 本地检索\n\n中文技术资料的语义索引。".write(
      to: sourceURL,
      atomically: true,
      encoding: .utf8
    )
    let service = KnowledgeLibraryService(rootURL: rootURL.appendingPathComponent("library"))
    _ = try await service.commit(try await service.makeImportPreview(sourceURL: sourceURL))
    let database = try service.database()
    let record = try XCTUnwrap(database.semanticIndexRecords().first)
    let queryVector = try XCTUnwrap(
      service.semanticEmbeddingService.vector(
        for: record.searchableText,
        modelIdentifier: KnowledgeSemanticEmbeddingService.fallbackModelIdentifier,
        role: .query
      ))

    XCTAssertFalse(
      try database.semanticSearch(
        queryVector: queryVector,
        limit: 5,
        onlyRemoteAIAllowed: false
      ).isEmpty)

    try database.execute(
      "UPDATE knowledge_chunk_embeddings SET encoding_version = 'obsolete-contract';"
    )
    XCTAssertTrue(
      try database.semanticSearch(
        queryVector: queryVector,
        limit: 5,
        onlyRemoteAIAllowed: false
      ).isEmpty)

    try database.execute(
      "UPDATE knowledge_chunk_embeddings SET encoding_version = 'features-v2', input_hash = '';"
    )
    XCTAssertTrue(
      try database.semanticSearch(
        queryVector: queryVector,
        limit: 5,
        onlyRemoteAIAllowed: false
      ).isEmpty)
  }

  func testFolderLabelWritesKeepWarmIndexWithoutHidingSecurityOrRevisionChanges() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("semantic-folder-cache-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    let sourceURL = rootURL.appendingPathComponent("source.md")
    try "# 本地检索\n\n中文技术资料的语义索引。".write(
      to: sourceURL, atomically: true, encoding: .utf8)
    let service = KnowledgeLibraryService(rootURL: rootURL.appendingPathComponent("library"))
    _ = try await service.commit(try await service.makeImportPreview(sourceURL: sourceURL))
    let database = try service.database()
    let record = try XCTUnwrap(database.semanticIndexRecords().first)
    let vector = try XCTUnwrap(
      service.semanticEmbeddingService.vector(
        for: record.searchableText,
        modelIdentifier: KnowledgeSemanticEmbeddingService.fallbackModelIdentifier,
        role: .query))
    try database.execute("UPDATE knowledge_documents SET allows_ai_use = 1;")
    let initial = try database.semanticSearch(
      queryVector: vector, limit: 5, onlyRemoteAIAllowed: true)
    XCTAssertFalse(initial.isEmpty)
    let buildCount = database.semanticFlatVectorIndexBuildCount
    let folder = try database.createFolder(name: "Research")
    _ = try database.renameFolder(id: folder.id, name: "Renamed")
    let afterRename = try database.semanticSearch(
      queryVector: vector, limit: 5, onlyRemoteAIAllowed: true)
    XCTAssertEqual(afterRename.map(\.chunk.id), initial.map(\.chunk.id))
    XCTAssertEqual(database.semanticFlatVectorIndexBuildCount, buildCount)

    // An unrelated label write must never bless a previously stale snapshot.
    let mutations = [
      "allows_ai_use = 0",
      "allows_local_semantic_index = 0",
      "is_archived = 1",
      "current_revision_id = 'obsolete-revision'",
    ]
    for (index, mutation) in mutations.enumerated() {
      try database.execute("UPDATE knowledge_documents SET \(mutation);")
      _ = try database.renameFolder(id: folder.id, name: "Folder \(index)")
      let results = try database.semanticSearch(
        queryVector: vector, limit: 5, onlyRemoteAIAllowed: true)
      XCTAssertTrue(results.isEmpty, mutation)
      try database.execute(
        "UPDATE knowledge_documents SET allows_ai_use = 1, allows_local_semantic_index = 1, "
          + "is_archived = 0, current_revision_id = '\(record.chunk.revisionID.uuidString)';")
      let restored = try database.semanticSearch(
        queryVector: vector, limit: 5, onlyRemoteAIAllowed: true)
      XCTAssertFalse(restored.isEmpty, mutation)
    }
    XCTAssertEqual(database.semanticFlatVectorIndexBuildCount, buildCount + mutations.count * 2)
  }

  func testRepairScanCursorAdvancesAcrossMixedPagesAndMetadataUpdates() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("semantic-repair-page-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    let sourceA = rootURL.appendingPathComponent("source-a.md")
    let sourceB = rootURL.appendingPathComponent("source-b.md")
    try "# A\n\n需要修复的分页正文。".write(to: sourceA, atomically: true, encoding: .utf8)
    try "# B\n\n完整索引分页正文。".write(to: sourceB, atomically: true, encoding: .utf8)
    let service = KnowledgeLibraryService(
      rootURL: rootURL.appendingPathComponent("library")
    )
    let importA = try await service.commit(
      try await service.makeImportPreview(sourceURL: sourceA)
    )
    let importB = try await service.commit(
      try await service.makeImportPreview(sourceURL: sourceB)
    )
    let database = try service.database()
    let documentA = try XCTUnwrap(
      database.document(id: try XCTUnwrap(importA.documentIDs.first))
    )
    let documentB = try XCTUnwrap(
      database.document(id: try XCTUnwrap(importB.documentIDs.first))
    )
    let stableChunkIDs = try (1...30).map { index in
      try XCTUnwrap(
        UUID(uuidString: "00000000-0000-0000-0000-\(String(format: "%012d", index))")
      )
    }

    for (index, chunkID) in stableChunkIDs.enumerated() {
      let document = index < 24 ? documentB : documentA
      try database.execute(
        """
        INSERT INTO knowledge_chunks (
          id, document_id, revision_id, ordinal, content, token_estimate, content_hash
        ) VALUES (
          '\(chunkID.uuidString)', '\(document.id.uuidString)',
          '\(document.currentRevisionID.uuidString)', \(index),
          'cursor chunk \(index)', 2, 'cursor-hash-\(index)'
        );
        """
      )
    }

    let indexedRecords = Dictionary(
      uniqueKeysWithValues: try database.semanticIndexRecords().map { ($0.chunk.id, $0) }
    )
    try database.upsertSemanticEmbeddings(
      try stableChunkIDs.prefix(24).map { chunkID in
        let record = try XCTUnwrap(indexedRecords[chunkID])
        let vector = try XCTUnwrap(
          service.semanticEmbeddingService.vector(
            for: record.searchableText,
            modelIdentifier: KnowledgeSemanticEmbeddingService.fallbackModelIdentifier
          )
        )
        return KnowledgeChunkEmbedding(
          chunkID: chunkID,
          revisionID: record.chunk.revisionID,
          vector: vector,
          inputHash: record.searchableTextHash
        )
      }
    )
    try database.execute(
      "UPDATE knowledge_documents SET updated_at = 1 WHERE id = '\(documentA.id.uuidString)';"
    )
    try database.execute(
      "UPDATE knowledge_documents SET updated_at = 2 WHERE id = '\(documentB.id.uuidString)';"
    )

    let first = try database.semanticIndexRepairScanPage(
      modelIdentifier: KnowledgeSemanticEmbeddingService.fallbackModelIdentifier,
      expectedDimension: 384,
      expectedEncodingVersion: "features-v2",
      afterChunkID: nil,
      maximumScannedRecords: 24
    )
    XCTAssertTrue(first.records.isEmpty)
    let cursor = try XCTUnwrap(first.nextChunkID)
    XCTAssertEqual(cursor, stableChunkIDs[23])

    // Changing a document timestamp after a full clean page must neither
    // reorder this cursor nor make the next page revisit it.
    try database.execute(
      "UPDATE knowledge_documents SET updated_at = 3 WHERE id = '\(documentA.id.uuidString)';"
    )

    let partial = try database.semanticIndexRepairScanPage(
      modelIdentifier: KnowledgeSemanticEmbeddingService.fallbackModelIdentifier,
      expectedDimension: 384,
      expectedEncodingVersion: "features-v2",
      afterChunkID: cursor,
      maximumScannedRecords: 24
    )
    XCTAssertEqual(partial.records.map(\.chunk.id), Array(stableChunkIDs.dropFirst(24)))
    XCTAssertNil(partial.nextChunkID, "the final page is shorter than 24 current chunks")

    try database.upsertSemanticEmbeddings(
      try semanticEmbeddings(for: partial.records, service: service)
    )
    let fullyRepaired = try database.semanticIndexRepairScanPage(
      modelIdentifier: KnowledgeSemanticEmbeddingService.fallbackModelIdentifier,
      expectedDimension: 384,
      expectedEncodingVersion: "features-v2",
      afterChunkID: nil,
      maximumScannedRecords: 24
    )
    XCTAssertTrue(fullyRepaired.records.isEmpty)
    let repairCursor = try XCTUnwrap(fullyRepaired.nextChunkID)
    let finished = try database.semanticIndexRepairScanPage(
      modelIdentifier: KnowledgeSemanticEmbeddingService.fallbackModelIdentifier,
      expectedDimension: 384,
      expectedEncodingVersion: "features-v2",
      afterChunkID: repairCursor,
      maximumScannedRecords: 24
    )
    XCTAssertTrue(finished.records.isEmpty)
    XCTAssertNil(finished.nextChunkID)

    try database.execute(
      """
      DELETE FROM knowledge_chunk_embeddings
      WHERE chunk_id IN ('\(stableChunkIDs[0].uuidString)', '\(stableChunkIDs[24].uuidString)');
      """
    )
    try database.execute(
      "UPDATE knowledge_documents SET is_archived = 1 WHERE id = '\(documentB.id.uuidString)';"
    )
    try database.execute(
      """
      UPDATE knowledge_documents
      SET allows_local_semantic_index = 0
      WHERE id = '\(documentA.id.uuidString)';
      """
    )
    let excluded = try database.semanticIndexRepairScanPage(
      modelIdentifier: KnowledgeSemanticEmbeddingService.fallbackModelIdentifier,
      expectedDimension: 384,
      expectedEncodingVersion: "features-v2",
      afterChunkID: nil,
      maximumScannedRecords: 24
    )
    XCTAssertTrue(excluded.records.isEmpty)
    XCTAssertNil(excluded.nextChunkID)
  }

  /// This is deliberately a plan contract rather than a timing threshold. A
  /// primary-key range means each later 24-row page starts at its cursor;
  /// SQLite does not rebuild the old cross-table `updated_at` ordering as the
  /// library grows from one page to five pages.
  func testRepairScanPlanUsesChunkPrimaryKeyRangeWithoutTemporarySort() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("semantic-repair-plan-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceURL = rootURL.appendingPathComponent("source.md")
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    try "# 查询计划\n\n稳定主键分页。".write(
      to: sourceURL,
      atomically: true,
      encoding: .utf8
    )
    let service = KnowledgeLibraryService(
      rootURL: rootURL.appendingPathComponent("library", isDirectory: true)
    )
    _ = try await service.commit(try await service.makeImportPreview(sourceURL: sourceURL))

    let plan = try querySQLitePlanDetails(
      "EXPLAIN QUERY PLAN \(KnowledgeDatabase.semanticIndexRepairScanPageSQL)",
      at: rootURL.appendingPathComponent("library/library.sqlite")
    )

    XCTAssertFalse(
      plan.contains { $0.localizedCaseInsensitiveContains("USE TEMP B-TREE FOR ORDER BY") },
      "keyset pages must not repeat a cross-table sort: \(plan)"
    )
    XCTAssertTrue(
      plan.contains {
        $0.contains("knowledge_chunks") && $0.localizedCaseInsensitiveContains("id>?")
      },
      "the repair page must seek from the stable chunk primary-key cursor: \(plan)"
    )
  }

  private func querySQLitePlanDetails(_ sql: String, at fileURL: URL) throws -> [String] {
    var handle: OpaquePointer?
    guard
      sqlite3_open_v2(
        fileURL.path,
        &handle,
        SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX,
        nil
      ) == SQLITE_OK, let handle
    else {
      defer { if let handle { sqlite3_close(handle) } }
      throw sqliteError(handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed")
    }
    defer { sqlite3_close(handle) }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
      throw sqliteError(String(cString: sqlite3_errmsg(handle)))
    }
    defer { sqlite3_finalize(statement) }
    var details: [String] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      if let detail = sqlite3_column_text(statement, 3) {
        details.append(String(cString: detail))
      }
    }
    return details
  }

  private func semanticEmbeddings(
    for records: [KnowledgeSemanticIndexRecord],
    service: KnowledgeLibraryService
  ) throws -> [KnowledgeChunkEmbedding] {
    try records.map { record in
      let vector = try XCTUnwrap(
        service.semanticEmbeddingService.vector(
          for: record.searchableText,
          modelIdentifier: KnowledgeSemanticEmbeddingService.fallbackModelIdentifier
        )
      )
      return KnowledgeChunkEmbedding(
        chunkID: record.chunk.id,
        revisionID: record.chunk.revisionID,
        vector: vector,
        inputHash: record.searchableTextHash
      )
    }
  }

  private func sqliteError(_ message: String) -> NSError {
    NSError(
      domain: "KnowledgeSemanticIndexContractTests.SQLite",
      code: 1,
      userInfo: [NSLocalizedDescriptionKey: message]
    )
  }
}
