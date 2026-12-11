import CoreML
import Foundation
import XCTest
import os

@testable import PublishingKnowledgeCore

final class LocalSemanticEmbeddingProvidersTests: XCTestCase {
  private final class MockLoopbackTransport: LocalLoopbackEmbeddingTransport, Sendable {
    let capturedRequests = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])
    let responsePayload: Data
    let statusCode: Int

    init(embedding: [Float], statusCode: Int = 200) {
      let json = ["data": [["embedding": embedding]]]
      do {
        self.responsePayload = try JSONSerialization.data(withJSONObject: json)
      } catch {
        self.responsePayload = Data()
      }
      self.statusCode = statusCode
    }

    func send(request: URLRequest, timeout: TimeInterval) -> (Data, HTTPURLResponse)? {
      capturedRequests.withLock { $0.append(request) }
      guard let url = request.url,
        let response = HTTPURLResponse(
          url: url,
          statusCode: statusCode,
          httpVersion: "HTTP/1.1",
          headerFields: nil
        )
      else { return nil }
      return (responsePayload, response)
    }
  }

  func testLoopbackEndpointValidationRejectsRemoteHostsAndNormalizesPaths() {
    XCTAssertNil(
      LocalLoopbackEmbeddingProvider.embeddingsEndpointURL(from: "https://api.openai.com/v1"))
    XCTAssertNil(
      LocalLoopbackEmbeddingProvider.embeddingsEndpointURL(from: "http://192.168.1.5:11434/v1"))
    XCTAssertNil(
      LocalLoopbackEmbeddingProvider.embeddingsEndpointURL(
        from: "http://user:pass@127.0.0.1:11434/v1"))

    XCTAssertEqual(
      LocalLoopbackEmbeddingProvider.embeddingsEndpointURL(from: "http://127.0.0.1:11434")?
        .absoluteString,
      "http://127.0.0.1:11434/v1/embeddings"
    )
    XCTAssertEqual(
      LocalLoopbackEmbeddingProvider.embeddingsEndpointURL(from: "http://localhost:1234/v1")?
        .absoluteString,
      "http://localhost:1234/v1/embeddings"
    )
    XCTAssertEqual(
      LocalLoopbackEmbeddingProvider.embeddingsEndpointURL(from: "http://[::1]:8080/v1/embeddings")?
        .absoluteString,
      "http://[::1]:8080/v1/embeddings"
    )
  }

  func testLoopbackProviderAppliesQueryInstructionOnlyForQueryRoleAndNormalizesVector() throws {
    let transport = MockLoopbackTransport(embedding: [3.0, 4.0])
    let provider = try XCTUnwrap(
      LocalLoopbackEmbeddingProvider(
        baseURLString: "http://127.0.0.1:11434/v1",
        modelName: "bge-m3",
        dimension: 2,
        queryInstruction: "Represent this sentence: ",
        transport: transport
      )
    )

    let passageVector = try XCTUnwrap(
      provider.vector(for: KnowledgeSemanticEmbeddingInput(text: "静态站点优化", role: .passage))
    )
    XCTAssertEqual(passageVector.values.count, 2)
    XCTAssertEqual(passageVector.values[0], 0.6, accuracy: 0.001)
    XCTAssertEqual(passageVector.values[1], 0.8, accuracy: 0.001)

    let queryVector = try XCTUnwrap(
      provider.vector(for: KnowledgeSemanticEmbeddingInput(text: "静态站点优化", role: .query))
    )
    XCTAssertEqual(queryVector.modelIdentifier, "local-loopback-bge-m3")

    let requests = transport.capturedRequests.withLock { $0 }
    XCTAssertEqual(requests.count, 2)
    let firstBody = try XCTUnwrap(
      requests[0].httpBody.flatMap { String(data: $0, encoding: .utf8) })
    let secondBody = try XCTUnwrap(
      requests[1].httpBody.flatMap { String(data: $0, encoding: .utf8) })
    XCTAssertFalse(firstBody.contains("Represent this sentence: "))
    XCTAssertTrue(secondBody.contains("Represent this sentence: "))
  }

  func testCoreMLProviderMissingArtifactIsTemporarilyUnavailableAndTokenizesDeterministically()
    throws
  {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("coreml-embed-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: tempDir)
      } catch {}
    }

    let vocabURL = tempDir.appendingPathComponent("vocab.txt")
    try "[PAD]\n[UNK]\n[CLS]\n[SEP]\nsite\n##s\n".write(
      to: vocabURL,
      atomically: true,
      encoding: .utf8
    )

    let provider = CoreMLTextEmbeddingProvider(
      modelDirectoryURL: tempDir.appendingPathComponent("missing.mlmodelc", isDirectory: true),
      dimension: 384,
      maximumSequenceLength: 16,
      vocabularyFileURL: vocabURL
    )
    XCTAssertEqual(provider.descriptor.availability, .temporarilyUnavailable)
    XCTAssertNil(
      provider.vector(for: KnowledgeSemanticEmbeddingInput(text: "sites", role: .passage)))

    let tokenized = provider.tokenize("sites")
    XCTAssertEqual(tokenized.inputIDs.count, 16)
    XCTAssertEqual(tokenized.inputIDs[0], 2)  // [CLS]
    XCTAssertEqual(tokenized.inputIDs[1], 4)  // site
    XCTAssertEqual(tokenized.inputIDs[2], 5)  // ##s
    XCTAssertEqual(tokenized.inputIDs[3], 3)  // [SEP]
    XCTAssertEqual(tokenized.attentionMask.prefix(4), [1, 1, 1, 1])
    XCTAssertEqual(tokenized.attentionMask[4], 0)
  }

  func testConfigurationRoundTripAndEmbeddingServiceUpdate() throws {
    let suiteName = "KnowledgeLocalEmbeddingTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let config = KnowledgeLocalEmbeddingConfiguration(
      loopbackEnabled: true,
      loopbackBaseURL: "http://127.0.0.1:11434/v1",
      loopbackModelName: "nomic-embed-text",
      loopbackDimension: 768
    )
    config.save(to: defaults)
    let loaded = KnowledgeLocalEmbeddingConfiguration.load(from: defaults)
    XCTAssertEqual(loaded, config)
    XCTAssertEqual(loaded.activeSummary, "Loopback (nomic-embed-text)")

    let mockTransport = MockLoopbackTransport(embedding: [1.0, 0.0])
    let providers = loaded.makeProviders(loopbackTransport: mockTransport)
    let service = KnowledgeSemanticEmbeddingService()
    service.updateProviders(providers)
    let vectors = service.vectors(for: "RepoPress Studio local search", role: .query)
    XCTAssertTrue(
      vectors.contains(where: { $0.modelIdentifier == "local-loopback-nomic-embed-text" }))
  }

  func testCoreMLProviderParsesCRLFAndCRVocabularies() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("coreml-crlf-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: tempDir)
      } catch {}
    }

    let crlfVocabURL = tempDir.appendingPathComponent("vocab-crlf.txt")
    try "[PAD]\r\n[UNK]\r\n[CLS]\r\n[SEP]\r\nsite\r\n##s\r\n".write(
      to: crlfVocabURL,
      atomically: true,
      encoding: .utf8
    )
    let crlfProvider = CoreMLTextEmbeddingProvider(
      modelDirectoryURL: tempDir.appendingPathComponent("missing.mlmodelc", isDirectory: true),
      dimension: 384,
      maximumSequenceLength: 16,
      vocabularyFileURL: crlfVocabURL
    )
    let crlfTokens = crlfProvider.tokenize("sites")
    XCTAssertEqual(Array(crlfTokens.inputIDs.prefix(4)), [2, 4, 5, 3])
    XCTAssertEqual(Array(crlfTokens.attentionMask.prefix(5)), [1, 1, 1, 1, 0])

    let crVocabURL = tempDir.appendingPathComponent("vocab-cr.txt")
    try "[PAD]\r[UNK]\r[CLS]\r[SEP]\rrepopress\r".write(
      to: crVocabURL,
      atomically: true,
      encoding: .utf8
    )
    let crProvider = CoreMLTextEmbeddingProvider(
      modelDirectoryURL: tempDir.appendingPathComponent("missing.mlmodelc", isDirectory: true),
      dimension: 384,
      maximumSequenceLength: 16,
      vocabularyFileURL: crVocabURL
    )
    let crTokens = crProvider.tokenize("repopress")
    XCTAssertEqual(Array(crTokens.inputIDs.prefix(3)), [2, 4, 3])
    XCTAssertEqual(Array(crTokens.attentionMask.prefix(4)), [1, 1, 1, 0])
  }

  func testLoopbackProviderBatchesInputsAndTripsCircuitBreakerOnFailures() throws {
    let batchPayload = try JSONSerialization.data(withJSONObject: [
      "data": [
        ["index": 1, "embedding": [0.0, 5.0]],
        ["index": 0, "embedding": [3.0, 4.0]],
      ]
    ])
    final class BatchMockTransport: LocalLoopbackEmbeddingTransport, Sendable {
      let capturedRequests = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])
      let payload: Data
      let statusCode: Int
      init(payload: Data, statusCode: Int) {
        self.payload = payload
        self.statusCode = statusCode
      }
      func send(request: URLRequest, timeout: TimeInterval) -> (Data, HTTPURLResponse)? {
        capturedRequests.withLock { $0.append(request) }
        guard let url = request.url,
          let response = HTTPURLResponse(
            url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: nil)
        else { return nil }
        return (payload, response)
      }
    }

    let okTransport = BatchMockTransport(payload: batchPayload, statusCode: 200)
    let okProvider = try XCTUnwrap(
      LocalLoopbackEmbeddingProvider(
        baseURLString: "http://127.0.0.1:11434/v1",
        modelName: "bge-m3",
        dimension: 2,
        transport: okTransport
      )
    )
    let batched = okProvider.vectors(for: [
      KnowledgeSemanticEmbeddingInput(text: "第一段", role: .passage),
      KnowledgeSemanticEmbeddingInput(text: "第二段", role: .passage),
    ])
    XCTAssertEqual(okTransport.capturedRequests.withLock(\.count), 1)
    XCTAssertEqual(batched.count, 2)
    XCTAssertEqual(try XCTUnwrap(batched[0]).values[0], 0.6, accuracy: 0.001)
    XCTAssertEqual(try XCTUnwrap(batched[1]).values[1], 1.0, accuracy: 0.001)

    let failingTransport = BatchMockTransport(payload: Data(), statusCode: 500)
    let failingProvider = try XCTUnwrap(
      LocalLoopbackEmbeddingProvider(
        baseURLString: "http://127.0.0.1:11434/v1",
        modelName: "bge-m3",
        dimension: 2,
        circuitBreakerCooldown: 60,
        transport: failingTransport
      )
    )
    for _ in 0..<5 {
      XCTAssertNil(
        failingProvider.vector(
          for: KnowledgeSemanticEmbeddingInput(text: "offline", role: .passage)
        )
      )
    }
    XCTAssertEqual(failingTransport.capturedRequests.withLock(\.count), 3)
  }

  func testCoreMLProviderExtractsFloat32AndFloat16PooledVectorsWithDirectPointers() throws {
    let float32Array = try MLMultiArray(shape: [1, 3, 2], dataType: .float32)
    let f32Ptr = float32Array.dataPointer.assumingMemoryBound(to: Float.self)
    let f32TokenStride = float32Array.strides[1].intValue
    let f32DimStride = float32Array.strides[2].intValue
    f32Ptr[0 * f32TokenStride + 0 * f32DimStride] = 2.0
    f32Ptr[0 * f32TokenStride + 1 * f32DimStride] = 4.0
    f32Ptr[1 * f32TokenStride + 0 * f32DimStride] = 6.0
    f32Ptr[1 * f32TokenStride + 1 * f32DimStride] = 8.0
    f32Ptr[2 * f32TokenStride + 0 * f32DimStride] = 100.0
    f32Ptr[2 * f32TokenStride + 1 * f32DimStride] = 100.0

    let pooledF32 = try XCTUnwrap(
      CoreMLTextEmbeddingProvider.extractPooledVector(
        from: float32Array,
        attentionMask: [1, 1, 0]
      )
    )
    XCTAssertEqual(pooledF32[0], 4.0, accuracy: 0.001)
    XCTAssertEqual(pooledF32[1], 6.0, accuracy: 0.001)

    let float16Array = try MLMultiArray(shape: [1, 2], dataType: .float16)
    let f16Ptr = float16Array.dataPointer.assumingMemoryBound(to: Float16.self)
    f16Ptr[0] = Float16(1.5)
    f16Ptr[float16Array.strides[1].intValue] = Float16(2.5)
    let pooledF16 = try XCTUnwrap(
      CoreMLTextEmbeddingProvider.extractPooledVector(
        from: float16Array,
        attentionMask: [1]
      )
    )
    XCTAssertEqual(pooledF16[0], 1.5, accuracy: 0.01)
    XCTAssertEqual(pooledF16[1], 2.5, accuracy: 0.01)
  }

  func testEmbeddingServiceCachesQueryVectorsAndInvalidatesOnProviderChange() throws {
    let transport = MockLoopbackTransport(embedding: [1.0, 0.0])
    let provider = try XCTUnwrap(
      LocalLoopbackEmbeddingProvider(
        baseURLString: "http://127.0.0.1:11434/v1",
        modelName: "cache-test",
        dimension: 2,
        transport: transport
      )
    )
    let service = KnowledgeSemanticEmbeddingService(providers: [provider])
    _ = service.vectors(for: "重复查询缓存", role: .query)
    _ = service.vectors(for: "重复查询缓存", role: .query)
    XCTAssertEqual(transport.capturedRequests.withLock(\.count), 1)

    service.updateProviders([provider])
    _ = service.vectors(for: "重复查询缓存", role: .query)
    XCTAssertEqual(transport.capturedRequests.withLock(\.count), 2)
  }
}
