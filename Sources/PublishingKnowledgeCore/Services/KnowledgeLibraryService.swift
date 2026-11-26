import Foundation
import PublishingCoreSupport

enum KnowledgeLibraryFileReadLimits {
  static let textDocumentByteCount = 64 * 1_024 * 1_024
  static let binaryDocumentByteCount = 128 * 1_024 * 1_024
}

enum KnowledgeImportInstalledArtifact {
  case created(destinationURL: URL)
  case replaced(destinationURL: URL, backupURL: URL)
}

public final class KnowledgeLibraryService: @unchecked Sendable {
  public static let parserVersion = 7

  public static func defaultRootURL(fileManager: FileManager = .default) -> URL {
    let supportURL =
      fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? fileManager.temporaryDirectory
    return
      supportURL
      .appendingPathComponent("PersonalSitePublisherMac", isDirectory: true)
      .appendingPathComponent("KnowledgeLibrary", isDirectory: true)
  }

  public static func applyPendingRestoreIfNeeded(
    rootURL: URL? = nil,
    fileManager: FileManager = .default
  ) -> KnowledgeLibraryRestoreStartupOutcome {
    let resolvedRootURL = rootURL ?? defaultRootURL(fileManager: fileManager)
    do {
      let result = try KnowledgeLibraryBackupService(
        rootURL: resolvedRootURL,
        fileManager: fileManager
      ).applyPendingRestoreIfNeeded()
      return result.map(KnowledgeLibraryRestoreStartupOutcome.restored) ?? .none
    } catch {
      return .failed(error.localizedDescription)
    }
  }

  public let allowsCloudTransfers: Bool
  public let rootURL: URL
  let databaseLock = NSLock()
  let storageMutationLock = NSLock()
  var cachedDatabase: KnowledgeDatabase?
  private var isCacheRetentionEnabled = true
  private var cacheRetentionGeneration: UInt64 = 0
  let semanticBackfillLock = NSLock()
  var backfilledSemanticModelIDs: Set<String> = []
  var inflightSemanticModelIDs: Set<String> = []
  var semanticBackfillTasks: [String: Task<Void, Never>] = [:]
  var semanticBackfillGeneration = 0
  let chunkingService: KnowledgeChunkingService
  let semanticEmbeddingService: KnowledgeSemanticEmbeddingService
  let searchPresentationService = KnowledgeSearchPresentationService()
  let searchDiversificationService = KnowledgeSearchDiversificationService()
  let revisionDifferenceService = KnowledgeRevisionDifferenceService()
  let webContentSanitizer = KnowledgeWebContentSanitizer()
  let contentExtractionService = KnowledgeContentExtractionService(
    htmlExtractor: { data, sourceName in
      try KnowledgeContentExtractionHTMLAdapter.extract(
        data: data,
        sourceName: sourceName
      )
    }
  )
  let fileManager: FileManager
  let searchCancellationCheck: @Sendable () throws -> Void
  // Internal test seam: post-commit cleanup must never make a committed note
  // unavailable. Production leaves this nil and uses normal cleanup.
  var notePostCommitCleanup: ((Set<String>) throws -> Void)?

  public convenience init(
    rootURL: URL? = nil,
    chunkingService: KnowledgeChunkingService = KnowledgeChunkingService(),
    fileManager: FileManager = .default
  ) {
    self.init(
      rootURL: rootURL, allowsCloudTransfers: true,
      chunkingService: chunkingService, fileManager: fileManager)
  }

  public convenience init(
    rootURL: URL? = nil,
    allowsCloudTransfers: Bool,
    chunkingService: KnowledgeChunkingService = KnowledgeChunkingService(),
    fileManager: FileManager = .default
  ) {
    self.init(
      rootURL: rootURL,
      allowsCloudTransfers: allowsCloudTransfers,
      chunkingService: chunkingService,
      fileManager: fileManager,
      searchCancellationCheck: { try Task.checkCancellation() }
    )
  }

  convenience init(
    rootURL: URL? = nil,
    chunkingService: KnowledgeChunkingService = KnowledgeChunkingService(),
    fileManager: FileManager = .default,
    semanticEmbeddingService: KnowledgeSemanticEmbeddingService =
      KnowledgeSemanticEmbeddingService(),
    searchCancellationCheck: @escaping @Sendable () throws -> Void
  ) {
    self.init(
      rootURL: rootURL, allowsCloudTransfers: true,
      chunkingService: chunkingService, fileManager: fileManager,
      semanticEmbeddingService: semanticEmbeddingService,
      searchCancellationCheck: searchCancellationCheck)
  }

  init(
    rootURL: URL? = nil,
    allowsCloudTransfers: Bool,
    chunkingService: KnowledgeChunkingService = KnowledgeChunkingService(),
    fileManager: FileManager = .default,
    semanticEmbeddingService: KnowledgeSemanticEmbeddingService =
      KnowledgeSemanticEmbeddingService(),
    searchCancellationCheck: @escaping @Sendable () throws -> Void
  ) {
    self.allowsCloudTransfers = allowsCloudTransfers
    self.rootURL = rootURL ?? Self.defaultRootURL(fileManager: fileManager)
    self.chunkingService = chunkingService
    self.semanticEmbeddingService = semanticEmbeddingService
    self.fileManager = fileManager
    self.searchCancellationCheck = searchCancellationCheck
  }

  func database() throws -> KnowledgeDatabase {
    databaseLock.lock()
    defer { databaseLock.unlock() }
    if let cachedDatabase { return cachedDatabase }
    let database = try KnowledgeDatabase(fileURL: rootURL.appendingPathComponent("library.sqlite"))
    database.semanticFlatVectorIndexes.setCacheRetentionEnabled(
      isCacheRetentionEnabled, generation: cacheRetentionGeneration
    )
    cachedDatabase = database
    return database
  }

  /// Updates local-only semantic embedding providers (loopback `/v1/embeddings`
  /// or local `.mlmodelc`) and resets backfill tracking so new vectors build incrementally.
  public func applyLocalEmbeddingConfiguration(
    _ configuration: KnowledgeLocalEmbeddingConfiguration
  ) {
    semanticEmbeddingService.updateProviders(configuration.makeProviders())
    semanticBackfillLock.lock()
    backfilledSemanticModelIDs.removeAll()
    semanticBackfillGeneration &+= 1
    semanticBackfillLock.unlock()
  }

  /// Changes only rebuildable in-memory snapshots; this never opens the database.
  public func setCacheRetentionEnabled(_ isEnabled: Bool, generation: UInt64) {
    databaseLock.lock()
    defer { databaseLock.unlock() }
    guard generation >= cacheRetentionGeneration else { return }
    cacheRetentionGeneration = generation
    isCacheRetentionEnabled = isEnabled
    cachedDatabase?.semanticFlatVectorIndexes.setCacheRetentionEnabled(
      isEnabled, generation: generation
    )
  }
}
