import Foundation
import os

/// Progress callbacks run on the import worker. UI clients should forward these
/// snapshots to their actor and ignore updates from cancelled/stale previews.
public enum KnowledgeImportProgress: Equatable, Sendable {
  case readingSource(sourceName: String)
  case recognizingPDFPage(sourceName: String, pageNumber: Int, pageCount: Int, isRetry: Bool)
}

/// One preview's cancellation scope. Native Vision work remains confined to its
/// worker; cancellation rejects its result and prevents subsequent pages/retries.
package final class KnowledgeImportExecution: Sendable {
  private let cancelled = OSAllocatedUnfairLock(initialState: false)
  private let progress: (@Sendable (KnowledgeImportProgress) -> Void)?

  init(progress: (@Sendable (KnowledgeImportProgress) -> Void)? = nil) {
    self.progress = progress
  }

  func report(_ value: KnowledgeImportProgress) {
    if !cancelled.withLock({ $0 }) { progress?(value) }
  }

  func cancel() { cancelled.withLock { $0 = true } }

  func checkCancellation() throws {
    try Task.checkCancellation()
    if cancelled.withLock({ $0 }) { throw CancellationError() }
  }
}

public struct KnowledgeImportOptions: Hashable, Sendable {
  public var performsPDFOCR: Bool
  public var performsImageOCR: Bool
  public var maximumPDFOCRPageCount: Int

  public init(
    performsPDFOCR: Bool = true,
    performsImageOCR: Bool = true,
    maximumPDFOCRPageCount: Int = 200
  ) {
    self.performsPDFOCR = performsPDFOCR
    self.performsImageOCR = performsImageOCR
    self.maximumPDFOCRPageCount = min(max(maximumPDFOCRPageCount, 1), 500)
  }
}
public enum KnowledgeImportDestination: Hashable, Sendable {
  case preserveExisting
  case unfiled
  case folder(UUID)
}

public struct KnowledgeImportCandidate: Identifiable, Hashable, Sendable {
  public var id: UUID
  public var existingDocumentID: UUID?
  /// The current revision observed by the preview. Updates without a baseline
  /// require a fresh preview instead of inferring one during commit.
  public var expectedCurrentRevisionID: UUID?
  public var disposition: KnowledgeImportDisposition
  public var kind: KnowledgeDocumentKind
  public var title: String
  public var authors: [String]
  public var language: String?
  public var summary: String
  public var tags: [String]
  public var sourceURL: URL?
  public var sourceName: String
  public var sourceModifiedAt: Date?
  public var allowsLocalSemanticIndex: Bool?
  public var allowsRemoteAIUse: Bool?

  @available(*, deprecated, message: "请使用 allowsLocalSemanticIndex 或 allowsRemoteAIUse")
  public var allowsAIUse: Bool? {
    get { allowsRemoteAIUse }
    set { allowsRemoteAIUse = newValue }
  }
  public var originalFilenameExtension: String?
  public var imageMetadata: KnowledgeImageMetadata?
  public var originalData: Data?
  public var capturedText: String?
  public var originalContentHash: String
  public var normalizedText: String
  public var normalizedContentHash: String
  public var sections: [KnowledgeExtractedSection]
  public var warnings: [String]

  public init(
    id: UUID = UUID(),
    existingDocumentID: UUID? = nil,
    expectedCurrentRevisionID: UUID? = nil,
    disposition: KnowledgeImportDisposition = .new,
    kind: KnowledgeDocumentKind,
    title: String,
    authors: [String] = [],
    language: String? = nil,
    summary: String = "",
    tags: [String] = [],
    sourceURL: URL? = nil,
    sourceName: String,
    sourceModifiedAt: Date? = nil,
    allowsLocalSemanticIndex: Bool? = nil,
    allowsRemoteAIUse: Bool? = nil,
    allowsAIUse: Bool? = nil,
    originalFilenameExtension: String? = nil,
    imageMetadata: KnowledgeImageMetadata? = nil,
    originalData: Data? = nil,
    capturedText: String? = nil,
    originalContentHash: String,
    normalizedText: String,
    normalizedContentHash: String,
    sections: [KnowledgeExtractedSection],
    warnings: [String] = []
  ) {
    self.id = id
    self.existingDocumentID = existingDocumentID
    self.expectedCurrentRevisionID = expectedCurrentRevisionID
    self.disposition = disposition
    self.kind = kind
    self.title = title
    self.authors = authors
    self.language = language
    self.summary = summary
    self.tags = tags
    self.sourceURL = sourceURL
    self.sourceName = sourceName
    self.sourceModifiedAt = sourceModifiedAt
    self.allowsLocalSemanticIndex = allowsLocalSemanticIndex
    self.allowsRemoteAIUse = allowsRemoteAIUse ?? allowsAIUse
    self.originalFilenameExtension = originalFilenameExtension
    self.imageMetadata = imageMetadata
    self.originalData = originalData
    self.capturedText = capturedText
    self.originalContentHash = originalContentHash
    self.normalizedText = normalizedText
    self.normalizedContentHash = normalizedContentHash
    self.sections = sections
    self.warnings = warnings
  }
}
public struct KnowledgeImportPreview: Hashable, Sendable {
  public var sourceName: String
  public var candidates: [KnowledgeImportCandidate]
  public var warnings: [String]

  public init(sourceName: String, candidates: [KnowledgeImportCandidate], warnings: [String] = []) {
    self.sourceName = sourceName
    self.candidates = candidates
    self.warnings = warnings
  }

  public var newCount: Int { candidates.filter { $0.disposition == .new }.count }
  public var updateCount: Int { candidates.filter { $0.disposition == .update }.count }
  public var duplicateCount: Int { candidates.filter { $0.disposition == .duplicate }.count }
  public var importableCount: Int { newCount + updateCount }
}

public struct KnowledgeImportResult: Hashable, Sendable {
  public var insertedCount: Int
  public var updatedCount: Int
  public var skippedCount: Int
  public var documentIDs: [UUID]

  public init(
    insertedCount: Int,
    updatedCount: Int,
    skippedCount: Int,
    documentIDs: [UUID] = []
  ) {
    self.insertedCount = insertedCount
    self.updatedCount = updatedCount
    self.skippedCount = skippedCount
    self.documentIDs = documentIDs
  }
}

public struct KnowledgeDocumentDeletionReport: Hashable, Sendable {
  public var removedStoredFileCount: Int
  public var failedStoredFileCount: Int

  public init(
    removedStoredFileCount: Int,
    failedStoredFileCount: Int
  ) {
    self.removedStoredFileCount = max(0, removedStoredFileCount)
    self.failedStoredFileCount = max(0, failedStoredFileCount)
  }
}

public struct KnowledgeRecycleBinCleanupSummary: Hashable, Sendable {
  public var requestedDocumentCount: Int
  public var removedDocumentCount: Int
  public var failedDocumentCount: Int
  public var removedStoredFileCount: Int
  public var failedStoredFileCount: Int

  public init(
    requestedDocumentCount: Int,
    removedDocumentCount: Int,
    failedDocumentCount: Int,
    removedStoredFileCount: Int,
    failedStoredFileCount: Int
  ) {
    self.requestedDocumentCount = max(0, requestedDocumentCount)
    self.removedDocumentCount = max(0, removedDocumentCount)
    self.failedDocumentCount = max(0, failedDocumentCount)
    self.removedStoredFileCount = max(0, removedStoredFileCount)
    self.failedStoredFileCount = max(0, failedStoredFileCount)
  }
}

public struct KnowledgeBatchExportReport: Hashable, Sendable {
  public var exportedDocumentCount: Int
  public var destinationDirectory: URL

  public init(exportedDocumentCount: Int, destinationDirectory: URL) {
    self.exportedDocumentCount = max(0, exportedDocumentCount)
    self.destinationDirectory = destinationDirectory
  }
}

public enum KnowledgeImportFolderSuggestionReason: String, Codable, Hashable, Sendable {
  case sourceDomain = "source-domain"
  case author
  case tag
}

public struct KnowledgeImportFolderSuggestion: Hashable, Sendable {
  public var folder: KnowledgeFolder
  public var score: Double
  public var reasons: [KnowledgeImportFolderSuggestionReason]

  public init(
    folder: KnowledgeFolder,
    score: Double,
    reasons: [KnowledgeImportFolderSuggestionReason]
  ) {
    self.folder = folder
    self.score = score
    self.reasons = reasons
  }
}

public struct KnowledgeImportOrganizationSuggestions: Hashable, Sendable {
  public var folders: [KnowledgeImportFolderSuggestion]
  public var tags: [String]

  public init(folders: [KnowledgeImportFolderSuggestion], tags: [String]) {
    self.folders = folders
    self.tags = tags
  }
}
