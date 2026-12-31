import AppKit
import PublishingDomainContracts
import PublishingMarkdownCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownInlineImageInteractionTests: MarkdownEditorAppKitInteractionTestCase {
  func testTargetUsesBodyOffsetAndExactOccurrence() throws {
    let body = "😀\n\n![one](/a.png)\n\n![two](/a.png)"
    let prefix = "---\ntitle: Example\n---\n"
    let coordinator = makeCoordinator(
      source: prefix + body, bodyMarkdown: body, bodyUTF16Offset: prefix.utf16.count)
    let view = makeTextView()
    view.string = prefix + body
    coordinator.textView = view
    let attachment = DraftAttachment(
      originalFilename: "a.png", relativePublishPath: "/a.png", repositoryPath: "static/a.png")
    coordinator.attachments = [attachment]
    let range = (view.string as NSString).range(of: "![two](/a.png)")
    let target = try XCTUnwrap(coordinator.inlineImageTarget(in: range))
    XCTAssertEqual(target.source.altText, "two")
    XCTAssertEqual(target.range.location, range.location - prefix.utf16.count)
    XCTAssertEqual(target.attachment?.id, attachment.id)
    XCTAssertNil(coordinator.inlineImageTarget(in: NSRange(location: 0, length: 3)))
  }

  func testLayoutEditChangesOnlyClickedImageAndSupportsUndo() throws {
    let body = "![one](/a.png)\n\n![two](/a.png)"
    let coordinator = makeCoordinator(source: body, bodyMarkdown: body, bodyUTF16Offset: 0)
    let view = makeTextView()
    let window = NSWindow(
      contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = view
    view.string = body
    view.allowsUndo = true
    view.delegate = coordinator
    coordinator.textView = view
    let target = try XCTUnwrap(
      coordinator.inlineImageTarget(in: (body as NSString).range(of: "![two](/a.png)")))
    let command = MarkdownEditorCommandTarget()
    let draftID = UUID()
    command.bind(to: coordinator, documentID: draftID)
    let layout = MarkdownImageSource(
      reference: "/a.png", altText: "two", widthPercent: 50, alignment: .right)
    XCTAssertTrue(command.applyInlineImageSource(layout, target: target, draftID: draftID))
    XCTAssertEqual(view.string, "![one](/a.png)\n\n" + layout.rendered())
    view.undoManager?.undo()
    XCTAssertEqual(view.string, body)
    coordinator.statisticsSession.invalidate()
  }

  func testStaleOrDifferentDocumentCannotApplyImageEdit() throws {
    let body = "![one](/a.png)"
    let coordinator = makeCoordinator(source: body, bodyMarkdown: body, bodyUTF16Offset: 0)
    let view = makeTextView()
    view.string = body
    coordinator.textView = view
    let target = try XCTUnwrap(
      coordinator.inlineImageTarget(in: NSRange(location: 0, length: body.utf16.count)))
    let command = MarkdownEditorCommandTarget()
    let draftID = UUID()
    command.bind(to: coordinator, documentID: draftID)
    XCTAssertFalse(command.applyInlineImageSource(target.source, target: target, draftID: UUID()))
    view.string = body + " typed"
    coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    var admitted = false
    XCTAssertFalse(
      command.applyInlineImageSource(target.source, target: target, draftID: draftID) {
        admitted = true
        return true
      })
    XCTAssertFalse(admitted)
    XCTAssertEqual(view.string, body + " typed")
    coordinator.statisticsSession.invalidate()
  }

  func testLayoutFrameHonorsAlignmentAndWidth() {
    let available = NSRect(x: 20, y: 40, width: 600, height: 180)
    for (alignment, x) in [
      (MarkdownImageSource.Alignment.left, 20.0), (.center, 170.0), (.right, 320.0),
    ] {
      let source = MarkdownImageSource(
        reference: "/a.png", altText: "", widthPercent: 50, alignment: alignment)
      let frame = MarkdownInlineImageLayout.frame(for: source, in: available)
      XCTAssertEqual(frame.width, 300)
      XCTAssertEqual(frame.minX, x)
    }
  }

  func testImageAccessibilityOffersActionOnlyWhenToolsAreAvailable() {
    let view = makeTextView()
    let drawing = MarkdownInlineAttachmentDrawing(
      key: "image", content: .image(path: "/a.png", accessibilityText: "Alt description"),
      documentRange: NSRange(location: 0, length: 13), sourceText: "![alt](/a.png)",
      frame: NSRect(x: 0, y: 0, width: 100, height: 50), renderingAttributesSnapshots: [],
      originalParagraphStyle: nil, minimumLineHeight: 50, image: nil, isImageLoading: false)
    let element = MarkdownInlineAttachmentAccessibilityElement(drawing: drawing, parent: view)
    XCTAssertEqual(element.accessibilityRole(), .image)
    XCTAssertFalse(element.isAccessibilityEnabled())

    view.inlineImageToolsProvider = { _ in AnyView(Text("Tools")) }
    element.update(with: drawing)
    XCTAssertEqual(element.accessibilityRole(), .button)
    XCTAssertTrue(element.isAccessibilityEnabled())
    XCTAssertEqual(element.accessibilityLabel(), "Alt description")
    XCTAssertNotNil(element.accessibilityHelp())
  }

  func testInlineImageEditPreservesSelectionsAndKeepsClickedImageOutsideCursor() throws {
    let prefix = "---\ntitle: 😀 示例\n---\n"
    let body = "😀 前置\n\n![旧 alt](/a.png)\n\n后置 🧪"
    let source = prefix + body
    let bodyOffset = prefix.utf16.count
    let layoutSource = MarkdownImageSource(
      reference: "/a.png", altText: "旧 alt", widthPercent: 50, alignment: .center)
    let imageRange = try XCTUnwrap(
      MarkdownImageSource.occurrences(in: body).first?.range)
    let replacementRange = NSRange(
      location: bodyOffset + imageRange.location, length: imageRange.length)
    let delta = (layoutSource.rendered() as NSString).length - imageRange.length

    enum SelectionCase {
      case before, after, crossing
    }
    for selectionCase in [SelectionCase.before, .after, .crossing] {
      let coordinator = makeCoordinator(
        source: source, bodyMarkdown: body, bodyUTF16Offset: bodyOffset)
      let view = makeTextView()
      view.string = source
      view.allowsUndo = true
      view.delegate = coordinator
      coordinator.textView = view
      let attachment = DraftAttachment(
        originalFilename: "a.png", relativePublishPath: "/a.png", repositoryPath: "static/a.png")
      coordinator.attachments = [attachment]
      let target = try XCTUnwrap(coordinator.inlineImageTarget(in: replacementRange))
      let selection: NSRange
      switch selectionCase {
      case .before:
        selection = NSRange(location: bodyOffset + 2, length: 0)
      case .after:
        selection = NSRange(location: NSMaxRange(replacementRange) + 2, length: 0)
      case .crossing:
        selection = NSRange(
          location: replacementRange.location - 2, length: replacementRange.length + 4)
      }
      view.setSelectedRange(selection)
      let command = MarkdownEditorCommandTarget()
      let draftID = UUID()
      command.bind(to: coordinator, documentID: draftID)

      XCTAssertTrue(command.applyInlineImageSource(layoutSource, target: target, draftID: draftID))
      let expectedSelection: NSRange
      switch selectionCase {
      case .before:
        expectedSelection = selection
      case .after:
        expectedSelection = NSRange(location: selection.location + delta, length: 0)
      case .crossing:
        expectedSelection = NSRange(
          location: replacementRange.location + (layoutSource.rendered() as NSString).length,
          length: 0)
      }
      XCTAssertEqual(view.selectedRange(), expectedSelection)
      XCTAssertEqual(
        view.string,
        prefix + "😀 前置\n\n" + layoutSource.rendered() + "\n\n后置 🧪")
      coordinator.statisticsSession.invalidate()
    }

    let coordinator = makeCoordinator(
      source: source, bodyMarkdown: body, bodyUTF16Offset: bodyOffset)
    let view = makeTextView()
    view.string = source
    view.delegate = coordinator
    coordinator.textView = view
    coordinator.attachments = [
      DraftAttachment(
        originalFilename: "a.png", relativePublishPath: "/a.png", repositoryPath: "static/a.png")
    ]
    let target = try XCTUnwrap(coordinator.inlineImageTarget(in: replacementRange))
    view.setSelectedRange(NSRange(location: replacementRange.location + 1, length: 0))
    let command = MarkdownEditorCommandTarget()
    let draftID = UUID()
    command.bind(to: coordinator, documentID: draftID)
    XCTAssertTrue(command.applyInlineImageSource(layoutSource, target: target, draftID: draftID))
    let firstCursor = NSRange(
      location: replacementRange.location + (layoutSource.rendered() as NSString).length, length: 0)
    XCTAssertEqual(view.selectedRange(), firstCursor)

    let updatedTarget = try XCTUnwrap(
      coordinator.inlineImageTarget(in: NSRange(location: replacementRange.location, length: 1)))
    let altSource = MarkdownImageSource(
      reference: "/a.png", altText: "新 alt", widthPercent: 50, alignment: .center)
    XCTAssertTrue(
      command.applyInlineImageSource(altSource, target: updatedTarget, draftID: draftID))
    XCTAssertEqual(
      view.selectedRange(),
      NSRange(
        location: replacementRange.location + (altSource.rendered() as NSString).length, length: 0))
    XCTAssertEqual(
      view.string,
      prefix + "😀 前置\n\n" + altSource.rendered() + "\n\n后置 🧪")
    XCTAssertFalse(
      view.selectedRange().location >= replacementRange.location
        && view.selectedRange().location < replacementRange.location
          + (altSource.rendered() as NSString).length
    )
    coordinator.statisticsSession.invalidate()
  }

  @MainActor
  func testWrappedHTMLImageReservationSharesHeightAcrossVisualLines() throws {
    var measuredWidths: [Int: CGFloat] = [:]
    for widthPercent in [25, 50] {
      let fixtureURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("MarkdownInlineImageLayout-\(UUID().uuidString).png")
      defer { try? FileManager.default.removeItem(at: fixtureURL) }
      let bitmap = try XCTUnwrap(
        NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 8, bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
          bytesPerRow: 0, bitsPerPixel: 0))
      try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: fixtureURL)

      let html =
        "<p align=\"center\"><img src=\"cover.png\" alt=\"窄栏封面\" width=\"\(widthPercent)%\"></p>"
      let source = "前言 😀\n\n" + html + "\n\n结尾 🧪"
      let coordinator = makeCoordinator(source: source, bodyMarkdown: source, bodyUTF16Offset: 0)
      coordinator.attachments = [
        DraftAttachment(
          originalFilename: "cover.png", relativePublishPath: "cover.png",
          repositoryPath: "static/cover.png", sourceFilePath: fixtureURL.path)
      ]
      let textView = DroppableMarkdownTextView.makeTextKit2(
        frame: NSRect(x: 0, y: 0, width: 150, height: 800),
        containerSize: NSSize(width: 150, height: CGFloat.greatestFiniteMagnitude))
      textView.textContainer?.widthTracksTextView = false
      textView.textContainer?.heightTracksTextView = false
      textView.string = source
      textView.textStorage?.setAttributes(
        coordinator.syntaxHighlightPalette.defaultAttributes,
        range: NSRange(location: 0, length: source.utf16.count))
      textView.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
      defer {
        coordinator.clearInlineAttachmentDrawings(in: textView)
      }

      let imageRange = (source as NSString).range(of: html)
      coordinator.applyInlineAttachmentDrawings(
        in: textView, applicationRange: NSRange(location: 0, length: source.utf16.count))

      let key = "attachment:\(imageRange.location)"
      let drawing = try XCTUnwrap(coordinator.inlineAttachmentDrawingDescriptors[key])
      let reservation = try XCTUnwrap(coordinator.inlineAttachmentGeometryReservations[key])
      XCTAssertEqual(drawing.documentRange, imageRange)
      XCTAssertEqual(drawing.sourceText, html)
      XCTAssertLessThan(
        reservation.minimumLineHeight, 180,
        "A wrapped HTML image must share its 172pt presentation across visual source lines")
      XCTAssertLessThan(drawing.minimumLineHeight, 180)
      XCTAssertGreaterThan(drawing.frame.width, 0)
      XCTAssertEqual(textView.string, source)
      XCTAssertEqual(textView.selectedRange(), NSRange(location: source.utf16.count, length: 0))
      measuredWidths[widthPercent] = drawing.frame.width
    }

    XCTAssertLessThan(measuredWidths[25] ?? 0, measuredWidths[50] ?? 0)
  }

  func testWarmViewportAvoidsFileProbesAndRefreshesReplacementAndDeletion() async throws {
    let fixture = FileManager.default.temporaryDirectory
      .appendingPathComponent("InlineFreshness-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: fixture) }
    try writeImageFixture(to: fixture, width: 16)
    let source = "Intro\n\n![cover](cover.png)\n\nTail"
    let coordinator = makeCoordinator(source: source, bodyMarkdown: source, bodyUTF16Offset: 0)
    let view = makeInlineImageDrawingTextView(source: source, coordinator: coordinator)
    coordinator.attachments = [
      DraftAttachment(
        originalFilename: "cover.png", relativePublishPath: "cover.png",
        repositoryPath: "static/cover.png", sourceFilePath: fixture.path)
    ]
    defer { coordinator.clearInlineAttachmentDrawings(in: view) }
    let range = NSRange(location: 0, length: source.utf16.count)
    coordinator.applyInlineAttachmentDrawings(in: view, applicationRange: range)
    XCTAssertEqual(coordinator.inlineAttachmentImageTasks.count, 1)
    for task in Array(coordinator.inlineAttachmentImageTasks.values) { await task.value }
    let first = try XCTUnwrap(coordinator.inlineAttachmentDrawingDescriptors.values.first?.image)
    let probes = await MarkdownInlineAttachmentImageCache.shared.sourceProbeCount
    for _ in 0..<10 {
      coordinator.applyInlineAttachmentDrawings(
        in: view, applicationRange: range, preservingExisting: true)
    }
    XCTAssertTrue(coordinator.inlineAttachmentImageTasks.isEmpty)
    let warmProbes = await MarkdownInlineAttachmentImageCache.shared.sourceProbeCount
    XCTAssertEqual(probes, warmProbes)
    let mainProbes = await MarkdownInlineAttachmentImageCache.shared.mainThreadSourceProbeCount
    XCTAssertEqual(mainProbes, 0)

    try writeImageFixture(to: fixture, width: 40)
    coordinator.inlineAttachmentImagePreparation.requested(fixture.path, now: .now - .seconds(3))
    coordinator.applyInlineAttachmentDrawings(
      in: view, applicationRange: range, preservingExisting: true)
    for task in Array(coordinator.inlineAttachmentImageTasks.values) { await task.value }
    let replaced = try XCTUnwrap(coordinator.inlineAttachmentDrawingDescriptors.values.first?.image)
    XCTAssertGreaterThan(replaced.size.width, first.size.width)

    try FileManager.default.removeItem(at: fixture)
    coordinator.inlineAttachmentImagePreparation.requested(fixture.path, now: .now - .seconds(3))
    coordinator.applyInlineAttachmentDrawings(
      in: view, applicationRange: range, preservingExisting: true)
    for task in Array(coordinator.inlineAttachmentImageTasks.values) { await task.value }
    XCTAssertTrue(coordinator.inlineAttachmentDrawingDescriptors.isEmpty)
    XCTAssertTrue(coordinator.inlineAttachmentGeometryReservations.isEmpty)
    XCTAssertEqual(view.string, source)

    try writeImageFixture(to: fixture, width: 24)
    coordinator.inlineAttachmentImagePreparation.requested(fixture.path, now: .now - .seconds(3))
    coordinator.applyInlineAttachmentDrawings(in: view, applicationRange: range)
    for task in Array(coordinator.inlineAttachmentImageTasks.values) { await task.value }
    XCTAssertNotNil(coordinator.inlineAttachmentDrawingDescriptors.values.first?.image)
  }

  func testImagePreparationInvalidationRejectsOldResultsAndFailuresExpire() {
    let session = MarkdownInlineImagePreparationSession()
    let now = ContinuousClock.now
    let path = "/tmp/cover.png"
    let request = session.requested(path, now: now)
    let generation = session.generation
    session.completed(path, succeeded: false, request: request, generation: generation, now: now)
    XCTAssertFalse(session.canAttempt(path, now: now + .seconds(1)))
    XCTAssertFalse(session.needsRefresh(path, now: now + .seconds(1)))
    XCTAssertTrue(session.canAttempt(path, now: now + .seconds(3)))
    XCTAssertTrue(session.needsRefresh(path, now: now + .seconds(3)))
    session.reset()
    session.requested(path, now: now)
    session.completed(path, succeeded: false, request: request, generation: generation, now: now)
    XCTAssertTrue(session.canAttempt(path, now: now))
    XCTAssertNotEqual(session.generation, generation)
    let older = session.requested(path, now: now)
    let newer = session.requested(path, now: now)
    session.completed(
      path, succeeded: true, request: newer, generation: session.generation, now: now)
    session.completed(
      path, succeeded: false, request: older, generation: session.generation, now: now)
    XCTAssertTrue(session.canAttempt(path, now: now))
  }

  func testCancelledImageLoadCannotInstallIntoChangedArticle() async throws {
    let fixture = FileManager.default.temporaryDirectory
      .appendingPathComponent("InlineCancelled-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: fixture) }
    try writeImageFixture(to: fixture, width: 16)
    let source = "Intro\n\n![cover](cover.png)\n\nTail"
    let coordinator = makeCoordinator(source: source, bodyMarkdown: source, bodyUTF16Offset: 0)
    let view = makeInlineImageDrawingTextView(source: source, coordinator: coordinator)
    coordinator.attachments = [
      DraftAttachment(
        originalFilename: "cover.png", relativePublishPath: "cover.png",
        repositoryPath: "static/cover.png", sourceFilePath: fixture.path)
    ]
    coordinator.applyInlineAttachmentDrawings(
      in: view, applicationRange: NSRange(location: 0, length: source.utf16.count))
    let oldTasks = Array(coordinator.inlineAttachmentImageTasks.values)
    XCTAssertEqual(oldTasks.count, 1)
    coordinator.invalidateInlineAttachmentCaches()
    coordinator.clearInlineAttachmentDrawings(in: view)
    view.string = "A different article"
    for task in oldTasks { await task.value }
    XCTAssertTrue(coordinator.inlineAttachmentDrawingDescriptors.isEmpty)
    XCTAssertTrue(coordinator.inlineAttachmentImageTasks.isEmpty)
    XCTAssertEqual(view.string, "A different article")
  }

  func testRepeatedInlineImageReplacementsRetainOnlyTheLatestRevision() async throws {
    let fixture = FileManager.default.temporaryDirectory
      .appendingPathComponent("InlineRevisions-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: fixture) }
    let cache = MarkdownInlineAttachmentImageCache()
    for width in [16, 24, 40, 64] {
      try writeImageFixture(to: fixture, width: width)
      let result = await cache.image(at: fixture)
      let payload = try XCTUnwrap(result)
      let count = await cache.count
      let bytes = await cache.cachedDecodedByteCount
      XCTAssertEqual(payload.image.width, width)
      XCTAssertEqual(count, 1)
      XCTAssertEqual(bytes, payload.decodedByteCount)
    }
    try Data("invalid replacement".utf8).write(to: fixture, options: .atomic)
    let failed = await cache.image(at: fixture)
    let bytes = await cache.cachedDecodedByteCount
    XCTAssertNil(failed)
    XCTAssertEqual(bytes, 0)
  }

  func testImageChangedDuringDecodeIsNeverCachedOrReturned() async throws {
    let fixture = FileManager.default.temporaryDirectory
      .appendingPathComponent("InlineDecodeRace-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: fixture) }
    try writeImageFixture(to: fixture, width: 40)
    let replacementData = try Data(contentsOf: fixture)
    let baselineCache = MarkdownInlineAttachmentImageCache()
    let payload = await baselineCache.image(at: fixture)
    let decoded = try XCTUnwrap(payload)
    for delete in [false, true] {
      try writeImageFixture(to: fixture, width: 16)
      let cache = MarkdownInlineAttachmentImageCache(decode: { url, _ in
        if delete {
          try? FileManager.default.removeItem(at: url)
        } else {
          try? replacementData.write(to: url, options: .atomic)
        }
        return decoded.image
      })
      let result = await cache.image(at: fixture)
      let count = await cache.count
      XCTAssertNil(result)
      XCTAssertEqual(count, 0)
    }
  }

  private func makeInlineImageDrawingTextView(
    source: String, coordinator: MacMarkdownTextView.Coordinator
  ) -> DroppableMarkdownTextView {
    let view = DroppableMarkdownTextView.makeTextKit2(
      frame: NSRect(x: 0, y: 0, width: 320, height: 480),
      containerSize: NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
    view.string = source
    view.textStorage?.setAttributes(
      coordinator.syntaxHighlightPalette.defaultAttributes,
      range: NSRange(location: 0, length: source.utf16.count))
    view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
    return view
  }

  private func writeImageFixture(to url: URL, width: Int) throws {
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 8, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
      to: url, options: .atomic)
  }

}

@MainActor
extension MarkdownInlineImageInteractionTests {
  func testInlineRevealKeepsSelectionAndGeometryAndCannotFadeAReplacement() throws {
    let view = makeTextView()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = view
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    let markdown = "![lake](/cover.png)"
    let source = markdown + "\n\nTail"
    view.string = source
    let caret = NSRange(location: source.utf16.count, length: 0)
    view.setSelectedRange(caret)
    func card() -> MarkdownInlineAttachmentDrawing {
      MarkdownInlineAttachmentDrawing(
        key: "cover", content: .image(path: "/cover.png", accessibilityText: "lake"),
        documentRange: NSRange(location: 0, length: markdown.utf16.count), sourceText: markdown,
        frame: NSRect(x: 12, y: 20, width: 180, height: 80), renderingAttributesSnapshots: [],
        originalParagraphStyle: nil, minimumLineHeight: 80,
        image: NSImage(size: NSSize(width: 160, height: 80)), isImageLoading: false)
    }
    let original = card()
    view.markdownInlineAttachmentDrawings = [original.key: original]
    view.inlineImageReveal.begin(original, in: view, wasCached: true)
    XCTAssertEqual(view.inlineImageReveal.opacity(for: original), 1)
    let beforeDecode = ProcessInfo.processInfo.systemUptime
    view.inlineImageReveal.begin(original, in: view, wasCached: false)
    if window.isVisible && view.visibleRect.intersects(original.frame) {
      let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      XCTAssertEqual(
        view.inlineImageReveal.opacity(for: original, at: beforeDecode), reduced ? 1 : 0)
    }
    let replacement = card()
    view.markdownInlineAttachmentDrawings = [replacement.key: replacement]
    XCTAssertEqual(view.inlineImageReveal.opacity(for: replacement, at: beforeDecode), 1)
    XCTAssertEqual(view.markdownInlineAttachmentDrawings[original.key]?.frame, original.frame)
    XCTAssertEqual(view.string, source)
    XCTAssertEqual(view.selectedRange(), caret)
    view.markdownInlineAttachmentDrawings = [:]
    XCTAssertEqual(view.inlineImageReveal.opacity(for: original, at: beforeDecode), 1)
  }

  func testImageToolbarHitTestingAndContextMenuUseOnlyCurrentImageSource() throws {
    let source = "![alt](/cover.png)\n\nTail"
    let view = makeTextView()
    view.string = source
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.contentView = view
    window.makeKeyAndOrderFront(nil)
    defer {
      view.inlineImagePopover?.close()
      window.orderOut(nil)
    }
    var requested: [NSRange] = []
    view.inlineImageToolsProvider = { range in
      requested.append(range)
      return AnyView(Text("Isolated image tools"))
    }
    let range = (source as NSString).range(of: "![alt](/cover.png)")
    let drawing = MarkdownInlineAttachmentDrawing(
      key: "cover", content: .image(path: "/cover.png", accessibilityText: "alt"),
      documentRange: range, sourceText: (source as NSString).substring(with: range),
      frame: NSRect(x: 12, y: 20, width: 180, height: 80), renderingAttributesSnapshots: [],
      originalParagraphStyle: nil, minimumLineHeight: 80, image: nil, isImageLoading: false)
    view.markdownInlineAttachmentDrawings = [drawing.key: drawing]
    XCTAssertFalse(view.showInlineImageTools(at: NSPoint(x: 500, y: 400)))
    XCTAssertTrue(view.showInlineImageTools(at: NSPoint(x: 30, y: 40)))
    XCTAssertEqual(requested.last, range)
    XCTAssertTrue(view.inlineImagePopover?.isShown == true)
    view.inlineImagePopover?.close()
    view.setSelectedRange(NSRange(location: 2, length: 0))
    view.openSelectedImageTools(nil)
    XCTAssertEqual(requested.last, NSRange(location: 2, length: 0))
    XCTAssertTrue(view.inlineImagePopover?.isShown == true)
    view.inlineImagePopover?.close()

    view.string = "changed source"
    XCTAssertFalse(view.showInlineImageTools(forKey: "cover"))
    XCTAssertFalse(view.showInlineImageTools(forKey: "missing"))
    XCTAssertEqual(requested.count, 2, "A stale drawing must never obtain toolbar content")
  }

  func testImageContextMenuDoesNotInterceptOrdinaryTextAndOpensExactCaretImage() throws {
    let source = "![alt](/cover.png)\n\nPlain tail"
    let view = makeTextView()
    view.string = source
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.contentView = view
    window.makeKeyAndOrderFront(nil)
    defer {
      view.inlineImagePopover?.close()
      window.orderOut(nil)
    }
    view.layoutManager?.ensureLayout(for: try XCTUnwrap(view.textContainer))
    let imageRect = view.firstRect(
      forCharacterRange: NSRange(location: 3, length: 1), actualRange: nil)
    let imageWindowRect = window.convertFromScreen(imageRect)
    let point = NSPoint(x: imageWindowRect.midX, y: imageWindowRect.midY)
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    )
    XCTAssertNil(view.inlineImageContextMenu(for: event))
    view.inlineImageToolsProvider = { _ in AnyView(Text("Tools")) }
    let menu = try XCTUnwrap(view.inlineImageContextMenu(for: event))
    XCTAssertEqual(menu.items.count, 1)
    XCTAssertEqual(menu.items.first?.title, String(localized: "打开图片工具"))
    XCTAssertTrue(menu.items.first?.target === view)
    XCTAssertEqual(
      menu.items.first?.action, #selector(DroppableMarkdownTextView.openSelectedImageTools(_:)))
    XCTAssertEqual(view.selectedRange().length, 0)
    XCTAssertTrue(
      NSLocationInRange(view.selectedRange().location, NSRange(location: 0, length: 17)))
  }

  func testReferenceVariantsNormalizeWrappedEncodedRelativePathsAndRejectEmptyReferences() {
    XCTAssertEqual(
      Set(MacMarkdownTextView.Coordinator.referenceVariants("  <./cover%20image.png> \n")),
      ["cover image.png", "/cover image.png"])
    XCTAssertEqual(
      Set(MacMarkdownTextView.Coordinator.referenceVariants("/cover.png")),
      ["cover.png", "/cover.png"])
    XCTAssertTrue(MacMarkdownTextView.Coordinator.referenceVariants("././").isEmpty)
    XCTAssertTrue(MacMarkdownTextView.Coordinator.referenceVariants("  \n").isEmpty)
  }
}
