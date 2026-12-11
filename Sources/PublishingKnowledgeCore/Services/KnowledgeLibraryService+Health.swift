import Foundation
import PublishingCoreSupport

extension KnowledgeLibraryService {
  public func libraryHealth() async throws -> KnowledgeLibraryHealthSnapshot {
    let service = self
    return try await Task.detached(priority: .utility) {
      try service.libraryHealthSynchronously()
    }.value
  }

  public func makeLocalContentRepairPreviews(
    documentIDs: Set<UUID>? = nil,
    includingCurrentParserVersion: Bool = false
  ) async throws -> [KnowledgeSourceRefreshPreview] {
    let service = self
    return try await Task.detached(priority: .utility) {
      try service.makeLocalContentRepairPreviewsSynchronously(
        documentIDs: documentIDs,
        includingCurrentParserVersion: includingCurrentParserVersion
      )
    }.value
  }

  public func applyLocalContentRepairs(
    _ previews: [KnowledgeSourceRefreshPreview]
  ) async throws -> KnowledgeImportResult {
    guard !previews.isEmpty else {
      return KnowledgeImportResult(insertedCount: 0, updatedCount: 0, skippedCount: 0)
    }
    let candidates = previews.flatMap(\.importPreview.candidates)
    guard candidates.count == previews.count,
      zip(previews, candidates).allSatisfy({ preview, candidate in
        candidate.existingDocumentID == preview.documentID
          && candidate.disposition == .update
      })
    else {
      throw KnowledgeLibraryError.contentRepairUnavailable("修复预览与资料版本不匹配。")
    }
    return try await commit(
      KnowledgeImportPreview(sourceName: "资料质量修复", candidates: candidates),
      destination: .preserveExisting
    )
  }

  func libraryHealthSynchronously() throws -> KnowledgeLibraryHealthSnapshot {
    let database = try database()
    let documents = try database.documents()
    let records = try database.semanticIndexRecords()
    var outdatedCount = 0
    var repairableCount = 0
    for document in documents where document.kind == .webpage {
      guard let revision = try database.currentRevision(documentID: document.id),
        revision.parserVersion < Self.parserVersion
      else { continue }
      outdatedCount += 1
      if let reference = revision.originalStorageReference?.nilIfEmpty,
        let fileURL = safeStorageFileURL(for: reference),
        fileManager.fileExists(atPath: fileURL.path)
      {
        repairableCount += 1
      }
    }

    let qualityService = KnowledgeChunkQualityService()
    let lowQualityCount = records.count {
      !qualityService.assessment(for: $0.chunk.content).isEligibleForRecommendation
    }
    try Task.checkCancellation()
    let availableModelDimensions = semanticEmbeddingService.availableModelDimensions(
      for: records.map(\.searchableText)
    )
    try Task.checkCancellation()
    let storedChunkIDsByModel = try database.semanticEmbeddingChunkIDsByModelIdentifier()
    var semanticRepairChunkIDs = Set<UUID>()
    for (modelIdentifier, expectedDimension) in availableModelDimensions {
      let needingRepair = try database.semanticIndexRecordsNeedingRepair(
        modelIdentifier: modelIdentifier,
        expectedDimension: expectedDimension,
        expectedEncodingVersion: semanticEmbeddingService.encodingVersion(for: modelIdentifier)
          ?? "legacy-v1"
      )
      semanticRepairChunkIDs.formUnion(needingRepair.map(\.chunk.id))
    }
    for (modelIdentifier, chunkIDs) in storedChunkIDsByModel
    where availableModelDimensions[modelIdentifier] == nil
      && semanticEmbeddingService.availability(
        forStoredModelIdentifier: modelIdentifier
      ) == .retired
    {
      semanticRepairChunkIDs.formUnion(chunkIDs)
    }
    return KnowledgeLibraryHealthSnapshot(
      currentParserVersion: Self.parserVersion,
      documentCount: documents.count,
      indexedChunkCount: records.count,
      outdatedParserDocumentCount: outdatedCount,
      locallyRepairableDocumentCount: repairableCount,
      lowQualityChunkCount: lowQualityCount,
      semanticRepairChunkCount: semanticRepairChunkIDs.count
    )
  }

  func makeLocalContentRepairPreviewsSynchronously(
    documentIDs: Set<UUID>?,
    includingCurrentParserVersion: Bool
  ) throws -> [KnowledgeSourceRefreshPreview] {
    let database = try database()
    let documents = try database.documents().filter { document in
      documentIDs?.contains(document.id) ?? true
    }
    var previews: [KnowledgeSourceRefreshPreview] = []
    for document in documents where document.kind == .webpage {
      try Task.checkCancellation()
      guard let revision = try database.currentRevision(documentID: document.id),
        includingCurrentParserVersion || revision.parserVersion < Self.parserVersion
      else { continue }
      guard let reference = revision.originalStorageReference?.nilIfEmpty,
        let fileURL = safeStorageFileURL(for: reference),
        let data = try? BoundedFileReader.data(
          at: fileURL,
          maximumByteCount: KnowledgeLibraryFileReadLimits.binaryDocumentByteCount
        )
      else {
        continue
      }
      let sourceExtension = fileURL.pathExtension.nilIfEmpty ?? "html"
      var candidate = try candidate(
        data: data,
        sourceName: document.sourceName.nilIfEmpty ?? document.title,
        sourceURL: document.sourceURL,
        fileExtension: sourceExtension,
        preferredKind: .webpage,
        sourceModifiedAt: revision.sourceModifiedAt
      )
      if ["txt", "text"].contains(sourceExtension.lowercased()),
        let capturedText = String(data: data, encoding: .utf8)
      {
        let sanitizedSections = webContentSanitizer.sanitizeExtractedText(capturedText).map {
          section in
          KnowledgeExtractedSection(
            headingPath: section.headingPath?.nilIfEmpty ?? document.title,
            locator: section.locator?.nilIfEmpty ?? document.sourceURL?.absoluteString,
            text: section.text
          )
        }
        let sanitizedText = normalizedText(from: sanitizedSections)
        guard !sanitizedText.isEmpty else { continue }
        candidate.normalizedText = sanitizedText
        candidate.normalizedContentHash = KnowledgeChunkingService.contentHash(for: sanitizedText)
        candidate.sections = sanitizedSections
      }
      candidate.existingDocumentID = document.id
      candidate.expectedCurrentRevisionID = revision.id
      candidate.disposition = .update
      candidate.kind = document.kind
      candidate.title = document.title
      candidate.authors = document.authors
      candidate.language = document.language
      candidate.summary = document.summary
      candidate.tags = document.tags
      candidate.capturedText = try capturedText(documentID: document.id)
      let previousText = try normalizedText(revisionID: revision.id)
      previews.append(
        KnowledgeSourceRefreshPreview(
          documentID: document.id,
          currentRevision: revision,
          importPreview: KnowledgeImportPreview(
            sourceName: document.sourceName,
            candidates: [candidate],
            warnings: ["将使用本机保存的原始网页归档重新净化，不会联网或覆盖旧版本。"]
          ),
          difference: revisionDifferenceService.difference(
            previousText: previousText,
            currentText: candidate.normalizedText
          )
        ))
    }
    return previews.sorted { lhs, rhs in
      lhs.currentRevision.importedAt < rhs.currentRevision.importedAt
    }
  }

  func normalizedMetadataValues(
    _ values: [String],
    maximumCount: Int,
    maximumLength: Int
  ) -> [String] {
    var output: [String] = []
    for value in values {
      let normalized =
        value
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "[\\r\\n\\t]+", with: " ", options: .regularExpression)
      guard !normalized.isEmpty else { continue }
      let clipped = String(normalized.prefix(maximumLength))
      guard
        !output.contains(where: {
          $0.compare(clipped, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        })
      else { continue }
      output.append(clipped)
      if output.count == maximumCount { break }
    }
    return output
  }

  func storedByteCount(for revision: KnowledgeDocumentRevision) -> Int64? {
    [
      revision.originalStorageReference,
      revision.capturedTextStorageReference,
      revision.normalizedStorageReference,
    ]
    .compactMap { $0?.nilIfEmpty }
    .lazy
    .compactMap { reference -> Int64? in
      guard let fileURL = self.safeStorageFileURL(for: reference) else { return nil }
      do {
        guard
          let size = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
          size > 0
        else { return nil }
        return Int64(size)
      } catch {
        return nil
      }
    }
    .first
  }

  public func removeTags(_ tags: [String], documentIDs: Set<UUID>) throws {
    let normalizedTags = normalizedMetadataValues(tags, maximumCount: 50, maximumLength: 80)
    guard !normalizedTags.isEmpty else {
      throw KnowledgeLibraryError.invalidMetadata("请至少选择一个有效标签。")
    }
    try database().removeTags(normalizedTags, documentIDs: documentIDs)
    invalidateSemanticBackfillCache()
  }

  public func removeTagsAsync(_ tags: [String], documentIDs: Set<UUID>) async throws {
    let service = self
    try await performKnowledgeLibraryIO {
      try service.removeTags(tags, documentIDs: documentIDs)
    }
  }

  public func maintainDatabase() async throws {
    let service = self
    try await Task.detached(priority: .utility) {
      let database = try service.database()
      try database.checkpointWAL(mode: .passive)
      try database.optimizeDatabase()
      _ = try service.sweepOrphanedStorageSynchronously(database: database)
    }.value
  }

  @discardableResult
  func sweepOrphanedStorageSynchronously(
    database: KnowledgeDatabase,
    stagingGraceInterval: TimeInterval = 3_600,
    now: Date = Date()
  ) throws -> Int {
    storageMutationLock.lock()
    defer { storageMutationLock.unlock() }

    let referenced = try database.allStorageReferences()
    let resolvedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
    let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
    var removedCount = 0

    for bucket in ["blobs", "captured", "normalized", "attachments"] {
      let bucketURL = resolvedRoot.appendingPathComponent(bucket, isDirectory: true)
      var isDirectory: ObjCBool = false
      guard fileManager.fileExists(atPath: bucketURL.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else { continue }
      guard
        let enumerator = fileManager.enumerator(
          at: bucketURL,
          includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
          options: [.skipsPackageDescendants]
        )
      else { continue }

      var candidateDirectories: [URL] = []
      while let itemURL = enumerator.nextObject() as? URL {
        let values: URLResourceValues
        do {
          values = try itemURL.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey,
          ])
        } catch {
          continue
        }
        if values.isSymbolicLink == true {
          enumerator.skipDescendants()
          continue
        }
        if values.isDirectory == true {
          candidateDirectories.append(itemURL)
          continue
        }
        guard values.isRegularFile == true else { continue }
        let standardized = itemURL.standardizedFileURL.path
        guard standardized.hasPrefix(rootPrefix) else { continue }
        let relativeReference = String(standardized.dropFirst(rootPrefix.count))
        guard !referenced.contains(relativeReference),
          let safeURL = safeStorageFileURL(for: relativeReference),
          safeURL.resolvingSymlinksInPath().standardizedFileURL
            == itemURL.resolvingSymlinksInPath()
            .standardizedFileURL
        else { continue }
        do {
          try fileManager.removeItem(at: safeURL)
          removedCount += 1
        } catch {
          continue
        }
      }

      for directoryURL in candidateDirectories.sorted(by: { $0.path.count > $1.path.count }) {
        do {
          let contents = try fileManager.contentsOfDirectory(atPath: directoryURL.path)
          if contents.isEmpty {
            try fileManager.removeItem(at: directoryURL)
          }
        } catch {
          continue
        }
      }
    }

    let cutoff = now.addingTimeInterval(-max(0, stagingGraceInterval))
    let rootEntries: [URL]
    do {
      rootEntries = try fileManager.contentsOfDirectory(
        at: resolvedRoot,
        includingPropertiesForKeys: [
          .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey,
        ]
      )
    } catch {
      return removedCount
    }
    for entryURL in rootEntries {
      let name = entryURL.lastPathComponent
      guard name.hasPrefix(".import-staging-") || name.hasPrefix(".note-staging-") else {
        continue
      }
      do {
        let values = try entryURL.resourceValues(forKeys: [
          .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey,
        ])
        guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
        if let modifiedAt = values.contentModificationDate, modifiedAt > cutoff { continue }
        try fileManager.removeItem(at: entryURL)
        removedCount += 1
      } catch {
        continue
      }
    }
    return removedCount
  }
}
