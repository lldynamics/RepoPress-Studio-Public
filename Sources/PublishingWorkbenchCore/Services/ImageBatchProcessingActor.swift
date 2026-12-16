import Foundation
import os

private let logger = Logger(subsystem: "com.repopress", category: "ImageBatchProcessingActor")

public enum ImageBatchOperation: String, Sendable {
  case removePrivacyMetadata
  case optimizeJPEG
  case convertWebP
  case optimizeSVG
  case resizeLargeImages
  case cropCover16By9

  public var progressTitle: String {
    switch self {
    case .removePrivacyMetadata: CoreL10n.text("清除隐私信息")
    case .optimizeJPEG: CoreL10n.text("压缩 JPEG")
    case .convertWebP: CoreL10n.text("转换 WebP")
    case .optimizeSVG: CoreL10n.text("优化 SVG")
    case .resizeLargeImages: CoreL10n.text("缩放大图")
    case .cropCover16By9: CoreL10n.text("裁剪 16:9 封面")
    }
  }
}

/// Immutable routing ownership for the latest image batch. This survives
/// completion or failure so task-center navigation never follows a later
/// active-profile selection.
public struct ImageBatchTaskOwner: Equatable, Sendable {
  public let profileID: UUID?
  public let draftID: UUID?

  public init(profileID: UUID?, draftID: UUID?) {
    self.profileID = profileID
    self.draftID = draftID
  }
}

public struct ImageBatchProgress: Equatable, Sendable {
  public let operation: ImageBatchOperation
  public let completedDraftCount: Int
  public let totalDraftCount: Int

  public var fractionCompleted: Double {
    guard totalDraftCount > 0 else { return 0 }
    return Double(completedDraftCount) / Double(totalDraftCount)
  }
}

public struct ImageBatchProcessingResult: Sendable {
  public let updatedDraftsByID: [UUID: ArticleDraft]
  public let optimizedCount: Int
  public let skippedCount: Int
  public let savedBytes: Int64
  public let firstMessage: String?
  public let outputDirectory: URL
}

/// A thread-safe cancellation signal that can be observed while a synchronous
/// image encoder or external `cwebp` process is running.
public final class ImageProcessingCancellationToken: Sendable {
  private let state = OSAllocatedUnfairLock(initialState: false)

  public init() {}

  public func cancel() {
    state.withLock { $0 = true }
  }

  public var isCancelled: Bool {
    state.withLock { $0 }
  }

  public func throwIfCancelled() throws {
    if isCancelled {
      throw CancellationError()
    }
  }
}

/// Shared only for the lifetime of a single JPEG batch. Each repeated source
/// has its own reservation, so unrelated encoders can run in parallel. Only
/// the staged URL and outcome are retained, never the decoded image.
struct JPEGBatchReuse: Sendable {
  enum Outcome: Sendable, Equatable {
    case smaller(URL, Int64)
    case unchanged
    case unsupported
  }

  private struct Entry: Sendable {
    let digest: Data
    let outcome: Outcome
  }

  private let shared: [String: OSAllocatedUnfairLock<Entry?>]

  init(drafts: [ArticleDraft], selected: [UUID: Set<UUID>]) {
    var seen = Set<String>()
    var shared: [String: OSAllocatedUnfairLock<Entry?>] = [:]
    for draft in drafts {
      for attachment in draft.attachments where attachment.mediaKind == .image {
        guard selected[draft.id]?.contains(attachment.id) != false,
          let path = attachment.sourceFilePath,
          !seen.insert(path).inserted, shared[path] == nil
        else { continue }
        shared[path] = OSAllocatedUnfairLock(initialState: nil)
      }
    }
    self.shared = shared
  }

  func result(
    for source: URL, byteCount: Int64, cancellationToken: ImageProcessingCancellationToken?,
    encode: @Sendable () throws -> Outcome
  ) throws -> Outcome {
    guard let reservation = shared[source.path] else { return try encode() }
    return try reservation.withLock { cached in
      try Task.checkCancellation()
      try cancellationToken?.throwIfCancelled()
      let limit = Int(clamping: byteCount)
      let digest = try BoundedFileReader.sha256(at: source, maximumByteCount: limit)
      if let cached, cached.digest == digest { return cached.outcome }
      let outcome = try encode()
      guard try BoundedFileReader.sha256(at: source, maximumByteCount: limit) == digest else {
        throw ImageWorkbenchError.cannotCreateOptimizedImage(source.lastPathComponent)
      }
      cached = Entry(digest: digest, outcome: outcome)
      return outcome
    }
  }
}

/// Serializes image work away from the main actor. Admission is bounded by
/// both CPU slots and an estimated decoded-memory budget, while cancellation
/// remains deterministic between drafts.
public actor ImageBatchProcessingActor {
  private let service: SiteImageWorkbenchService
  private let memoryBudget: ImageBatchMemoryBudget

  public init(
    service: SiteImageWorkbenchService = SiteImageWorkbenchService(),
    memoryBudget: ImageBatchMemoryBudget = .automatic()
  ) {
    self.service = service
    self.memoryBudget = memoryBudget
  }

  public func process(
    operation: ImageBatchOperation,
    drafts: [ArticleDraft],
    includedAttachmentIDsByDraftID: [UUID: Set<UUID>] = [:],
    reservingPathsIn otherDrafts: [ArticleDraft] = [],
    destinationRoot: URL,
    cancellationToken: ImageProcessingCancellationToken,
    progress: @MainActor @Sendable @escaping (ImageBatchProgress) -> Void
  ) async throws -> ImageBatchProcessingResult {
    let webPPaths =
      operation == .convertWebP
      ? try WebPConversionPathPlanner.plan(
        drafts: drafts, reservingPathsIn: otherDrafts,
        includedAttachmentIDsByDraftID: includedAttachmentIDsByDraftID
      ) : [:]
    let outputDirectory =
      destinationRoot
      .appendingPathComponent(".image-batch-\(UUID().uuidString)", isDirectory: true)
    var keepOutputDirectory = false
    defer {
      if !keepOutputDirectory {
        do {
          try FileManager.default.removeItem(at: outputDirectory)
        } catch {
          logger.warning(
            "无法删除输出目录 \(outputDirectory.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
          )
        }
      }
    }

    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
    await progress(
      ImageBatchProgress(
        operation: operation, completedDraftCount: 0, totalDraftCount: drafts.count))

    var updatedDraftsByID: [UUID: ArticleDraft] = [:]
    var optimizedCount = 0
    var skippedCount = 0
    var savedBytes: Int64 = 0
    var firstMessageByDraftIndex: [Int: String] = [:]

    // Image encoders are CPU and memory heavy. Admission is bounded by both
    // CPU slots and estimated decoded bytes; an oversized draft runs alone.
    // Drafts receive separate staging directories because imported or legacy
    // drafts can share an attachment UUID.
    let service = self.service
    let jpegReuse = JPEGBatchReuse(
      drafts: operation == .optimizeJPEG ? drafts : [], selected: includedAttachmentIDsByDraftID)
    let workItems = drafts.enumerated().map { index, draft in
      ImageBatchMemoryScheduler.WorkItem(
        index: index,
        estimatedBytes: memoryBudget.estimatedBytes(
          for: draft,
          includedAttachmentIDs: includedAttachmentIDsByDraftID[draft.id],
          operation: operation
        )
      )
    }
    var completedDraftCount = 0
    try await withThrowingTaskGroup(
      of: (Int, ImageOptimizationResult).self
    ) { group in
      var scheduler = ImageBatchMemoryScheduler(
        cpuLimit: min(drafts.count, memoryBudget.cpuLimit),
        byteBudget: memoryBudget.byteBudget
      )

      func addRunnableTasks() throws {
        try cancellationToken.throwIfCancelled()
        while let workItem = scheduler.nextRunnable(in: workItems) {
          guard scheduler.acquire(workItem) else { break }
          let draftIndex = workItem.index
          let draft = drafts[draftIndex]
          let includedAttachmentIDs = includedAttachmentIDsByDraftID[draft.id]
          let draftOutputDirectory = outputDirectory.appendingPathComponent(
            draft.id.uuidString,
            isDirectory: true
          )
          group.addTask {
            try Task.checkCancellation()
            try cancellationToken.throwIfCancelled()
            try FileManager.default.createDirectory(
              at: draftOutputDirectory,
              withIntermediateDirectories: true
            )
            let result = try Self.process(
              service: service,
              operation: operation,
              draft: draft,
              includedAttachmentIDs: includedAttachmentIDs,
              jpegReuse: jpegReuse,
              webPPaths: webPPaths[draft.id] ?? [:],
              destinationDirectory: draftOutputDirectory,
              cancellationToken: cancellationToken
            )
            try Task.checkCancellation()
            try cancellationToken.throwIfCancelled()
            return (draftIndex, result)
          }
        }
      }

      try addRunnableTasks()

      while let (draftIndex, result) = try await group.next() {
        _ = scheduler.complete(index: draftIndex)
        try cancellationToken.throwIfCancelled()
        let draft = drafts[draftIndex]
        if result.optimizedCount > 0 {
          updatedDraftsByID[draft.id] = result.draft
        }
        optimizedCount += result.optimizedCount
        skippedCount += result.skippedCount
        savedBytes += result.savedBytes
        if let message = result.messages.first {
          firstMessageByDraftIndex[draftIndex] = message
        }
        completedDraftCount += 1
        await progress(
          ImageBatchProgress(
            operation: operation,
            completedDraftCount: completedDraftCount,
            totalDraftCount: drafts.count
          ))
        try addRunnableTasks()
      }
    }

    try cancellationToken.throwIfCancelled()
    keepOutputDirectory = true
    let firstMessage = drafts.indices.lazy.compactMap { firstMessageByDraftIndex[$0] }.first
    return ImageBatchProcessingResult(
      updatedDraftsByID: updatedDraftsByID,
      optimizedCount: optimizedCount,
      skippedCount: skippedCount,
      savedBytes: savedBytes,
      firstMessage: firstMessage,
      outputDirectory: outputDirectory
    )
  }

  private nonisolated static func process(
    service: SiteImageWorkbenchService,
    operation: ImageBatchOperation,
    draft: ArticleDraft,
    includedAttachmentIDs: Set<UUID>?,
    jpegReuse: JPEGBatchReuse,
    webPPaths: [UUID: WebPConversionPathPlanner.Paths],
    destinationDirectory: URL,
    cancellationToken: ImageProcessingCancellationToken
  ) throws -> ImageOptimizationResult {
    switch operation {
    case .removePrivacyMetadata:
      return try service.sanitizeImagePrivacyAttachments(
        draft: draft,
        destinationDirectory: destinationDirectory,
        cancellationToken: cancellationToken,
        includedAttachmentIDs: includedAttachmentIDs
      )
    case .optimizeJPEG:
      return try service.optimizeJPEGAttachments(
        draft: draft,
        destinationDirectory: destinationDirectory,
        cancellationToken: cancellationToken,
        includedAttachmentIDs: includedAttachmentIDs,
        reuse: jpegReuse
      )
    case .convertWebP:
      return try service.convertAttachmentsToWebP(
        draft: draft,
        destinationDirectory: destinationDirectory,
        quality: 0.78,
        cancellationToken: cancellationToken,
        includedAttachmentIDs: includedAttachmentIDs,
        plannedPaths: webPPaths
      )
    case .optimizeSVG:
      return try service.optimizeSVGAttachments(
        draft: draft,
        destinationDirectory: destinationDirectory,
        cancellationToken: cancellationToken,
        includedAttachmentIDs: includedAttachmentIDs
      )
    case .resizeLargeImages:
      return try service.resizeLargeAttachments(
        draft: draft,
        destinationDirectory: destinationDirectory,
        cancellationToken: cancellationToken,
        includedAttachmentIDs: includedAttachmentIDs
      )
    case .cropCover16By9:
      guard let coverAttachmentID = draft.coverAttachmentID else {
        return ImageOptimizationResult(
          draft: draft,
          optimizedCount: 0,
          skippedCount: 1,
          savedBytes: 0,
          messages: ["请先设置封面图，再裁剪 16:9 封面。"]
        )
      }
      return try service.cropAttachmentToAspectRatio(
        draft: draft,
        attachmentID: coverAttachmentID,
        destinationDirectory: destinationDirectory,
        aspectWidth: 16,
        aspectHeight: 9
      )
    }
  }
}
