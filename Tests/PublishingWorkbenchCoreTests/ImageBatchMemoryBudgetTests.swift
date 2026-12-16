import CoreGraphics
import Foundation
import ImageIO
import PublishingDomainContracts
import UniformTypeIdentifiers
import XCTest

@testable import PublishingWorkbenchCore

final class ImageBatchMemoryBudgetTests: XCTestCase {
  func testAutomaticBudgetHasStableBoundsAndCPULimit() {
    let tinyMachine = ImageBatchMemoryBudget(
      physicalMemory: 1,
      activeProcessorCount: 0
    )
    XCTAssertEqual(tinyMachine.byteBudget, ImageBatchMemoryBudget.minimumTotalBytes)
    XCTAssertEqual(tinyMachine.cpuLimit, 1)

    let largeMachine = ImageBatchMemoryBudget(
      physicalMemory: UInt64.max,
      activeProcessorCount: 16
    )
    XCTAssertEqual(largeMachine.byteBudget, ImageBatchMemoryBudget.maximumTotalBytes)
    XCTAssertEqual(largeMachine.cpuLimit, 8)
  }

  func testEstimatedDraftBytesUsesImageAttachmentsAndDecodeMultiplier() {
    let image = DraftAttachment(
      originalFilename: "hero.jpg",
      relativePublishPath: "/images/hero.jpg",
      repositoryPath: "static/images/hero.jpg",
      byteSize: 10
    )
    let video = DraftAttachment(
      originalFilename: "movie.mp4",
      relativePublishPath: "/media/movie.mp4",
      repositoryPath: "static/media/movie.mp4",
      byteSize: 10_000
    )
    let draft = ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      title: "Budget",
      slug: "budget",
      attachments: [image, video]
    )
    let budget = ImageBatchMemoryBudget(
      cpuLimit: 2,
      byteBudget: 100,
      decodeMultiplier: 4,
      unknownAttachmentBytes: 2
    )

    XCTAssertEqual(budget.estimatedBytes(for: draft), 40)
    XCTAssertEqual(
      budget.estimatedBytes(for: draft, includedAttachmentIDs: [video.id]),
      1
    )
    XCTAssertEqual(
      budget.estimatedBytes(for: draft, operation: .optimizeSVG),
      1
    )
  }

  func testSmallItemsCanRunInParallelWithoutExceedingByteBudget() {
    var scheduler = ImageBatchMemoryScheduler(cpuLimit: 3, byteBudget: 100)
    let items = [
      ImageBatchMemoryScheduler.WorkItem(index: 0, estimatedBytes: 40),
      ImageBatchMemoryScheduler.WorkItem(index: 1, estimatedBytes: 40),
      ImageBatchMemoryScheduler.WorkItem(index: 2, estimatedBytes: 40),
    ]

    XCTAssertTrue(scheduler.acquire(items[0]))
    XCTAssertTrue(scheduler.acquire(items[1]))
    XCTAssertFalse(scheduler.acquire(items[2]))
    XCTAssertEqual(scheduler.runningBytes, 80)
    XCTAssertLessThanOrEqual(scheduler.peakRunningBytes, 100)

    XCTAssertTrue(scheduler.complete(index: 0))
    XCTAssertTrue(scheduler.acquire(items[2]))
    XCTAssertLessThanOrEqual(scheduler.peakRunningBytes, 100)
  }

  func testKnownPixelDimensionsUseDecodedSurfaceWithoutCompressedFallbackFloor() throws {
    let imageURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("image-budget-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: imageURL) }
    let png = try XCTUnwrap(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl7mAAAAABJRU5ErkJggg=="
      )
    )
    try png.write(to: imageURL)
    let image = DraftAttachment(
      originalFilename: imageURL.lastPathComponent,
      relativePublishPath: "/images/pixel.png",
      repositoryPath: "static/images/pixel.png",
      byteSize: 1,
      sourceFilePath: imageURL.path
    )
    let draft = ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      title: "Pixel budget",
      slug: "pixel-budget",
      attachments: [image]
    )
    let budget = ImageBatchMemoryBudget(
      cpuLimit: 1,
      byteBudget: 1,
      decodeMultiplier: 16,
      unknownAttachmentBytes: 1_024 * 1_024
    )

    XCTAssertEqual(
      budget.estimatedBytes(for: draft),
      ImageBatchMemoryBudget.decodedBytesPerPixel
        * ImageBatchMemoryBudget.decodedBufferMultiplier
    )
  }

  func testOversizedItemRunsAloneAndCancellationPreventsRefill() {
    var scheduler = ImageBatchMemoryScheduler(cpuLimit: 4, byteBudget: 100)
    let oversized = ImageBatchMemoryScheduler.WorkItem(index: 0, estimatedBytes: 250)
    let small = ImageBatchMemoryScheduler.WorkItem(index: 1, estimatedBytes: 20)

    XCTAssertTrue(scheduler.acquire(oversized))
    XCTAssertTrue(scheduler.runningBytes > scheduler.byteBudget)
    XCTAssertFalse(scheduler.acquire(small))
    XCTAssertTrue(scheduler.complete(index: oversized.index))
    XCTAssertTrue(scheduler.acquire(small))
    scheduler.cancel()
    XCTAssertFalse(
      scheduler.acquire(
        ImageBatchMemoryScheduler.WorkItem(index: 2, estimatedBytes: 20)
      ))
    XCTAssertNil(
      scheduler.nextRunnable(in: [
        ImageBatchMemoryScheduler.WorkItem(index: 3, estimatedBytes: 20)
      ]))
  }
}

final class JPEGBatchReuseTests: XCTestCase {
  func testJPEGCompressionSkipsMislabeledPNGInPreviewAndExecution() throws {
    let directory = try makeTemporaryDirectory()
    let source = directory.appendingPathComponent("transparent.jpg")
    let output = directory.appendingPathComponent("out")
    try writeSource(at: source, type: .png)
    let original = try Data(contentsOf: source)
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "PNG",
      attachments: [
        DraftAttachment(
          originalFilename: "transparent.jpg", relativePublishPath: "/images/transparent.jpg",
          repositoryPath: "static/images/transparent.jpg", sourceFilePath: source.path)
      ])
    let service = SiteImageWorkbenchService()
    let report = service.report(draft: draft, profile: profile)
    XCTAssertEqual(report.optimizableJPEGCount, 0)
    XCTAssertEqual(report.items.first?.dimensions?.width, 360)
    let result = try service.optimizeJPEGAttachments(draft: draft, destinationDirectory: output)
    XCTAssertEqual(result.optimizedCount, 0)
    XCTAssertEqual(result.skippedCount, 1)
    XCTAssertEqual(result.draft, draft)
    XCTAssertEqual(try Data(contentsOf: source), original)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
  }

  func testJPEGReuseChecksBytesAndCachesNoSavingsOnlyWithinABatch() throws {
    let directory = try makeTemporaryDirectory()
    let source = directory.appendingPathComponent("shared.jpg")
    try Data([1, 2, 3]).write(to: source)
    let drafts = sharedDrafts(source: source)
    let reuse = JPEGBatchReuse(drafts: drafts, selected: [:])
    let first = try reuse.result(for: source, byteCount: 3, cancellationToken: nil) { .unchanged }
    let next = try reuse.result(for: source, byteCount: 3, cancellationToken: nil) {
      XCTFail("A second reference should not repeat an unprofitable encode")
      return .unsupported
    }
    XCTAssertEqual(first, next)
    try Data([3, 2, 1]).write(to: source, options: .atomic)
    let updated = try reuse.result(for: source, byteCount: 3, cancellationToken: nil) {
      .smaller(source, 1)
    }
    XCTAssertEqual(updated, .smaller(source, 1))
    let token = ImageProcessingCancellationToken()
    token.cancel()
    XCTAssertThrowsError(
      try reuse.result(for: source, byteCount: 3, cancellationToken: token) { .unchanged }
    ) { XCTAssertTrue($0 is CancellationError) }
    let newBatch = JPEGBatchReuse(drafts: drafts, selected: [:])
    XCTAssertEqual(
      try newBatch.result(for: source, byteCount: 3, cancellationToken: nil) { .unchanged },
      .unchanged)
  }

  func testJPEGSharedSourceAcrossDraftsHasIndependentCopiesAndHonorsSelection() async throws {
    let directory = try makeTemporaryDirectory()
    let source = directory.appendingPathComponent("shared.jpg")
    try writeSource(at: source, type: .jpeg)
    let original = try Data(contentsOf: source)
    let drafts = sharedDrafts(source: source)
    let result = try await ImageBatchProcessingActor(
      memoryBudget: ImageBatchMemoryBudget(cpuLimit: 2, byteBudget: 128 * 1_024 * 1_024)
    ).process(
      operation: .optimizeJPEG, drafts: drafts,
      includedAttachmentIDsByDraftID: [drafts[2].id: []],
      destinationRoot: directory, cancellationToken: ImageProcessingCancellationToken(),
      progress: { _ in })
    XCTAssertEqual(result.optimizedCount, 2)
    XCTAssertNil(result.updatedDraftsByID[drafts[2].id])
    let copies = try drafts.prefix(2).map { draft in
      let updated = try XCTUnwrap(result.updatedDraftsByID[draft.id])
      XCTAssertEqual(updated.bodyMarkdown, draft.bodyMarkdown)
      let copy = try XCTUnwrap(updated.attachments.first)
      XCTAssertEqual(copy.repositoryPath, draft.attachments.first?.repositoryPath)
      let url = URL(fileURLWithPath: try XCTUnwrap(copy.sourceFilePath))
      XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, draft.id.uuidString)
      return url
    }
    let bytes = try Data(contentsOf: copies[0])
    XCTAssertLessThan(bytes.count, original.count)
    XCTAssertEqual(result.savedBytes, 2 * Int64(original.count - bytes.count))
    XCTAssertEqual(try Data(contentsOf: copies[1]), bytes)
    try Data([1]).write(to: copies[0])
    XCTAssertEqual(try Data(contentsOf: copies[1]), bytes)
    XCTAssertEqual(try Data(contentsOf: source), original)
  }

  func testCancellationRemovesStagedJPEGAndPreservesSharedSource() async throws {
    let directory = try makeTemporaryDirectory()
    let source = directory.appendingPathComponent("shared.jpg")
    try writeSource(at: source, type: .jpeg)
    let original = try Data(contentsOf: source)
    let token = ImageProcessingCancellationToken()
    let actor = ImageBatchProcessingActor(
      memoryBudget: ImageBatchMemoryBudget(cpuLimit: 1, byteBudget: 128 * 1_024 * 1_024))
    do {
      _ = try await actor.process(
        operation: .optimizeJPEG, drafts: sharedDrafts(source: source),
        destinationRoot: directory, cancellationToken: token
      ) { progress in
        if progress.completedDraftCount == 1 { token.cancel() }
      }
      XCTFail("The batch should stop after the first draft")
    } catch is CancellationError {
      XCTAssertTrue(token.isCancelled)
    }
    let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    XCTAssertEqual(remaining, ["shared.jpg"])
    XCTAssertEqual(try Data(contentsOf: source), original)
  }

  private func sharedDrafts(source: URL) -> [ArticleDraft] {
    let attachment = DraftAttachment(
      originalFilename: "shared.jpg", relativePublishPath: "/images/shared.jpg",
      repositoryPath: "static/images/shared.jpg", sourceFilePath: source.path)
    return (0..<3).map { index in
      ArticleDraft(
        siteProfileID: SiteProfile.defaultProfile.id, title: "Draft \(index)",
        bodyMarkdown: "![Image](/images/shared.jpg)", attachments: [attachment])
    }
  }

  private func makeTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: directory) }
    return directory
  }

  private func writeSource(at url: URL, type: UTType) throws {
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 360, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    // Leave a transparent margin for the PNG and use detailed stripes for JPEG.
    for x in 0..<360 {
      context.setFillColor(red: CGFloat(x % 3) / 2, green: CGFloat(x % 7) / 6, blue: 1, alpha: 1)
      context.fill(CGRect(x: x, y: 8, width: 1, height: 164))
    }
    let image = try XCTUnwrap(context.makeImage())
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    let options = [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary
    CGImageDestinationAddImage(destination, image, options)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
  }
}
