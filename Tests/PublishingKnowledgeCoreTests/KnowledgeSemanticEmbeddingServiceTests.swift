import Foundation
import SQLite3
import XCTest
import os

@testable import PublishingKnowledgeCore

final class KnowledgeSemanticEmbeddingServiceTests: XCTestCase {
  private struct RoleAwareProvider: KnowledgeSemanticEmbeddingProvider {
    let descriptor = KnowledgeSemanticEmbeddingDescriptor(
      modelIdentifier: "test-role-aware",
      dimension: 2,
      minimumSimilarity: 0,
      maximumTokenCount: 16,
      weightsVersion: "test",
      artifactDigest: "fixture",
      preprocessingVersion: "fixture",
      queryInstruction: "query only"
    )

    func vector(for input: KnowledgeSemanticEmbeddingInput) -> KnowledgeSemanticVector? {
      KnowledgeSemanticVector(
        modelIdentifier: descriptor.modelIdentifier,
        values: input.role == .query ? [1, 0] : [0, 1],
        minimumSimilarity: 0,
        encodingVersion: descriptor.encodingVersion
      )
    }
  }

  private struct FailingProvider: KnowledgeSemanticEmbeddingProvider {
    let descriptor = KnowledgeSemanticEmbeddingDescriptor(
      modelIdentifier: "test-unavailable",
      dimension: 2,
      minimumSimilarity: 0,
      maximumTokenCount: 16,
      weightsVersion: "test",
      preprocessingVersion: "fixture"
    )

    func vector(for input: KnowledgeSemanticEmbeddingInput) -> KnowledgeSemanticVector? { nil }
  }

  func testProviderReceivesDistinctQueryAndPassageRolesWhileFallbackRemainsAvailable() throws {
    let service = KnowledgeSemanticEmbeddingService(providers: [RoleAwareProvider()])
    let query = try XCTUnwrap(
      service.vector(
        for: "same text", modelIdentifier: "test-role-aware", role: .query
      ))
    let passage = try XCTUnwrap(
      service.vector(
        for: "same text", modelIdentifier: "test-role-aware", role: .passage
      ))
    XCTAssertEqual(query.values, [1, 0])
    XCTAssertEqual(passage.values, [0, 1])
    XCTAssertNotNil(service.vector(for: "same text", modelIdentifier: "local-semantic-hash-v2"))
  }

  func testProviderFailureFallsBackAndDescriptorFingerprintIncludesInferenceContract() {
    let first = KnowledgeSemanticEmbeddingDescriptor(
      modelIdentifier: "same", dimension: 2, minimumSimilarity: 0,
      maximumTokenCount: 8, weightsVersion: "w", artifactDigest: "one",
      preprocessingVersion: "p", poolingVersion: "mean", normalizationVersion: "l2",
      precisionVersion: "f32", queryInstruction: "question"
    )
    let changed = KnowledgeSemanticEmbeddingDescriptor(
      modelIdentifier: "same", dimension: 2, minimumSimilarity: 0,
      maximumTokenCount: 8, weightsVersion: "w", artifactDigest: "two",
      preprocessingVersion: "p", poolingVersion: "cls", normalizationVersion: "l2",
      precisionVersion: "f32", queryInstruction: "question v2"
    )
    let service = KnowledgeSemanticEmbeddingService(providers: [FailingProvider()])
    XCTAssertEqual(service.vectors(for: "本地回退").map(\.modelIdentifier), ["local-semantic-hash-v2"])
    XCTAssertNotEqual(first.encodingVersion, changed.encodingVersion)
  }
  func testDoesNotSynchronouslyLoadUnpreparedContextualModel() {
    let vectors = KnowledgeSemanticEmbeddingService().vectors(
      for: "本地资料库通过混合检索找到相关章节"
    )

    XCTAssertTrue(vectors.contains { $0.modelIdentifier == "local-semantic-hash-v2" })
    XCTAssertFalse(vectors.contains { $0.modelIdentifier.hasPrefix("apple-contextual-") })
    XCTAssertFalse(vectors.contains { $0.modelIdentifier.hasPrefix("apple-sentence-zh") })
  }

  func testFallbackVectorIsFiniteNormalizedAndStableDimension() throws {
    let vector = try XCTUnwrap(
      KnowledgeSemanticEmbeddingService()
        .vector(for: "本地知识检索与写作工作流", modelIdentifier: "local-semantic-hash-v2")
    )

    XCTAssertEqual(vector.values.count, 384)
    XCTAssertTrue(vector.values.allSatisfy(\.isFinite))
    let squaredMagnitude = vector.values.reduce(Double.zero) {
      $0 + Double($1) * Double($1)
    }
    XCTAssertEqual(squaredMagnitude, 1, accuracy: 0.000_1)
    XCTAssertEqual(vector.minimumSimilarity, 0.16)
  }

  func testFallbackVectorDoesNotInjectHandwrittenConceptAliases() throws {
    let service = KnowledgeSemanticEmbeddingService()
    let cost = try XCTUnwrap(
      service.vector(for: "成本", modelIdentifier: "local-semantic-hash-v2")
    )
    let budget = try XCTUnwrap(
      service.vector(for: "预算", modelIdentifier: "local-semantic-hash-v2")
    )

    let similarity = zip(cost.values, budget.values).reduce(Float.zero) {
      $0 + ($1.0 * $1.1)
    }
    XCTAssertLessThan(
      abs(similarity),
      0.5,
      "Lexically unrelated aliases must not receive a shared handcrafted concept feature."
    )
  }

  func testBlankInputProducesNoVectorsAndHealthProbeUsesFallbackModel() {
    let service = KnowledgeSemanticEmbeddingService()

    XCTAssertTrue(service.vectors(for: " \n\t ").isEmpty)
    XCTAssertEqual(
      service.availableModelDimensions(for: ["", " \n "])["local-semantic-hash-v2"],
      384
    )
  }

  func testContextualMeanV2IdentifierAvailabilityAndVectorNormalization() {
    let service = KnowledgeSemanticEmbeddingService()

    XCTAssertEqual(
      service.availability(forStoredModelIdentifier: "apple-contextual-bert-r1-mean-v2"),
      .temporarilyUnavailable
    )
    XCTAssertEqual(
      service.availability(forStoredModelIdentifier: "apple-contextual-bert-r1-mean-v1"),
      .temporarilyUnavailable
    )
    XCTAssertEqual(
      service.availability(forStoredModelIdentifier: "retired-custom-model-v1"),
      .retired
    )
    XCTAssertEqual(service.encodingVersion(for: "local-semantic-hash-v2"), "features-v2")
    XCTAssertNil(service.encodingVersion(for: "apple-contextual-bert-r1-mean-v2"))

    let pooled = KnowledgeSemanticVector(
      modelIdentifier: "apple-contextual-bert-r1-mean-v2",
      values: [3, 4],
      minimumSimilarity: 0.3
    )
    XCTAssertFalse(pooled.isEmpty)
    XCTAssertEqual(pooled.values[0], 0.6, accuracy: 0.000_1)
    XCTAssertEqual(pooled.values[1], 0.8, accuracy: 0.000_1)

    let zero = KnowledgeSemanticVector(
      modelIdentifier: "apple-contextual-bert-r1-mean-v2",
      values: [0, 0],
      minimumSimilarity: 0.3
    )
    XCTAssertTrue(zero.isEmpty)

    service.prepareContextualModelIfNeeded(for: "Local contextual embedding preparation")
  }

  func testVectorFastPathAvoidsRunningUnrequestedProviders() {
    final class CountingProvider: KnowledgeSemanticEmbeddingProvider, Sendable {
      let descriptor: KnowledgeSemanticEmbeddingDescriptor
      let callCount = OSAllocatedUnfairLock(initialState: 0)

      init(modelIdentifier: String) {
        descriptor = KnowledgeSemanticEmbeddingDescriptor(
          modelIdentifier: modelIdentifier,
          dimension: 2,
          minimumSimilarity: 0,
          maximumTokenCount: 16,
          weightsVersion: "test",
          artifactDigest: "fixture",
          preprocessingVersion: "fixture"
        )
      }

      func vector(for input: KnowledgeSemanticEmbeddingInput) -> KnowledgeSemanticVector? {
        callCount.withLock { $0 += 1 }
        return KnowledgeSemanticVector(
          modelIdentifier: descriptor.modelIdentifier,
          values: [1, 0],
          minimumSimilarity: 0,
          encodingVersion: descriptor.encodingVersion
        )
      }
    }

    let providerA = CountingProvider(modelIdentifier: "counting-provider-a")
    let providerB = CountingProvider(modelIdentifier: "counting-provider-b")
    let service = KnowledgeSemanticEmbeddingService(providers: [providerA, providerB])

    let fallback = service.vector(
      for: "Local privacy-first search",
      modelIdentifier: KnowledgeSemanticEmbeddingService.fallbackModelIdentifier,
      role: .query
    )
    XCTAssertNotNil(fallback)
    XCTAssertEqual(providerA.callCount.withLock { $0 }, 0)
    XCTAssertEqual(providerB.callCount.withLock { $0 }, 0)

    let fromA = service.vector(
      for: "Local privacy-first search",
      modelIdentifier: "counting-provider-a",
      role: .passage
    )
    XCTAssertEqual(fromA?.modelIdentifier, "counting-provider-a")
    XCTAssertEqual(providerA.callCount.withLock { $0 }, 1)
    XCTAssertEqual(providerB.callCount.withLock { $0 }, 0)

    XCTAssertNil(service.vector(for: "   ", modelIdentifier: "counting-provider-a"))
    XCTAssertNil(
      service.vector(for: "Local privacy-first search", modelIdentifier: "nonexistent-model-id")
    )
  }

  func testSQLitePreparedStatementCacheProtectsActiveStatementsAndHandlesOverflow() throws {
    var handle: OpaquePointer?
    XCTAssertEqual(sqlite3_open(":memory:", &handle), SQLITE_OK)
    let db = try XCTUnwrap(handle)
    defer { sqlite3_close(db) }

    let cache = SQLitePreparedStatementCache(capacity: 8)
    defer { cache.finalizeAll() }

    // 1. Re-entrant checkout of the same SQL keeps the active statement intact.
    let outer = try cache.statement(for: "SELECT 1;", database: db)
    XCTAssertEqual(sqlite3_step(outer), SQLITE_ROW)
    let inner = try cache.statement(for: "SELECT 1;", database: db)
    XCTAssertNotEqual(outer, inner)
    XCTAssertEqual(sqlite3_step(inner), SQLITE_ROW)
    cache.reset(inner)
    XCTAssertEqual(sqlite3_column_int(outer, 0), 1)
    cache.reset(outer)

    // 2. Eviction skips an active statement and evicts an idle statement instead.
    let pinned = try cache.statement(for: "SELECT 100;", database: db)
    XCTAssertEqual(sqlite3_step(pinned), SQLITE_ROW)
    for index in 2...8 {
      let idle = try cache.statement(for: "SELECT \(index);", database: db)
      cache.reset(idle)
    }
    let ninth = try cache.statement(for: "SELECT 9;", database: db)
    XCTAssertEqual(sqlite3_step(ninth), SQLITE_ROW)
    XCTAssertEqual(sqlite3_column_int(pinned, 0), 100)
    cache.reset(ninth)
    cache.reset(pinned)

    // 3. All-active overflow falls back to an uncached statement cleaned up cleanly.
    var active: [OpaquePointer] = []
    for index in 200..<208 {
      active.append(try cache.statement(for: "SELECT \(index);", database: db))
    }
    let overflow = try cache.statement(for: "SELECT 999;", database: db)
    XCTAssertEqual(sqlite3_step(overflow), SQLITE_ROW)
    XCTAssertEqual(sqlite3_column_int(overflow, 0), 999)
    cache.reset(overflow)
    for statement in active {
      cache.reset(statement)
    }

    // 4. Uncached helper and error paths.
    let uncached = try cache.prepareUncached(for: "SELECT 42;", database: db)
    XCTAssertEqual(sqlite3_step(uncached), SQLITE_ROW)
    XCTAssertEqual(sqlite3_column_int(uncached, 0), 42)
    sqlite3_finalize(uncached)
    XCTAssertThrowsError(try cache.prepareUncached(for: "SELECT 1;", database: nil))
    XCTAssertThrowsError(try cache.prepareUncached(for: "SELECT FROM;", database: db))
  }

  func testRepairSemanticVectorsDoesNotHoldBackfillLockAcrossSlowEmbeddingProvider() async throws {
    final class BlockingProvider: KnowledgeSemanticEmbeddingProvider, Sendable {
      let descriptor = KnowledgeSemanticEmbeddingDescriptor(
        modelIdentifier: "slow-repair-provider",
        dimension: 2,
        minimumSimilarity: 0,
        maximumTokenCount: 16,
        weightsVersion: "test",
        artifactDigest: "fixture",
        preprocessingVersion: "fixture"
      )
      let entered = DispatchSemaphore(value: 0)
      let release = DispatchSemaphore(value: 0)
      let blockNextPassage = OSAllocatedUnfairLock(initialState: false)

      func vector(for input: KnowledgeSemanticEmbeddingInput) -> KnowledgeSemanticVector? {
        if input.role == .passage, blockNextPassage.withLock({ $0 }) {
          entered.signal()
          _ = release.wait(timeout: .now() + 5)
        }
        return KnowledgeSemanticVector(
          modelIdentifier: descriptor.modelIdentifier,
          values: [1, 0],
          minimumSimilarity: 0,
          encodingVersion: descriptor.encodingVersion
        )
      }
    }

    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("knowledge-lock-free-repair-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let provider = BlockingProvider()
    let service = KnowledgeLibraryService(
      rootURL: tempDir,
      semanticEmbeddingService: KnowledgeSemanticEmbeddingService(providers: [provider]),
      searchCancellationCheck: { try Task.checkCancellation() }
    )
    let saved = try service.createNote(
      KnowledgeNote(
        title: "Lock Contention Note",
        markdown: "Body text to embed without holding semanticBackfillLock."
      )
    )
    provider.blockNextPassage.withLock { $0 = true }

    let repairTask = Task.detached {
      try await service.repairSemanticVectors(documentIDs: [saved.id])
    }
    XCTAssertEqual(provider.entered.wait(timeout: .now() + 5), .success)

    let database = try service.database()
    let fallbackQuery = try XCTUnwrap(
      KnowledgeSemanticEmbeddingService().vector(
        for: "Lock",
        modelIdentifier: KnowledgeSemanticEmbeddingService.fallbackModelIdentifier,
        role: .query
      )
    )
    let start = ContinuousClock.now
    try service.ensureSemanticIndex(for: fallbackQuery, database: database)
    XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))

    provider.release.signal()
    let report = try await repairTask.value
    XCTAssertEqual(report.scannedChunkCount, 1)
  }

  func testFlatVectorIndexTopKSimilarRowsMatchesScalarSimilarityAcrossMultipleChunks() throws {
    XCTAssertTrue(
      KnowledgeSemanticVectorStorage.isValidStoredSemanticVector(
        [1, 0, 0, 0], expectedDimension: 4)
    )
    XCTAssertFalse(
      KnowledgeSemanticVectorStorage.isValidStoredSemanticVector(
        [0, 0, 0, 0], expectedDimension: 4)
    )
    XCTAssertFalse(
      KnowledgeSemanticVectorStorage.isValidStoredSemanticVector(
        [.nan, 1, 0, 0], expectedDimension: 4)
    )
    XCTAssertFalse(
      KnowledgeSemanticVectorStorage.isValidStoredSemanticVector(
        [.infinity, 0, 0, 0], expectedDimension: 4)
    )

    let rowCount = 5_000
    let dimension = 4
    var entries: [KnowledgeSemanticVectorIndexEntry] = []
    var vectors: [Float] = []
    entries.reserveCapacity(rowCount)
    vectors.reserveCapacity(rowCount * dimension)

    var selectedDocumentIDs: Set<UUID> = []
    for row in 0..<rowCount {
      let documentID = UUID()
      let isArchived = (row % 37 == 0)
      let allowsLocal = (row % 29 != 0)
      let allowsRemote = (row % 11 != 0)
      if row % 17 == 0 {
        selectedDocumentIDs.insert(documentID)
      }
      entries.append(
        KnowledgeSemanticVectorIndexEntry(
          chunkID: UUID(),
          revisionID: UUID(),
          documentID: documentID,
          updatedAt: Double(row),
          ordinal: row % 5,
          allowsRemoteAIUse: allowsRemote,
          allowsLocalSemanticIndex: allowsLocal,
          isArchived: isArchived
        )
      )
      let x = Float(row + 1)
      let y = Float((row % 13) + 1)
      let norm = sqrt(x * x + y * y)
      vectors.append(x / norm)
      vectors.append(y / norm)
      vectors.append(0)
      vectors.append(0)
    }

    let index = KnowledgeSemanticVectorFlatIndex(
      key: KnowledgeSemanticVectorIndexKey(modelIdentifier: "flat-test", dimension: dimension),
      vectors: vectors,
      entries: entries
    )
    let queryVector = KnowledgeSemanticVector(
      modelIdentifier: "flat-test",
      values: [0.8, 0.6, 0, 0],
      minimumSimilarity: 0.5
    )

    func expectedTopK(documentIDs: Set<UUID>?, limit: Int) -> [KnowledgeSemanticTopKCandidate] {
      var heap = KnowledgeSemanticTopKHeap(capacity: limit, index: index)
      let hasDocFilter = documentIDs.map { !$0.isEmpty } ?? false
      for row in index.entries.indices {
        let entry = index.entries[row]
        guard !entry.isArchived,
          entry.allowsLocalSemanticIndex,
          entry.allowsRemoteAIUse,
          !hasDocFilter || documentIDs?.contains(entry.documentID) == true
        else { continue }
        let similarity = index.similarity(to: queryVector.values, row: row)
        guard similarity.isFinite, similarity >= queryVector.minimumSimilarity else { continue }
        heap.insert(KnowledgeSemanticTopKCandidate(row: row, score: similarity))
      }
      return heap.sortedCandidates()
    }

    let unfilteredActual = try index.topKSimilarRows(
      to: queryVector,
      onlyRemoteAIAllowed: true,
      documentIDs: nil,
      limit: 12,
      cancellationCheck: {}
    )
    let unfilteredExpected = expectedTopK(documentIDs: nil, limit: 12)
    XCTAssertEqual(unfilteredActual.map(\.row), unfilteredExpected.map(\.row))
    for (actual, expected) in zip(unfilteredActual, unfilteredExpected) {
      XCTAssertEqual(actual.score, expected.score, accuracy: 1e-4)
    }

    let filteredActual = try index.topKSimilarRows(
      to: queryVector,
      onlyRemoteAIAllowed: true,
      documentIDs: selectedDocumentIDs,
      limit: 12,
      cancellationCheck: {}
    )
    let filteredExpected = expectedTopK(documentIDs: selectedDocumentIDs, limit: 12)
    XCTAssertEqual(filteredActual.map(\.row), filteredExpected.map(\.row))
  }

  func testPerModelEmbeddingUpsertPreservesWarmSnapshotsOfOtherModels() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("knowledge-per-model-cache-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let source = root.appendingPathComponent("note.md")
    try "# Per-Model Cache\n\nVector snapshot isolation test.".write(
      to: source, atomically: true, encoding: .utf8)

    let service = KnowledgeLibraryService(rootURL: root.appendingPathComponent("lib"))
    let commit = try await service.commit(try await service.makeImportPreview(sourceURL: source))
    let docID = try XCTUnwrap(commit.documentIDs.first)
    let db = try service.database()
    let records = try db.semanticIndexRecords(documentIDs: [docID])
    let chunk = try XCTUnwrap(records.first?.chunk)

    let modelA = KnowledgeChunkEmbedding(
      chunkID: chunk.id,
      revisionID: chunk.revisionID,
      vector: KnowledgeSemanticVector(
        modelIdentifier: "model-alpha", values: [1, 0], minimumSimilarity: 0, encodingVersion: "v1"),
      inputHash: "ha"
    )
    let modelB = KnowledgeChunkEmbedding(
      chunkID: chunk.id,
      revisionID: chunk.revisionID,
      vector: KnowledgeSemanticVector(
        modelIdentifier: "model-beta", values: [0, 1], minimumSimilarity: 0, encodingVersion: "v1"),
      inputHash: "hb"
    )
    try db.upsertSemanticEmbeddings([modelA])

    let queryA = KnowledgeSemanticVector(
      modelIdentifier: "model-alpha", values: [1, 0], minimumSimilarity: 0, encodingVersion: "v1")
    _ = try db.semanticSearch(queryVector: queryA, limit: 5, onlyRemoteAIAllowed: false)
    let buildsAfterWarmA = db.semanticFlatVectorIndexBuildCount

    // Backfilling model-beta must NOT evict model-alpha's warm snapshot.
    try db.upsertSemanticEmbeddings([modelB])
    _ = try db.semanticSearch(queryVector: queryA, limit: 5, onlyRemoteAIAllowed: false)
    XCTAssertEqual(db.semanticFlatVectorIndexBuildCount, buildsAfterWarmA)

    // Updating model-alpha itself DOES evict and rebuild model-alpha.
    try db.upsertSemanticEmbeddings([
      KnowledgeChunkEmbedding(
        chunkID: chunk.id,
        revisionID: chunk.revisionID,
        vector: KnowledgeSemanticVector(
          modelIdentifier: "model-alpha", values: [0.6, 0.8], minimumSimilarity: 0,
          encodingVersion: "v1"),
        inputHash: "ha2"
      )
    ])
    _ = try db.semanticSearch(queryVector: queryA, limit: 5, onlyRemoteAIAllowed: false)
    XCTAssertEqual(db.semanticFlatVectorIndexBuildCount, buildsAfterWarmA + 1)

    // Batch add & remove tags removes matching tags case-insensitively while keeping others.
    try service.addTags(["Swift", "RAG", "Local"], documentIDs: [docID])
    try service.removeTags(["rag", "NONEXISTENT"], documentIDs: [docID])
    let updated = try XCTUnwrap(service.document(id: docID))
    XCTAssertEqual(updated.tags, ["Swift", "Local"])
  }
}
