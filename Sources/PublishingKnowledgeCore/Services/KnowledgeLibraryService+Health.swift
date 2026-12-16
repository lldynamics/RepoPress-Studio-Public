import Foundation
import PDFKit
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

/// A preview always belongs to exactly one local revision. Only newly recognized
/// pages are shown to the user, while the candidate retains all existing pages.
public struct KnowledgePDFRepairPreview: Sendable {
  public let refresh: KnowledgeSourceRefreshPreview
  public let recovered: [KnowledgeExtractedSection]
  public let stillMissing: [Int]
}

extension KnowledgeLibraryService {
  private struct PDFRepairSource {
    let document: KnowledgeDocument
    let revision: KnowledgeDocumentRevision
    let original: Data
    let text: String
    let sections: [Int: KnowledgeExtractedSection]
    let missing: [Int]
  }

  func missingPDFPages(documentID: UUID, revisionID: UUID) throws -> [Int] {
    try pdfRepairSource(documentID: documentID, revisionID: revisionID).missing
  }

  func pdfRepairPreview(
    documentID: UUID, revisionID: UUID, pages: Set<Int>,
    extractor: KnowledgeContentExtractionService? = nil,
    execution: KnowledgeImportExecution? = nil
  ) throws -> KnowledgePDFRepairPreview {
    let source = try pdfRepairSource(documentID: documentID, revisionID: revisionID)
    let document = source.document
    let revision = source.revision
    let options = KnowledgeImportOptions()
    guard !pages.isEmpty, pages.count <= options.maximumPDFOCRPageCount,
      pages.isSubset(of: source.missing)
    else { throw KnowledgeLibraryError.sourceRefreshUnavailable }
    let extraction = try (extractor ?? contentExtractionService).extractPDF(
      data: source.original, sourceName: document.sourceName, options: options,
      execution: execution, pageNumbers: pages)
    try Task.checkCancellation()
    var merged = source.sections
    for section in extraction.sections {
      guard let locator = section.locator, let page = Self.pdfPageNumber(locator),
        pages.contains(page), merged[page] == nil
      else { throw KnowledgeLibraryError.sourceRefreshUnavailable }
      merged[page] = section
    }
    let sections = merged.keys.sorted().compactMap { merged[$0] }
    guard sections.reduce(0, { $0 + $1.text.utf8.count }) <= 16 * 1024 * 1024 else {
      throw KnowledgeLibraryError.sourceLimitExceeded(document.sourceName)
    }
    let text = normalizedText(from: sections)
    var candidate = KnowledgeImportCandidate(
      existingDocumentID: documentID, expectedCurrentRevisionID: revisionID,
      disposition: extraction.sections.isEmpty ? .duplicate : .update, kind: .pdf,
      title: document.title, authors: document.authors, language: document.language,
      summary: document.summary, tags: document.tags, sourceURL: document.sourceURL,
      sourceName: document.sourceName, sourceModifiedAt: revision.sourceModifiedAt,
      originalFilenameExtension: "pdf", originalData: source.original,
      originalContentHash: revision.originalContentHash, normalizedText: text,
      normalizedContentHash: KnowledgeChunkingService.contentHash(for: text),
      sections: sections, warnings: extraction.warnings)
    candidate.preservesPDFMetadata = true
    let refresh = KnowledgeSourceRefreshPreview(
      documentID: documentID, currentRevision: revision,
      importPreview: KnowledgeImportPreview(
        sourceName: document.sourceName, candidates: [candidate], warnings: extraction.warnings),
      difference: revisionDifferenceService.difference(previousText: source.text, currentText: text)
    )
    return KnowledgePDFRepairPreview(
      refresh: refresh, recovered: extraction.sections,
      stillMissing: pages.filter { merged[$0] == nil }.sorted())
  }

  private func pdfRepairSource(documentID: UUID, revisionID: UUID) throws -> PDFRepairSource {
    try Task.checkCancellation()
    let database = try database()
    guard let document = try database.document(id: documentID),
      document.kind == .pdf, !document.isArchived, document.currentRevisionID == revisionID,
      let revision = try database.revision(id: revisionID), revision.documentID == documentID,
      let reference = revision.originalStorageReference,
      let url = safeStorageFileURL(for: reference)
    else { throw KnowledgeLibraryError.sourceRefreshUnavailable }
    let data = try BoundedFileReader.data(
      at: url, maximumByteCount: KnowledgeLibraryFileReadLimits.binaryDocumentByteCount)
    let text = try normalizedText(revisionID: revisionID)
    guard KnowledgeChunkingService.contentHash(for: data) == revision.originalContentHash,
      KnowledgeChunkingService.contentHash(for: text) == revision.normalizedContentHash,
      let pdf = PDFDocument(data: data), (1...2000).contains(pdf.pageCount)
    else { throw KnowledgeLibraryError.unreadableSource(document.sourceName) }

    // Chunks overlap. Recover exact page text from the normalized artifact and
    // verify every boundary against the stored locator order before merging.
    let locators = try database.indexedPageLocators(documentID: documentID, revisionID: revisionID)
    let sections = try Self.pdfSections(text: text, locators: locators, pageCount: pdf.pageCount)
    return PDFRepairSource(
      document: document, revision: revision, original: data, text: text, sections: sections,
      missing: (1...pdf.pageCount).filter { sections[$0] == nil })
  }

  private static func pdfPageNumber(_ locator: String) -> Int? {
    guard let number = Int(locator.split(separator: " ").dropFirst().first ?? ""),
      locator == "第 \(number) 页" || locator == "第 \(number) 页（OCR）"
    else { return nil }
    return number
  }

  static func pdfSections(
    text: String, locators: [String], pageCount: Int
  ) throws -> [Int: KnowledgeExtractedSection] {
    let unavailable = KnowledgeLibraryError.sourceRefreshUnavailable
    guard !locators.isEmpty, locators.count <= pageCount else { throw unavailable }
    let boundary = try NSRegularExpression(
      pattern: #"(?m)^\[第 [0-9]{1,4} 页(?:（OCR）)?\]$"#)
    var ranges: [NSRange] = []
    boundary.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) {
      match, _, stop in
      if let match { ranges.append(match.range) }
      if ranges.count > locators.count { stop.pointee = true }
    }
    guard ranges.count == locators.count, ranges.first?.location == 0 else { throw unavailable }
    let original = text as NSString
    var last = 0
    var sections: [Int: KnowledgeExtractedSection] = [:]
    for (index, locator) in locators.enumerated() {
      try Task.checkCancellation()
      let marker = ranges[index]
      guard let number = pdfPageNumber(locator), number > last, number <= pageCount,
        original.substring(with: marker) == "[\(locator)]"
      else { throw unavailable }
      let start = NSMaxRange(marker)
      let end = index + 1 < ranges.count ? ranges[index + 1].location : original.length
      let body = original.substring(with: NSRange(location: start, length: end - start))
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !body.isEmpty else { throw unavailable }
      sections[number] = KnowledgeExtractedSection(locator: locator, text: body)
      last = number
    }
    return sections
  }
}
