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
}
