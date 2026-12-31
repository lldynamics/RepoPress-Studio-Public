import AppKit

/// Paint-only fade for freshly decoded, visible photos. There is at most one
/// short-lived ticker per editor, regardless of the number of visible images.
@MainActor
final class MarkdownInlineImageReveal {
  private struct Entry {
    let image: ObjectIdentifier
    let start: TimeInterval
  }

  private var entries: [String: Entry] = [:]
  private var ticker: Task<Void, Never>?

  func begin(
    _ drawing: MarkdownInlineAttachmentDrawing, in view: DroppableMarkdownTextView,
    wasCached: Bool
  ) {
    guard !wasCached, case .image = drawing.content, let image = drawing.image,
      view.window?.isVisible == true, view.visibleRect.intersects(drawing.frame),
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    else { return }
    entries[drawing.key] = Entry(
      image: ObjectIdentifier(image), start: ProcessInfo.processInfo.systemUptime)
    guard ticker == nil else { return }
    ticker = Task { @MainActor [weak self, weak view] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
        guard let self, let view, !Task.isCancelled else { return }
        if !self.advance(in: view) { return }
      }
    }
  }

  func opacity(
    for drawing: MarkdownInlineAttachmentDrawing,
    at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) -> CGFloat {
    guard let entry = entries[drawing.key], let image = drawing.image,
      entry.image == ObjectIdentifier(image),
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    else { return 1 }
    return WorkbenchMotion.imageOpacity(elapsed: uptime - entry.start)
  }

  func stop() {
    ticker?.cancel()
    ticker = nil
    entries.removeAll()
  }

  private func advance(in view: DroppableMarkdownTextView) -> Bool {
    guard view.window?.isVisible == true else {
      stop()
      return false
    }
    for (key, entry) in entries {
      guard let drawing = view.markdownInlineAttachmentDrawings[key],
        let image = drawing.image, ObjectIdentifier(image) == entry.image,
        view.visibleRect.intersects(drawing.frame)
      else {
        entries[key] = nil
        continue
      }
      // Invalidate the final frame too, including when Reduce Motion changes mid-fade.
      view.setNeedsDisplay(drawing.frame)
      if opacity(for: drawing) >= 1 { entries[key] = nil }
    }
    if entries.isEmpty { ticker = nil }
    return !entries.isEmpty
  }
}
