import AppKit
import Combine
import PublishingDomainContracts
import PublishingTestSupport
import QuartzCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

final class RepositoryImageBrowserPresentationTests: XCTestCase {
  @MainActor
  func testMountedRepositoryGridScrollsAndDisplaysThumbnails() async throws {
    let measure =
      ProcessInfo.processInfo.environment["RUN_REPOSITORY_IMAGE_SCROLL_BENCHMARK"] == "1"
    let root = TestTemporaryDirectory.rootURL.appendingPathComponent(
      "RepositoryGrid-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = SharedInboxIsolationTests.makeStore(at: root)
    let session = RepositoryImageBrowserSession()
    let assets = try gridImages(root: root, count: measure ? 5_000 : 80)
    session.apply(
      RepositoryImageInventory(
        profileID: store.activeProfileID, repositoryRootPath: root.path,
        assetRootPath: "static", assets: assets))
    let browser = RepositoryImageBrowserView(
      session: session, isWorking: false, onRefresh: {}, onProcess: { _ in },
      duplicates: .init(store: store, session: session), onOpenRepositorySettings: {})
    _ = NSApplication.shared
    let window = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 740),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.hidesOnDeactivate = false
    defer {
      window.orderOut(nil)
      window.contentView = nil
      window.close()
    }
    let host = NSHostingView(rootView: browser)
    window.contentView = host
    if measure {
      window.center()
    } else {
      window.setFrameOrigin(NSPoint(x: -2_000, y: 0))
    }
    window.orderFront(nil)

    try await waitForGrid("first thumbnails") {
      host.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      return session.visibleAssets.count == assets.count && !session.isProjecting
        && self.verticalScrollView(in: host) != nil && self.displaysGridColor(host, initial: true)
    }
    let scroll = try XCTUnwrap(verticalScrollView(in: host))
    let start = scroll.contentView.bounds.minY
    let driver = RepositoryGridScrollDriver(scroll: scroll)
    if measure {
      try await driver.measure()
    } else {
      driver.advance(by: 1_600)
    }
    try await waitForGrid("thumbnails after scrolling") {
      abs(scroll.contentView.bounds.minY - start) > 1_000
        && self.displaysGridColor(host, initial: false)
    }
    let distance = abs(scroll.contentView.bounds.minY - start)
    XCTAssertEqual(session.visibleAssets.count, assets.count)
    if measure {
      XCTAssertGreaterThan(distance, 6_000)
      driver.report(distance: distance, count: assets.count)
    }
  }

  @MainActor
  private func gridImages(root: URL, count: Int) throws -> [RepositoryImageAsset] {
    let folder = root.appendingPathComponent("static", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func png(_ color: CGColor) throws -> Data {
      let context = try XCTUnwrap(
        CGContext(
          data: nil, width: 640, height: 432, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setFillColor(color)
      context.fill(CGRect(x: 0, y: 0, width: 640, height: 432))
      let image = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
      return try XCTUnwrap(image.representation(using: .png, properties: [:]))
    }
    let initial = try png(CGColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
    let later = try png(CGColor(srgbRed: 0, green: 1, blue: 1, alpha: 1))
    return try (0..<count).map { index in
      let file = String(format: "tile-%05d.png", index)
      let url = folder.appendingPathComponent(file)
      let data = index < 16 ? initial : later
      try data.write(to: url)
      return RepositoryImageAsset(
        repositoryPath: "static/" + file, absoluteFilePath: url.path, filename: file,
        fileExtension: "png", byteSize: Int64(data.count), modifiedAt: nil, references: [])
    }
  }

  @MainActor
  private func verticalScrollView(in view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView,
      scroll.contentView.documentRect.height > scroll.contentView.bounds.height + 1_600
    {
      return scroll
    }
    for child in view.subviews {
      if let match = verticalScrollView(in: child) { return match }
    }
    return nil
  }

  @MainActor
  private func waitForGrid(_ stage: String, condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while !condition() {
      guard ContinuousClock.now < deadline else {
        throw RepositoryGridTimeout(description: "Timed out waiting for \(stage)")
      }
      try await Task.sleep(for: .milliseconds(50))
    }
  }

  // Sample only the test view, outside the timed run. A placeholder or a cache
  // entry alone cannot satisfy the two different visible-image checks.
  @MainActor
  private func displaysGridColor(_ host: NSView, initial: Bool) -> Bool {
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    guard let image = bitmap.cgImage,
      let context = CGContext(
        data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 32 * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
          | CGImageAlphaInfo.premultipliedLast.rawValue),
      let bytes = context.data?.assumingMemoryBound(to: UInt8.self)
    else { return false }
    context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 24))
    var hits = 0
    for index in stride(from: 0, to: 32 * 24 * 4, by: 4) {
      let red = bytes[index]
      let green = bytes[index + 1]
      let blue = bytes[index + 2]
      if blue > 200 && (initial ? red > 200 && green < 60 : green > 200 && red < 60) {
        hits += 1
      }
    }
    return hits >= 20
  }

  @MainActor
  func testGridScrollNotifiesOnlyThePositionAndStillFollowsKeyboardAndSiteChanges() {
    let session = RepositoryImageBrowserSession()
    let assets = projectionAssets(count: 5_000)
    session.visibleAssets = assets
    session.select(assets[0].repositoryPath)
    var browserChanges = 0
    var gridChanges = 0
    let browser = session.objectWillChange.sink { browserChanges += 1 }
    let grid = session.gridPosition.objectWillChange.sink { gridChanges += 1 }
    defer {
      browser.cancel()
      grid.cancel()
    }

    for index in stride(from: 0, to: assets.count, by: 5) {
      session.gridPosition.path = assets[index].repositoryPath
    }
    XCTAssertEqual(browserChanges, 0)
    XCTAssertEqual(gridChanges, 1_000)
    XCTAssertEqual(session.scrollAnchor, assets[4_995].repositoryPath)
    XCTAssertEqual(session.selectedPaths, [assets[0].repositoryPath])

    session.moveSelection(by: 5, extending: false)
    XCTAssertGreaterThan(browserChanges, 0)
    XCTAssertEqual(session.gridPosition.path, assets[5].repositoryPath)
    session.prepare(
      for: .init(profileID: UUID(), repositoryPath: "/other", assetRoot: "static"),
      preferredDraftID: nil)
    XCTAssertNil(session.gridPosition.path)
    session.select(assets[0].repositoryPath)
    XCTAssertTrue(session.selectedPaths.isEmpty)
  }

  @MainActor
  func testImportReportSurvivesRefreshButDoesNotFollowTheUserToAnotherRepository() {
    let session = RepositoryImageBrowserSession()
    let source = RepositoryImageInventorySource(
      profileID: UUID(), repositoryPath: "/site-a", assetRoot: "static")
    session.prepare(for: source, preferredDraftID: nil)
    let report = RepositoryImageImportReport(items: [
      .init(filename: "camera.jpg", outcome: .failed("fixture")),
      .init(
        filename: "larger.jpg",
        outcome: .imported(.init(name: "larger.jpg", privacy: .sanitized, savedBytes: -5))),
    ])
    session.importReport = report
    session.apply(
      .init(
        profileID: source.profileID, repositoryRootPath: source.repositoryPath,
        assetRootPath: source.assetRoot, assets: []))
    session.prepare(for: source, preferredDraftID: nil)
    XCTAssertEqual(session.importReport, report)
    XCTAssertEqual(session.importReport?.savedBytes, -5)
    session.prepare(
      for: .init(profileID: source.profileID, repositoryPath: "/site-b", assetRoot: "static"),
      preferredDraftID: nil)
    XCTAssertNil(session.importReport)
  }

  @MainActor
  func testInspectorAndKeyboardUseTheirOwnSnapshotOrderDuringRefresh() {
    let session = RepositoryImageBrowserSession()
    let assets = projectionAssets(count: 5)
    let profileID = UUID()
    func inventory(_ items: [RepositoryImageAsset]) -> RepositoryImageInventory {
      RepositoryImageInventory(
        profileID: profileID, repositoryRootPath: "/tmp", assetRootPath: "static", assets: items)
    }
    session.apply(inventory(assets))
    session.visibleAssets = [assets[2], assets[0], assets[4]]
    session.selectedPaths = [assets[4].repositoryPath, assets[2].repositoryPath]
    session.moveSelection(by: 1, extending: false)
    XCTAssertEqual(session.selectedAsset, assets[0])
    session.moveSelection(by: 1, extending: true)
    XCTAssertEqual(session.selectedPaths, [assets[0].repositoryPath, assets[4].repositoryPath])
    XCTAssertNil(session.selectedAsset)

    let replacement = RepositoryImageAsset(
      repositoryPath: assets[0].repositoryPath, absoluteFilePath: assets[0].absoluteFilePath,
      filename: assets[0].filename, fileExtension: "png", byteSize: 99, modifiedAt: nil,
      references: [])
    session.apply(inventory([assets[2], replacement]))
    XCTAssertEqual(session.selectedAsset, replacement)
    session.visibleAssets = [replacement, assets[2]]
    session.select(assets[4].repositoryPath)
    XCTAssertEqual(session.selectedAsset, replacement)
    session.moveSelection(by: 1, extending: false)
    XCTAssertEqual(session.selectedAsset, assets[2])
    session.apply(inventory([]))
    XCTAssertNil(session.selectedAsset)
    XCTAssertTrue(session.selectedPaths.isEmpty)
  }

  @MainActor
  func testDuplicateReviewTracksTheVisibleSnapshotAndRevealsOnlyCurrentResults() async throws {
    let session = RepositoryImageBrowserSession()
    let source = RepositoryImageInventorySource(
      profileID: UUID(), repositoryPath: "/tmp", assetRoot: "static")
    session.prepare(for: source, preferredDraftID: nil)
    let inventory = RepositoryImageInventory(
      profileID: source.profileID, repositoryRootPath: source.repositoryPath,
      assetRootPath: source.assetRoot, assets: projectionAssets(count: 12))
    session.apply(inventory)
    session.query = "photo1"
    XCTAssertNil(session.duplicateRequest())
    await session.rebuildProjection()
    let request = try XCTUnwrap(session.duplicateRequest())
    XCTAssertEqual(
      request.visiblePaths, ["static/photo1.png", "static/photo10.png", "static/photo11.png"])
    XCTAssertFalse(session.revealDuplicate("static/photo2.png", in: request))
    XCTAssertTrue(session.revealDuplicate("static/photo11.png", in: request))
    XCTAssertEqual(session.selectedPaths, ["static/photo11.png"])
    XCTAssertEqual(session.scrollAnchor, "static/photo11.png")
    session.refreshRequestID = UUID()
    XCTAssertFalse(session.accepts(request))
    XCTAssertFalse(session.revealDuplicate("static/photo1.png", in: request))
    let refreshed = try XCTUnwrap(session.duplicateRequest())
    session.query = "photo10"
    XCTAssertNil(session.duplicateRequest())
    XCTAssertFalse(session.accepts(refreshed))
    await session.rebuildProjection()
    XCTAssertNil(session.duplicateRequest())
    session.query = ""
    await session.rebuildProjection()
    let all = try XCTUnwrap(session.duplicateRequest())
    session.prepare(
      for: .init(profileID: UUID(), repositoryPath: "/other", assetRoot: "static"),
      preferredDraftID: nil)
    XCTAssertFalse(session.accepts(all))
    XCTAssertFalse(session.revealDuplicate("static/photo1.png", in: all))
    XCTAssertTrue(session.selectedPaths.isEmpty)
  }

  func testProjectionCancellationStopsFilteringBeforeAllAssetsAreVisited() {
    let assets = projectionAssets(count: 200)
    var checks = 0
    XCTAssertThrowsError(
      try RepositoryImageBrowserProjection.project(
        assets, scope: .all, includesSubfolders: true, query: "", filter: .all,
        sortOrder: .nameAsc,
        checkCancellation: {
          checks += 1
          if checks == 10 { throw CancellationError() }
        })
    ) { XCTAssertTrue($0 is CancellationError) }
    XCTAssertEqual(checks, 10)
  }

  func testProjectionCancellationCanInterruptSorting() {
    let assets = projectionAssets(count: 200)
    var checks = 0
    // One initial check, one per filtered asset, then the first sort check.
    let firstSortCheck = assets.count + 2
    XCTAssertThrowsError(
      try RepositoryImageBrowserProjection.project(
        assets, query: "", filter: .all, sortOrder: .nameAsc,
        checkCancellation: {
          checks += 1
          if checks == firstSortCheck { throw CancellationError() }
        })
    ) { XCTAssertTrue($0 is CancellationError) }
    XCTAssertEqual(checks, firstSortCheck)
  }

  func testCancellableProjectionPreservesScopeFilteringAndOrdering() throws {
    let assets = projectionAssets(count: 40)
    let expected = RepositoryImageBrowserProjection.project(
      assets, scope: .folder("static"), includesSubfolders: true,
      query: "photo", filter: .all, sortOrder: .nameDesc)
    let actual = try RepositoryImageBrowserProjection.project(
      assets, scope: .folder("static"), includesSubfolders: true,
      query: "photo", filter: .all, sortOrder: .nameDesc,
      checkCancellation: { try Task.checkCancellation() })
    XCTAssertEqual(actual, expected)
    XCTAssertEqual(actual.count, 40)
  }

  private func projectionAssets(count: Int) -> [RepositoryImageAsset] {
    (0..<count).reversed().map { index in
      RepositoryImageAsset(
        repositoryPath: "static/photo\(index).png", absoluteFilePath: "/tmp/photo\(index).png",
        filename: "photo\(index).png", fileExtension: "png", byteSize: 12,
        modifiedAt: nil, references: [])
    }
  }

  func testPresentationStateDistinguishesPreparingInventoryEmptyAndFilteredEmpty() {
    XCTAssertEqual(
      .preparing,
      RepositoryImageBrowserPresentationState.resolve(
        isLoading: true, inventoryCount: 0, projectedCount: 0))
    XCTAssertEqual(
      .inventoryEmpty,
      RepositoryImageBrowserPresentationState.resolve(
        isLoading: false, inventoryCount: 0, projectedCount: 0))
    XCTAssertEqual(
      .filteredEmpty,
      RepositoryImageBrowserPresentationState.resolve(
        isLoading: false, inventoryCount: 3, projectedCount: 0))
  }

  func testProjectionCanDistinguishInventoryFromFilterEmpty() {
    let asset = RepositoryImageAsset(
      repositoryPath: "static/photo.png", absoluteFilePath: "/tmp/photo.png", filename: "photo.png",
      fileExtension: "png", byteSize: 12, modifiedAt: nil, references: []
    )
    XCTAssertEqual(
      RepositoryImageBrowserView.project(
        [asset], query: "", filter: .unregistered, sortOrder: .nameAsc
      ).count,
      1
    )
    XCTAssertTrue(
      RepositoryImageBrowserView.project(
        [asset], query: "missing", filter: .all, sortOrder: .nameAsc
      ).isEmpty
    )
  }
}

private struct RepositoryGridTimeout: Error, CustomStringConvertible {
  let description: String
}

/// Wall-clock gaps between main-thread display callbacks, not presentation
/// timestamps. Each measured interval follows one actual clip-view movement.
@MainActor
private final class RepositoryGridScrollDriver: NSObject {
  private let scroll: NSScrollView
  private let steps = 180
  private var lastCallback: CFTimeInterval?
  private var idle: [Double] = []
  private var moving: [Double] = []

  init(scroll: NSScrollView) { self.scroll = scroll }

  func advance(by points: CGFloat) {
    let clip = scroll.contentView
    var next = clip.bounds
    next.origin.y += clip.isFlipped ? points : -points
    clip.scroll(to: clip.constrainBoundsRect(next).origin)
    scroll.reflectScrolledClipView(clip)
  }

  func measure() async throws {
    let link = scroll.displayLink(target: self, selector: #selector(tick(_:)))
    defer { link.invalidate() }
    link.add(to: .main, forMode: .common)
    let deadline = ContinuousClock.now.advanced(by: .seconds(25))
    while moving.count < steps {
      guard ContinuousClock.now < deadline else {
        throw RepositoryGridTimeout(description: "Received only \(moving.count) scroll callbacks")
      }
      try await Task.sleep(for: .milliseconds(40))
    }
  }

  @objc private func tick(_ link: CADisplayLink) {
    let now = CACurrentMediaTime()
    defer { lastCallback = now }
    guard let lastCallback else { return }
    let elapsed = (now - lastCallback) * 1_000
    if idle.count < 30 {
      idle.append(elapsed)
      guard idle.count == 30 else { return }
    } else {
      moving.append(elapsed)
      if moving.count == steps {
        link.isPaused = true
        return
      }
    }
    advance(by: 36)
  }

  func report(distance: CGFloat, count: Int) {
    func percentile(_ samples: [Double], _ fraction: Double) -> Double {
      samples.sorted()[Int(ceil(fraction * Double(samples.count))) - 1]
    }
    let baseline = percentile(idle, 0.5)
    print(
      "REPOSITORY_IMAGE_SCROLL_BENCHMARK assets=\(count) points=\(distance) "
        + "callbacks=\(moving.count) idleMedianMS=\(baseline) "
        + "scrollMedianMS=\(percentile(moving, 0.5)) scrollP95MS=\(percentile(moving, 0.95)) "
        + "scrollMaxMS=\(percentile(moving, 1)) "
        + "over50MS=\(moving.filter { $0 > 50 }.count) "
        + "over100MS=\(moving.filter { $0 > 100 }.count)")
  }
}
