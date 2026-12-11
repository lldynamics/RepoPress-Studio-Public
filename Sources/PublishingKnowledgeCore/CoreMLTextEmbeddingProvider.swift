import CoreML
import CryptoKit
import Foundation
import os

/// Local-only CoreML text embedding provider supporting compiled `.mlmodelc`
/// transformer models with `input_ids` / `attention_mask` inputs and dense
/// pooled embeddings. Remains `.temporarilyUnavailable` when no compiled model
/// artifact exists so existing vectors are never pruned.
public final class CoreMLTextEmbeddingProvider: KnowledgeSemanticEmbeddingProvider, Sendable {
  public let modelDirectoryURL: URL
  public let vocabularyFileURL: URL?
  package let descriptor: KnowledgeSemanticEmbeddingDescriptor

  private let loadedModel: OSAllocatedUnfairLock<MLModel?>
  private let vocabulary: [String: Int32]
  private let unkTokenID: Int32
  private let clsTokenID: Int32
  private let sepTokenID: Int32
  private let padTokenID: Int32
  private let maximumSequenceLength: Int

  public init(
    modelDirectoryURL: URL,
    modelIdentifier: String = "coreml-local-embedding-v1",
    dimension: Int = 384,
    minimumSimilarity: Double = 0.35,
    maximumSequenceLength: Int = 256,
    queryInstruction: String? = nil,
    vocabularyFileURL: URL? = nil
  ) {
    let standardized = modelDirectoryURL.standardizedFileURL
    self.modelDirectoryURL = standardized
    self.maximumSequenceLength = min(max(maximumSequenceLength, 16), 512)
    let resolvedVocabURL =
      vocabularyFileURL?.standardizedFileURL
      ?? standardized.deletingLastPathComponent().appendingPathComponent("vocab.txt")
    self.vocabularyFileURL =
      FileManager.default.fileExists(atPath: resolvedVocabURL.path) ? resolvedVocabURL : nil

    let parsedVocab = Self.loadVocabulary(from: self.vocabularyFileURL)
    self.vocabulary = parsedVocab
    self.unkTokenID = parsedVocab["[UNK]"] ?? 100
    self.clsTokenID = parsedVocab["[CLS]"] ?? 101
    self.sepTokenID = parsedVocab["[SEP]"] ?? 102
    self.padTokenID = parsedVocab["[PAD]"] ?? 0

    let digest = Self.computeArtifactDigest(at: standardized)
    let model: MLModel?
    if digest != nil {
      let config = MLModelConfiguration()
      config.computeUnits = .cpuAndNeuralEngine
      do {
        model = try MLModel(contentsOf: standardized, configuration: config)
      } catch {
        model = nil
      }
    } else {
      model = nil
    }
    self.loadedModel = OSAllocatedUnfairLock(uncheckedState: model)

    let cleanInstruction = queryInstruction?.trimmingCharacters(in: .whitespacesAndNewlines)
    let instructionValue = cleanInstruction?.isEmpty == true ? nil : cleanInstruction
    self.descriptor = KnowledgeSemanticEmbeddingDescriptor(
      modelIdentifier: modelIdentifier,
      dimension: max(1, dimension),
      minimumSimilarity: min(max(minimumSimilarity, 0.05), 0.95),
      maximumTokenCount: self.maximumSequenceLength,
      weightsVersion: "coreml-v1",
      artifactDigest: digest ?? "missing-model",
      preprocessingVersion: parsedVocab.isEmpty ? "hashed-ids-v1" : "wordpiece-v1",
      poolingVersion: "mean-v1",
      normalizationVersion: "l2-v1",
      precisionVersion: "float32-v1",
      availability: model != nil ? .available : .temporarilyUnavailable,
      queryInstruction: instructionValue
    )
  }

  package func vector(for input: KnowledgeSemanticEmbeddingInput) -> KnowledgeSemanticVector? {
    guard !Task.isCancelled else { return nil }
    let trimmed = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let preparedText: String
    if input.role == .query, let instruction = descriptor.queryInstruction {
      preparedText = instruction + trimmed
    } else {
      preparedText = trimmed
    }

    let (tokenIDs, attentionMask) = tokenize(preparedText)
    let rawOutput: [Float]? = loadedModel.withLockUnchecked { model in
      guard let model else { return nil }
      return Self.predict(
        model: model,
        tokenIDs: tokenIDs,
        attentionMask: attentionMask
      )
    }

    guard let rawOutput, !rawOutput.isEmpty, rawOutput.allSatisfy(\.isFinite) else {
      return nil
    }
    let vector = KnowledgeSemanticVector(
      modelIdentifier: descriptor.modelIdentifier,
      values: rawOutput,
      minimumSimilarity: descriptor.minimumSimilarity,
      encodingVersion: descriptor.encodingVersion
    )
    return vector.isEmpty ? nil : vector
  }

  /// Deterministic tokenizer exposed for tests. Uses loaded `vocab.txt` when present
  /// and falls back to bounded hashed token IDs otherwise.
  public func tokenize(_ text: String) -> (inputIDs: [Int32], attentionMask: [Int32]) {
    let lowered = text.lowercased()
    var ids: [Int32] = [clsTokenID]
    let maxBodyTokens = max(1, maximumSequenceLength - 2)

    let basicTokens = Self.splitBasicTokens(lowered)
    for token in basicTokens {
      if ids.count >= maxBodyTokens + 1 { break }
      if vocabulary.isEmpty {
        ids.append(Self.hashedTokenID(token))
      } else {
        for subwordID in wordPieceIDs(for: token) {
          if ids.count >= maxBodyTokens + 1 { break }
          ids.append(subwordID)
        }
      }
    }
    ids.append(sepTokenID)

    let activeCount = ids.count
    var mask = [Int32](repeating: 1, count: activeCount)
    if activeCount < maximumSequenceLength {
      let padCount = maximumSequenceLength - activeCount
      ids.append(contentsOf: repeatElement(padTokenID, count: padCount))
      mask.append(contentsOf: repeatElement(0, count: padCount))
    }
    return (ids, mask)
  }

  private func wordPieceIDs(for token: String) -> [Int32] {
    if let direct = vocabulary[token] { return [direct] }
    var output: [Int32] = []
    var start = token.startIndex
    while start < token.endIndex {
      var end = token.endIndex
      var matchedID: Int32?
      while end > start {
        let slice = String(token[start..<end])
        let candidate = start == token.startIndex ? slice : "##" + slice
        if let id = vocabulary[candidate] {
          matchedID = id
          break
        }
        end = token.index(before: end)
      }
      guard let matchedID else { return [unkTokenID] }
      output.append(matchedID)
      start = end
    }
    return output.isEmpty ? [unkTokenID] : output
  }

  private static func splitBasicTokens(_ text: String) -> [String] {
    var tokens: [String] = []
    var current = ""
    for scalar in text.unicodeScalars {
      if CharacterSet.whitespacesAndNewlines.contains(scalar) {
        if !current.isEmpty {
          tokens.append(current)
          current.removeAll(keepingCapacity: true)
        }
      } else if scalar.properties.isIdeographic
        || CharacterSet.punctuationCharacters.contains(scalar)
      {
        if !current.isEmpty {
          tokens.append(current)
          current.removeAll(keepingCapacity: true)
        }
        tokens.append(String(scalar))
      } else {
        current.unicodeScalars.append(scalar)
      }
    }
    if !current.isEmpty { tokens.append(current) }
    return tokens
  }

  private static func hashedTokenID(_ token: String) -> Int32 {
    var hash: UInt32 = 2_166_136_261
    for byte in token.utf8 {
      hash ^= UInt32(byte)
      hash = hash &* 16_777_619
    }
    return Int32(1_000 + (hash % 29_000))
  }

  private static func loadVocabulary(from url: URL?) -> [String: Int32] {
    guard let url else { return [:] }
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch {
      return [:]
    }
    guard data.count <= 16 * 1_024 * 1_024,
      let text = String(data: data, encoding: .utf8)
    else { return [:] }
    let normalizedText =
      text
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    var map: [String: Int32] = [:]
    var index: Int32 = 0
    for line in normalizedText.components(separatedBy: "\n") {
      if !line.isEmpty {
        map[line] = index
      }
      index += 1
    }
    return map
  }

  private static func computeArtifactDigest(at modelURL: URL) -> String? {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: modelURL.path, isDirectory: &isDir),
      isDir.boolValue
    else { return nil }
    let metadataURL = modelURL.appendingPathComponent("metadata.json")
    let manifestURL = modelURL.appendingPathComponent("model.mil")
    var hasher = SHA256()
    var hashedAny = false
    for candidate in [metadataURL, manifestURL] {
      do {
        let data = try Data(contentsOf: candidate)
        hasher.update(data: data.prefix(1_024 * 1_024))
        hashedAny = true
      } catch {}
    }
    guard hashedAny else { return nil }
    return hasher.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
  }

  private static func predict(
    model: MLModel,
    tokenIDs: [Int32],
    attentionMask: [Int32]
  ) -> [Float]? {
    do {
      let seqLen = tokenIDs.count
      let inputNames = Set(model.modelDescription.inputDescriptionsByName.keys)
      var features: [String: MLFeatureValue] = [:]
      if inputNames.contains("input_ids") {
        let idArray = try makeInt32SequenceArray(tokenIDs)
        features["input_ids"] = MLFeatureValue(multiArray: idArray)
      }
      if inputNames.contains("attention_mask") {
        let maskArray = try makeInt32SequenceArray(attentionMask)
        features["attention_mask"] = MLFeatureValue(multiArray: maskArray)
      }
      if inputNames.contains("token_type_ids") {
        let typeArray = try makeInt32SequenceArray([Int32](repeating: 0, count: seqLen))
        features["token_type_ids"] = MLFeatureValue(multiArray: typeArray)
      }
      guard !features.isEmpty else { return nil }
      let provider = try MLDictionaryFeatureProvider(dictionary: features)
      let output = try model.prediction(from: provider)
      guard
        let multiArray = output.featureNames.compactMap({
          output.featureValue(for: $0)?.multiArrayValue
        })
        .first
      else { return nil }
      return extractPooledVector(from: multiArray, attentionMask: attentionMask)
    } catch {
      return nil
    }
  }

  private static func makeInt32SequenceArray(_ values: [Int32]) throws -> MLMultiArray {
    let seqLen = values.count
    let array = try MLMultiArray(shape: [1, NSNumber(value: seqLen)], dataType: .int32)
    let stride = array.strides.count == 2 ? array.strides[1].intValue : 1
    let pointer = array.dataPointer.assumingMemoryBound(to: Int32.self)
    if stride == 1 {
      values.withUnsafeBufferPointer { buffer in
        guard let base = buffer.baseAddress else { return }
        pointer.update(from: base, count: seqLen)
      }
    } else {
      for index in 0..<seqLen {
        pointer[index * stride] = values[index]
      }
    }
    return array
  }

  package static func extractPooledVector(
    from array: MLMultiArray,
    attentionMask: [Int32]
  ) -> [Float]? {
    let shape = array.shape.map(\.intValue)
    let strides = array.strides.map(\.intValue)
    guard shape.count == strides.count else { return nil }
    if shape.count == 2 {
      let dim = shape[1]
      guard dim > 0 else { return nil }
      let dimStride = strides[1]
      var result = [Float](repeating: 0, count: dim)
      for dimIdx in 0..<dim {
        result[dimIdx] = readFloatElement(from: array, linearIndex: dimIdx * dimStride)
      }
      return result
    }
    if shape.count == 3 {
      let seqLen = min(shape[1], attentionMask.count)
      let dim = shape[2]
      guard seqLen > 0, dim > 0 else { return nil }
      let tokenStride = strides[1]
      let dimStride = strides[2]
      var pooled = [Float](repeating: 0, count: dim)
      var activeTokens: Float = 0
      for tokenIdx in 0..<seqLen where attentionMask[tokenIdx] > 0 {
        activeTokens += 1
        let base = tokenIdx * tokenStride
        for dimIdx in 0..<dim {
          pooled[dimIdx] += readFloatElement(from: array, linearIndex: base + dimIdx * dimStride)
        }
      }
      guard activeTokens > 0 else { return nil }
      return pooled.map { $0 / activeTokens }
    }
    return nil
  }

  private static func readFloatElement(from array: MLMultiArray, linearIndex: Int) -> Float {
    switch array.dataType {
    case .float32:
      return array.dataPointer.assumingMemoryBound(to: Float.self)[linearIndex]
    case .double:
      return Float(array.dataPointer.assumingMemoryBound(to: Double.self)[linearIndex])
    case .float16:
      return Float(array.dataPointer.assumingMemoryBound(to: Float16.self)[linearIndex])
    default:
      return array[linearIndex].floatValue
    }
  }
}
