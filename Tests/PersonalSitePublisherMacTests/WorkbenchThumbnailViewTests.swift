import CoreGraphics
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers
import XCTest
@testable import PersonalSitePublisherMac

final class WorkbenchThumbnailViewTests: XCTestCase {
  func testRequestConvertsPixelBudgetToDisplayPoints() {
    let request = WorkbenchThumbnailRequest(
      fileURL: URL(fileURLWithPath: "/tmp/example.png"),
      maxPixelSize: 512,
      displayScale: 2
    )

    XCTAssertEqual(request.quickLookRequest.size, CGSize(width: 256, height: 256))
    XCTAssertEqual(request.quickLookRequest.scale, 2)
    XCTAssertEqual(request.quickLookRequest.representationTypes, .thumbnail)
  }

  func testRequestClampsPixelBudget() {
    let tooSmall = WorkbenchThumbnailRequest(
      fileURL: URL(fileURLWithPath: "/tmp/small.png"),
      maxPixelSize: 0,
      displayScale: 1
    )
    let tooLarge = WorkbenchThumbnailRequest(
      fileURL: URL(fileURLWithPath: "/tmp/large.png"),
      maxPixelSize: 8_192,
      displayScale: 1
    )

    XCTAssertEqual(tooSmall.quickLookRequest.size, CGSize(width: 1, height: 1))
    XCTAssertEqual(tooLarge.quickLookRequest.size, CGSize(width: 4_096, height: 4_096))
  }

  func testRequestFallsBackToUnitScaleForInvalidDisplayScale() {
    let request = WorkbenchThumbnailRequest(
      fileURL: URL(fileURLWithPath: "/tmp/example.png"),
      maxPixelSize: 128,
      displayScale: .nan
    )

    XCTAssertEqual(request.quickLookRequest.scale, 1)
    XCTAssertEqual(request.quickLookRequest.size, CGSize(width: 128, height: 128))
  }

  func testImageIOThumbnailRespectsPixelBudgetFor4KImage() throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("workbench-thumbnail-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }

    let width = 4_096
    let height = 2_160
    let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(
      CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    )
    context.setFillColor(CGColor(gray: 0.5, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try XCTUnwrap(context.makeImage())
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
      )
    )
    CGImageDestinationAddImage(destination, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))

    let thumbnail = try XCTUnwrap(
      WorkbenchImageIOThumbnailDecoder.downsampledImage(
        at: url,
        maxPixelSize: WorkbenchThumbnailSizing.listMaxPixelSize
      )
    )
    XCTAssertLessThanOrEqual(thumbnail.width, WorkbenchThumbnailSizing.listMaxPixelSize)
    XCTAssertLessThanOrEqual(thumbnail.height, WorkbenchThumbnailSizing.listMaxPixelSize)
  }

  func testCacheLimitsConcurrentUtilityDecodesAndPrioritizesVisibleRequests() async throws {
    let image = try makeDecodedImage()
    let decoder = SuspendedThumbnailDecoder()
    let cache = WorkbenchThumbnailCache(
      maximumCachedEntries: 10,
      maximumCachedBytes: 1_024 * 1_024,
      maximumConcurrentDecodes: 1,
      decoder: { request in await decoder.decode(request) }
    )
    let first = request(named: "first")
    let prefetch = request(named: "prefetch")
    let visible = request(named: "visible")

    let firstTask = Task { await cache.image(for: first) }
    let firstDidStart = await waitUntil { await decoder.startedCount == 1 }
    XCTAssertTrue(firstDidStart)
    let prefetchTask = Task {
      await cache.image(for: prefetch, priority: .prefetch)
    }
    let visibleTask = Task {
      await cache.image(for: visible, priority: .visible)
    }

    let queuedRequestsArrived = await waitUntil { await cache.queuedDecodeCount == 2 }
    let maximumActiveCount = await decoder.maximumActiveCount
    let currentDecodeCount = await cache.currentDecodeCount
    XCTAssertTrue(queuedRequestsArrived)
    XCTAssertEqual(maximumActiveCount, 1)
    XCTAssertEqual(currentDecodeCount, 1)

    await decoder.release(first, with: image)
    let visibleDidStart = await waitUntil { await decoder.startedCount == 2 }
    let startedRequests = await decoder.startedRequests
    let finalMaximumActiveCount = await decoder.maximumActiveCount
    XCTAssertTrue(visibleDidStart)
    XCTAssertEqual(startedRequests.dropFirst().first?.fileURL, visible.fileURL)
    XCTAssertEqual(finalMaximumActiveCount, 1)

    await decoder.release(visible, with: image)
    let prefetchDidStart = await waitUntil { await decoder.startedCount == 3 }
    XCTAssertTrue(prefetchDidStart)
    await decoder.release(prefetch, with: image)

    let firstResult = await firstTask.value
    let visibleResult = await visibleTask.value
    let prefetchResult = await prefetchTask.value
    XCTAssertNotNil(firstResult)
    XCTAssertNotNil(visibleResult)
    XCTAssertNotNil(prefetchResult)
  }

  func testCacheCoalescesSameKeyAndCancellingOneSubscriberKeepsDecodeAlive() async throws {
    let image = try makeDecodedImage()
    let decoder = SuspendedThumbnailDecoder()
    let cache = WorkbenchThumbnailCache(
      maximumCachedEntries: 10,
      maximumCachedBytes: 1_024 * 1_024,
      maximumConcurrentDecodes: 2,
      decoder: { request in await decoder.decode(request) }
    )
    let request = request(named: "shared")

    let cancelledSubscriber = Task { await cache.image(for: request) }
    let didStart = await waitUntil { await decoder.startedCount == 1 }
    XCTAssertTrue(didStart)
    let survivingSubscriber = Task { await cache.image(for: request) }

    let bothSubscribed = await waitUntil { await cache.subscriberCount == 2 }
    XCTAssertTrue(bothSubscribed)
    cancelledSubscriber.cancel()
    let cancelledResult = await cancelledSubscriber.value
    let startedCountAfterCancellation = await decoder.startedCount
    XCTAssertNil(cancelledResult)
    XCTAssertEqual(startedCountAfterCancellation, 1)

    await decoder.release(request, with: image)
    let survivingResult = await survivingSubscriber.value
    let finalStartedCount = await decoder.startedCount
    XCTAssertNotNil(survivingResult)
    XCTAssertEqual(finalStartedCount, 1)
  }

  func testCacheCancelsQueuedAndUnsubscribedDecode() async throws {
    let image = try makeDecodedImage()
    let decoder = SuspendedThumbnailDecoder()
    let cache = WorkbenchThumbnailCache(
      maximumCachedEntries: 10,
      maximumCachedBytes: 1_024 * 1_024,
      maximumConcurrentDecodes: 1,
      decoder: { request in await decoder.decode(request) }
    )
    let active = request(named: "active")
    let queued = request(named: "queued")

    let activeTask = Task { await cache.image(for: active) }
    let activeDidStart = await waitUntil { await decoder.startedCount == 1 }
    XCTAssertTrue(activeDidStart)
    let queuedTask = Task { await cache.image(for: queued) }
    let queuedDidArrive = await waitUntil { await cache.queuedDecodeCount == 1 }
    XCTAssertTrue(queuedDidArrive)

    queuedTask.cancel()
    let queuedResult = await queuedTask.value
    let queuedDecodeCount = await cache.queuedDecodeCount
    let startedCountAfterQueuedCancellation = await decoder.startedCount
    XCTAssertNil(queuedResult)
    XCTAssertEqual(queuedDecodeCount, 0)
    XCTAssertEqual(startedCountAfterQueuedCancellation, 1)

    await decoder.release(active, with: image)
    let activeResult = await activeTask.value
    let finalStartedCount = await decoder.startedCount
    XCTAssertNotNil(activeResult)
    XCTAssertEqual(finalStartedCount, 1)
  }

  func testCacheCancelsActiveDecodeWhenAllSubscribersLeaveAndCleansUpFailure() async throws {
    let image = try makeDecodedImage()
    let suspendedDecoder = SuspendedThumbnailDecoder()
    let cache = WorkbenchThumbnailCache(
      maximumCachedEntries: 10,
      maximumCachedBytes: 1_024 * 1_024,
      maximumConcurrentDecodes: 1,
      decoder: { request in await suspendedDecoder.decode(request) }
    )
    let cancelledRequest = request(named: "cancelled")

    let task = Task { await cache.image(for: cancelledRequest) }
    let didStart = await waitUntil { await suspendedDecoder.startedCount == 1 }
    XCTAssertTrue(didStart)
    task.cancel()
    let cancelledResult = await task.value
    let decoderDidCancel = await waitUntil { await suspendedDecoder.cancellationCount == 1 }
    let cacheDidFinish = await waitUntil { await cache.currentDecodeCount == 0 }
    let cachedEntryCount = await cache.cachedEntryCount
    XCTAssertNil(cancelledResult)
    XCTAssertTrue(decoderDidCancel)
    XCTAssertTrue(cacheDidFinish)
    XCTAssertEqual(cachedEntryCount, 0)

    let sequence = ThumbnailResultSequence(results: [.failure, .image(image)])
    let failureCache = WorkbenchThumbnailCache(
      maximumCachedEntries: 10,
      maximumCachedBytes: 1_024 * 1_024,
      maximumConcurrentDecodes: 1,
      decoder: { _ in await sequence.nextResult() }
    )
    let failedRequest = request(named: "failure")

    let failureResult = await failureCache.image(for: failedRequest)
    let retryResult = await failureCache.image(for: failedRequest)
    let sequenceCallCount = await sequence.callCount
    XCTAssertNil(failureResult)
    XCTAssertNotNil(retryResult)
    XCTAssertEqual(sequenceCallCount, 2)
  }

  func testNewSubscriberRetriesWhileCancelledDecodeIsStillFinishing() async throws {
    let image = try makeDecodedImage()
    let decoder = SuspendedThumbnailDecoder(ignoresCancellation: true)
    let cache = WorkbenchThumbnailCache(
      maximumConcurrentDecodes: 1,
      decoder: { request in await decoder.decode(request) }
    )
    let request = request(named: "reappeared")
    let oldTask = Task { await cache.image(for: request) }
    let started = await waitUntil { await decoder.startedCount == 1 }
    XCTAssertTrue(started)
    oldTask.cancel()
    let oldResult = await oldTask.value
    XCTAssertNil(oldResult)
    let newTask = Task { await cache.image(for: request) }
    let subscribed = await waitUntil { await cache.subscriberCount == 1 }
    XCTAssertTrue(subscribed)
    await decoder.release(request, with: image)
    let restarted = await waitUntil { await decoder.startedCount == 2 }
    XCTAssertTrue(restarted)
    await decoder.release(request, with: image)
    let newResult = await newTask.value
    XCTAssertNotNil(newResult)
    let maximumActive = await decoder.maximumActiveCount
    XCTAssertEqual(maximumActive, 1)
  }

  func testOversizedThumbnailIsDeliveredWithoutEvictingTheWorkingSet() async throws {
    let small = try makeDecodedImage()
    let large = try makeDecodedImage(width: 128, height: 128)
    let budget = small.value.bytesPerRow * small.value.height
    let sequence = ThumbnailResultSequence(results: [.image(small), .image(large)])
    let cache = WorkbenchThumbnailCache(
      maximumCachedBytes: budget, decoder: { _ in await sequence.nextResult() })
    let first = request(named: "working-set")
    _ = await cache.image(for: first)
    let oversized = await cache.image(for: request(named: "too-large"))
    let refreshed = await cache.image(for: first)
    let count = await cache.cachedEntryCount
    let bytes = await cache.cachedByteCount
    let calls = await sequence.callCount
    XCTAssertEqual(oversized?.value.width, 128)
    XCTAssertEqual(refreshed?.value.width, small.value.width)
    XCTAssertEqual(count, 1)
    XCTAssertEqual(bytes, budget)
    XCTAssertEqual(calls, 2)
  }

  func testThumbnailReplacementReleasesAllOlderSizesAndRejectsLateDecode() async throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("thumbnail-replacement-\(UUID()).png")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data([1]).write(to: url, options: .atomic)
    let image = try makeDecodedImage()
    let oldImage = try makeDecodedImage(width: 16)
    let suspended = SuspendedThumbnailDecoder()
    let cache = WorkbenchThumbnailCache { request in
      if request.maxPixelSize == 256 { return await suspended.decode(request) }
      return image
    }
    func thumbnail(_ size: Int) -> WorkbenchThumbnailRequest {
      WorkbenchThumbnailRequest(fileURL: url, maxPixelSize: size, displayScale: 1)
    }
    _ = await cache.image(for: thumbnail(64))
    _ = await cache.image(for: thumbnail(128))
    let warmed = await cache.cachedEntryCount
    XCTAssertEqual(warmed, 2)
    let oldRequest = thumbnail(256)
    let oldTask = Task { await cache.image(for: oldRequest) }
    defer { oldTask.cancel() }
    let didStart = await waitUntil { await suspended.startedCount == 1 }
    XCTAssertTrue(didStart)
    guard didStart else { return }
    try Data([1, 2, 3]).write(to: url, options: .atomic)
    let current = await cache.image(for: thumbnail(64))
    await suspended.release(oldRequest, with: oldImage)
    let stale = await oldTask.value
    let count = await cache.cachedEntryCount
    let bytes = await cache.cachedByteCount
    XCTAssertNotNil(current)
    XCTAssertNil(stale)
    XCTAssertEqual(count, 1)
    XCTAssertEqual(bytes, image.value.bytesPerRow * image.value.height)
  }

  func testFailedReplacementRemovesOnlyItsVariantsAndPreservesOtherFilesRecency() async throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("thumbnail-failed-replacement-\(UUID()).png")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data([1]).write(to: url, options: .atomic)
    let image = try makeDecodedImage()
    let decoder = CountingThumbnailDecoder(image: image)
    let cache = WorkbenchThumbnailCache(maximumCachedEntries: 4) { request in
      guard request.maxPixelSize != 512 else { return nil }
      return await decoder.decode(request)
    }
    func variant(_ size: Int) -> WorkbenchThumbnailRequest {
      WorkbenchThumbnailRequest(fileURL: url, maxPixelSize: size, displayScale: 1)
    }
    let first = request(named: "unrelated-first")
    let second = request(named: "unrelated-second")
    for item in [first, variant(64), second, variant(128)] {
      _ = await cache.image(for: item)
    }
    try Data([2, 3]).write(to: url, options: .atomic)
    let failed = await cache.image(for: variant(512))
    let count = await cache.cachedEntryCount
    let bytes = await cache.cachedByteCount
    XCTAssertNil(failed)
    XCTAssertEqual(count, 2)
    XCTAssertEqual(bytes, 2 * image.value.bytesPerRow * image.value.height)

    _ = await cache.image(for: first)
    for index in 0..<3 {
      _ = await cache.image(for: request(named: "fill-\(index)"))
    }
    _ = await cache.image(for: first)
    _ = await cache.image(for: second)
    let firstCalls = await decoder.callCount(for: first)
    let secondCalls = await decoder.callCount(for: second)
    let finalCount = await cache.cachedEntryCount
    XCTAssertEqual(firstCalls, 1)
    XCTAssertEqual(secondCalls, 2)
    XCTAssertEqual(finalCount, 4)
  }

  func testCacheEvictsLeastRecentlyUsedEntriesByDecodedByteCost() async throws {
    let image = try makeDecodedImage(width: 8, height: 4, bytesPerRow: 64)
    let byteCost = image.value.bytesPerRow * image.value.height
    let decoder = CountingThumbnailDecoder(image: image)
    let cache = WorkbenchThumbnailCache(
      maximumCachedEntries: 10,
      maximumCachedBytes: byteCost * 2 + byteCost / 2,
      maximumConcurrentDecodes: 2,
      decoder: { request in await decoder.decode(request) }
    )
    let first = request(named: "lru-first")
    let second = request(named: "lru-second")
    let third = request(named: "lru-third")

    let firstResult = await cache.image(for: first)
    let secondResult = await cache.image(for: second)
    let refreshedFirstResult = await cache.image(for: first)  // Refresh first's LRU position.
    let thirdResult = await cache.image(for: third)
    let cachedEntryCount = await cache.cachedEntryCount
    let cachedByteCount = await cache.cachedByteCount
    let firstCallCount = await decoder.callCount(for: first)
    let secondCallCount = await decoder.callCount(for: second)
    let thirdCallCount = await decoder.callCount(for: third)
    XCTAssertNotNil(firstResult)
    XCTAssertNotNil(secondResult)
    XCTAssertNotNil(refreshedFirstResult)
    XCTAssertNotNil(thirdResult)
    XCTAssertEqual(cachedEntryCount, 2)
    XCTAssertLessThanOrEqual(cachedByteCount, byteCost * 2 + byteCost / 2)
    XCTAssertEqual(firstCallCount, 1)
    XCTAssertEqual(secondCallCount, 1)
    XCTAssertEqual(thirdCallCount, 1)

    let reloadedSecondResult = await cache.image(for: second)
    let reloadedSecondCallCount = await decoder.callCount(for: second)
    XCTAssertNotNil(reloadedSecondResult)
    XCTAssertEqual(reloadedSecondCallCount, 2)
  }

  func testCacheRetentionReleasesResultsAndResumesCachingAfterRecovery() async throws {
    let image = try makeDecodedImage()
    let byteCost = image.value.bytesPerRow * image.value.height
    let decoder = CountingThumbnailDecoder(image: image)
    let cache = WorkbenchThumbnailCache(decoder: { request in await decoder.decode(request) })
    let request = request(named: "retention-recovery")

    let initialResult = await cache.image(for: request)
    let initialEntries = await cache.cachedEntryCount
    let initialBytes = await cache.cachedByteCount
    XCTAssertNotNil(initialResult)
    XCTAssertEqual(initialEntries, 1)
    XCTAssertEqual(initialBytes, byteCost)

    await cache.setCacheRetentionEnabled(false, generation: 1)
    await cache.setCacheRetentionEnabled(false, generation: 1)
    let releasedEntries = await cache.cachedEntryCount
    let releasedBytes = await cache.cachedByteCount
    XCTAssertEqual(releasedEntries, 0)
    XCTAssertEqual(releasedBytes, 0)

    let firstUncachedResult = await cache.image(for: request)
    let secondUncachedResult = await cache.image(for: request)
    let uncachedEntries = await cache.cachedEntryCount
    let uncachedBytes = await cache.cachedByteCount
    let disabledDecodeCount = await decoder.callCount(for: request)
    XCTAssertNotNil(firstUncachedResult)
    XCTAssertNotNil(secondUncachedResult)
    XCTAssertEqual(uncachedEntries, 0)
    XCTAssertEqual(uncachedBytes, 0)
    XCTAssertEqual(disabledDecodeCount, 3)

    await cache.setCacheRetentionEnabled(true, generation: 2)
    let recoveredResult = await cache.image(for: request)
    await cache.setCacheRetentionEnabled(true, generation: 2)
    let cacheHitResult = await cache.image(for: request)
    let recoveredEntries = await cache.cachedEntryCount
    let recoveredBytes = await cache.cachedByteCount
    let recoveredDecodeCount = await decoder.callCount(for: request)
    XCTAssertNotNil(recoveredResult)
    XCTAssertNotNil(cacheHitResult)
    XCTAssertEqual(recoveredEntries, 1)
    XCTAssertEqual(recoveredBytes, byteCost)
    XCTAssertEqual(recoveredDecodeCount, 4)
  }

  func testCacheRetentionIgnoresOlderPressureGenerations() async throws {
    let image = try makeDecodedImage()
    let decoder = CountingThumbnailDecoder(image: image)
    let cache = WorkbenchThumbnailCache(decoder: { request in await decoder.decode(request) })
    let request = request(named: "retention-generation")

    await cache.setCacheRetentionEnabled(false, generation: 2)
    await cache.setCacheRetentionEnabled(true, generation: 1)
    let disabledResult = await cache.image(for: request)
    let disabledEntries = await cache.cachedEntryCount
    let disabledBytes = await cache.cachedByteCount
    XCTAssertNotNil(disabledResult)
    XCTAssertEqual(disabledEntries, 0)
    XCTAssertEqual(disabledBytes, 0)

    await cache.setCacheRetentionEnabled(true, generation: 3)
    let recoveredResult = await cache.image(for: request)
    await cache.setCacheRetentionEnabled(false, generation: 2)
    let cacheHitResult = await cache.image(for: request)
    let retainedEntries = await cache.cachedEntryCount
    let retainedBytes = await cache.cachedByteCount
    let decodeCount = await decoder.callCount(for: request)
    XCTAssertNotNil(recoveredResult)
    XCTAssertNotNil(cacheHitResult)
    XCTAssertEqual(retainedEntries, 1)
    XCTAssertEqual(retainedBytes, image.value.bytesPerRow * image.value.height)
    XCTAssertEqual(decodeCount, 2)
  }

  func testCacheRetentionPressureKeepsActiveSharedAndQueuedDecodesAlive() async throws {
    let image = try makeDecodedImage()
    let decoder = SuspendedThumbnailDecoder()
    let cache = WorkbenchThumbnailCache(
      maximumConcurrentDecodes: 1,
      decoder: { request in await decoder.decode(request) }
    )
    let warmed = request(named: "pressure-warmed")
    let active = request(named: "pressure-active")
    let queued = request(named: "pressure-queued")

    let warmTask = Task { await cache.image(for: warmed) }
    defer { warmTask.cancel() }
    let warmDidStart = await decoder.waitUntilStarted(count: 1)
    XCTAssertTrue(warmDidStart)
    guard warmDidStart else { return }
    await decoder.release(warmed, with: image)
    let warmResult = await warmTask.value
    let warmEntries = await cache.cachedEntryCount
    XCTAssertNotNil(warmResult)
    XCTAssertEqual(warmEntries, 1)

    let activeTask = Task { await cache.image(for: active) }
    defer { activeTask.cancel() }
    let activeDidStart = await decoder.waitUntilStarted(count: 2)
    XCTAssertTrue(activeDidStart)
    guard activeDidStart else { return }
    let sharedTask = Task { await cache.image(for: active) }
    let queuedTask = Task { await cache.image(for: queued, priority: .prefetch) }
    defer {
      sharedTask.cancel()
      queuedTask.cancel()
    }
    let requestsArrived = await waitUntil {
      let subscribers = await cache.subscriberCount
      let queuedCount = await cache.queuedDecodeCount
      return subscribers == 3 && queuedCount == 1
    }
    XCTAssertTrue(requestsArrived)
    guard requestsArrived else { return }

    await cache.setCacheRetentionEnabled(false, generation: 1)
    await cache.setCacheRetentionEnabled(false, generation: 2)
    let releasedEntries = await cache.cachedEntryCount
    let releasedBytes = await cache.cachedByteCount
    let activeCount = await cache.currentDecodeCount
    let queuedCount = await cache.queuedDecodeCount
    let subscriberCount = await cache.subscriberCount
    let pressureCancellations = await decoder.cancellationCount
    XCTAssertEqual(releasedEntries, 0)
    XCTAssertEqual(releasedBytes, 0)
    XCTAssertEqual(activeCount, 1)
    XCTAssertEqual(queuedCount, 1)
    XCTAssertEqual(subscriberCount, 3)
    XCTAssertEqual(pressureCancellations, 0)
    guard activeCount == 1, queuedCount == 1, subscriberCount == 3 else { return }

    await decoder.release(active, with: image)
    let activeResult = await activeTask.value
    let sharedResult = await sharedTask.value
    let queuedDidStart = await decoder.waitUntilStarted(count: 3)
    XCTAssertNotNil(activeResult)
    XCTAssertNotNil(sharedResult)
    XCTAssertTrue(queuedDidStart)
    guard queuedDidStart else { return }
    await decoder.release(queued, with: image)
    let queuedResult = await queuedTask.value
    let finalEntries = await cache.cachedEntryCount
    let finalBytes = await cache.cachedByteCount
    let finalCancellations = await decoder.cancellationCount
    let maximumActiveCount = await decoder.maximumActiveCount
    XCTAssertNotNil(queuedResult)
    XCTAssertEqual(finalEntries, 0)
    XCTAssertEqual(finalBytes, 0)
    XCTAssertEqual(finalCancellations, 0)
    XCTAssertEqual(maximumActiveCount, 1)
  }

  private func request(named name: String) -> WorkbenchThumbnailRequest {
    WorkbenchThumbnailRequest(
      fileURL: URL(fileURLWithPath: "/tmp/workbench-thumbnail-cache-\(name).png"),
      maxPixelSize: 128,
      displayScale: 1
    )
  }

  private func makeDecodedImage(
    width: Int = 8,
    height: Int = 8,
    bytesPerRow: Int = 0
  ) throws -> WorkbenchDecodedImage {
    let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(
      CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    )
    return WorkbenchDecodedImage(value: try XCTUnwrap(context.makeImage()))
  }

  private func waitUntil(
    _ condition: @escaping @Sendable () async -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !(await condition()) {
      guard ContinuousClock.now < deadline else { return false }
      do {
        try await Task.sleep(for: .milliseconds(5))
      } catch {
        return false
      }
    }
    return true
  }
}

private actor SuspendedThumbnailDecoder {
  private let ignoresCancellation: Bool

  init(ignoresCancellation: Bool = false) {
    self.ignoresCancellation = ignoresCancellation
  }

  private var continuations: [String: CheckedContinuation<WorkbenchDecodedImage?, Never>] = [:]
  private(set) var startedRequests: [WorkbenchThumbnailRequest] = []
  private(set) var activeCount = 0
  private(set) var maximumActiveCount = 0
  private(set) var cancellationCount = 0
  private var startWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

  var startedCount: Int { startedRequests.count }

  func waitUntilStarted(count: Int) async -> Bool {
    guard startedRequests.count < count else { return true }
    await withCheckedContinuation { continuation in
      if startedRequests.count >= count {
        continuation.resume()
      } else {
        startWaiters[count, default: []].append(continuation)
      }
    }
    return startedRequests.count >= count
  }

  func decode(_ request: WorkbenchThumbnailRequest) async -> WorkbenchDecodedImage? {
    activeCount += 1
    maximumActiveCount = max(maximumActiveCount, activeCount)
    let key = request.fileURL.path
    let result = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        startedRequests.append(request)
        continuations[key] = continuation
        let readyCounts = startWaiters.keys.filter { $0 <= startedRequests.count }
        for count in readyCounts {
          let waiters = startWaiters.removeValue(forKey: count) ?? []
          for waiter in waiters {
            waiter.resume()
          }
        }
      }
    } onCancel: {
      Task { await self.cancel(key) }
    }
    activeCount = max(activeCount - 1, 0)
    return result
  }

  func release(_ request: WorkbenchThumbnailRequest, with image: WorkbenchDecodedImage) {
    continuations.removeValue(forKey: request.fileURL.path)?.resume(returning: image)
  }

  private func cancel(_ key: String) {
    cancellationCount += 1
    guard !ignoresCancellation else { return }
    continuations.removeValue(forKey: key)?.resume(returning: nil)
  }
}

private actor ThumbnailResultSequence {
  enum Result: Sendable {
    case failure
    case image(WorkbenchDecodedImage)
  }

  private var results: [Result]
  private(set) var callCount = 0

  init(results: [Result]) {
    self.results = results
  }

  func nextResult() -> WorkbenchDecodedImage? {
    callCount += 1
    guard !results.isEmpty else { return nil }
    switch results.removeFirst() {
    case .failure:
      return nil
    case .image(let image):
      return image
    }
  }
}

private actor CountingThumbnailDecoder {
  private let image: WorkbenchDecodedImage
  private var calls: [String: Int] = [:]

  init(image: WorkbenchDecodedImage) {
    self.image = image
  }

  func decode(_ request: WorkbenchThumbnailRequest) -> WorkbenchDecodedImage? {
    calls[request.fileURL.path, default: 0] += 1
    return image
  }

  func callCount(for request: WorkbenchThumbnailRequest) -> Int {
    calls[request.fileURL.path, default: 0]
  }
}
