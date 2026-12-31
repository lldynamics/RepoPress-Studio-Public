import AppKit
import PublishingMarkdownCore

enum MarkdownInlineImageLayout {
  // Reserve geometry before decoding. A thumbnail arriving asynchronously must
  // never move the caret or change the editor's scroll position.
  static func height(column: CGFloat, html: Bool) -> CGFloat {
    guard !html, column.isFinite, column > 0 else { return 164 }
    // Compact columns keep the original 164 pt card (180 pt paragraph).
    // Expand smoothly on wide pages without resizing when decoding completes.
    let limit = 164 + 2 * max(0, column - 640)
    return min(280, limit, max(128, (column * 0.48).rounded()))
  }

  static func fittedRect(image: CGSize, in bounds: NSRect) -> NSRect? {
    guard image.width > 0, image.height > 0, bounds.width > 0, bounds.height > 0 else {
      return nil
    }
    let scale = min(1, bounds.width / image.width, bounds.height / image.height)
    let w = image.width * scale
    let h = image.height * scale
    return NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
  }

  static func frame(for source: MarkdownImageSource, in available: NSRect) -> NSRect {
    guard let percent = source.widthPercent else { return available }
    let width = available.width * CGFloat(percent) / 100
    let x: CGFloat
    switch source.alignment ?? .center {
    case .left: x = available.minX
    case .center: x = available.midX - width / 2
    case .right: x = available.maxX - width
    }
    return NSRect(x: x, y: available.minY, width: width, height: available.height)
  }
}

/// Synchronous viewport state contains no file-system probes or decoded images.
/// A visible card is revalidated on the next reconciliation after the interval;
/// failed paths are retried too. Attachments/article changes invalidate the token.
@MainActor
final class MarkdownInlineImagePreparationSession {
  private struct Check {
    var instant: ContinuousClock.Instant
    let request: UUID
    var failed: Bool
  }
  private var checks: [String: Check] = [:]
  private(set) var generation = UUID()
  private let freshness: Duration

  init(freshness: Duration = .seconds(2)) { self.freshness = freshness }

  func reset() {
    generation = UUID()
    checks.removeAll()
  }

  func canAttempt(_ path: String, now: ContinuousClock.Instant = .now) -> Bool {
    guard let check = checks[path], check.failed else { return true }
    return now - check.instant >= freshness
  }

  func needsRefresh(_ path: String, now: ContinuousClock.Instant = .now) -> Bool {
    guard let check = checks[path] else { return true }
    return now - check.instant >= freshness
  }

  @discardableResult
  func requested(_ path: String, now: ContinuousClock.Instant = .now) -> UUID {
    if checks.count >= 128, checks[path] == nil { checks.removeAll(keepingCapacity: true) }
    let request = UUID()
    checks[path] = Check(instant: now, request: request, failed: false)
    return request
  }

  func completed(
    _ path: String, succeeded: Bool, request: UUID, generation: UUID,
    now: ContinuousClock.Instant = .now
  ) {
    guard self.generation == generation, var check = checks[path], check.request == request
    else { return }
    check.instant = now
    check.failed = !succeeded
    checks[path] = check
  }
}

extension MacMarkdownTextView.Coordinator {
  func loadInlineAttachmentImage(
    from sourceURL: URL, content: MarkdownInlineAttachmentDrawing.Content,
    key: String, in textView: NSTextView
  ) {
    inlineAttachmentImageTasks[key]?.cancel()
    let request = inlineAttachmentImagePreparation.requested(sourceURL.path)
    let generation = inlineAttachmentImagePreparation.generation
    inlineAttachmentImageTasks[key] = Task { @MainActor [weak self, weak textView] in
      let payload = await MarkdownInlineAttachmentImageCache.shared.image(at: sourceURL)
      guard let self, let textView, !Task.isCancelled,
        self.inlineAttachmentImagePreparation.generation == generation,
        let current = self.inlineAttachmentDrawingDescriptors[key],
        current.content == content
      else { return }
      guard self.inlineAttachmentDrawingMatchesCurrentReservation(current, in: textView) else {
        self.removeInlineAttachmentDrawing(forKey: key, in: textView)
        return
      }
      self.inlineAttachmentImagePreparation.completed(
        sourceURL.path, succeeded: payload != nil, request: request, generation: generation)
      guard let payload else {
        self.removeInlineAttachmentDrawing(forKey: key, in: textView)
        return
      }
      let updated = MarkdownInlineAttachmentDrawing(
        key: current.key,
        content: current.content,
        documentRange: current.documentRange,
        sourceText: current.sourceText,
        frame: current.frame,
        renderingAttributesSnapshots: current.renderingAttributesSnapshots,
        originalParagraphStyle: current.originalParagraphStyle,
        minimumLineHeight: current.minimumLineHeight,
        image: NSImage(cgImage: payload.image, size: .zero),
        isImageLoading: false
      )
      self.inlineAttachmentDrawingDescriptors[key] = updated
      self.inlineAttachmentImageTasks[key] = nil
      if let droppableTextView = textView as? DroppableMarkdownTextView {
        droppableTextView.markdownInlineAttachmentDrawings =
          self
          .inlineAttachmentDrawingDescriptors
        if current.isImageLoading, current.image == nil {
          droppableTextView.inlineImageReveal.begin(
            updated, in: droppableTextView, wasCached: payload.wasCached)
        }
      }
    }
  }

}
