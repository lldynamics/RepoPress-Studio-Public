import AppKit
import PublishingDomainContracts
import PublishingMarkdownCore
import SwiftUI

struct MarkdownInlineImageTarget {
  let source: MarkdownImageSource
  let range: NSRange
  let body: String
  let attachment: DraftAttachment?
}

extension MacMarkdownTextView {
  func configureInlineImageTools(on textView: DroppableMarkdownTextView, coordinator: Coordinator) {
    guard let provider = imageToolsContent else {
      textView.inlineImageToolsProvider = nil
      return
    }
    textView.inlineImageToolsProvider = { [weak coordinator] range in
      guard let coordinator, coordinator.allowsLiveBodyChanges,
        !coordinator.isShowingReadOnlyPresentation,
        let target = coordinator.inlineImageTarget(in: range)
      else { return nil }
      return provider(target)
    }
  }
}

extension MacMarkdownTextView.Coordinator {
  static func referenceVariants(_ value: String) -> [String] {
    var normalized =
      value
      .removingPercentEncoding?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      ?? value.trimmingCharacters(in: .whitespacesAndNewlines)
    if normalized.hasPrefix("<"), normalized.hasSuffix(">"), normalized.count > 2 {
      normalized.removeFirst()
      normalized.removeLast()
    }
    while normalized.hasPrefix("./") { normalized.removeFirst(2) }
    guard !normalized.isEmpty else { return [] }
    let variants =
      normalized.hasPrefix("/")
      ? [normalized, String(normalized.dropFirst())]
      : [normalized, "/" + normalized]
    return Array(Set(variants))
  }

  func inlineImageTarget(in documentRange: NSRange) -> MarkdownInlineImageTarget? {
    guard let textView, !textView.hasMarkedText() else { return nil }
    flushPendingBindingWrites(notifyingDocumentCommit: true)
    let offset = documentRange.location - bodyUTF16Offset
    guard offset >= 0,
      let occurrence = MarkdownImageSource.occurrences(in: bodyMarkdown).first(where: {
        NSLocationInRange(offset, $0.range)
          || (documentRange.length > 0
            && NSIntersectionRange(
              NSRange(location: offset, length: documentRange.length), $0.range
            ).length > 0)
      })
    else { return nil }
    let matches = attachments.filter { attachment in
      [attachment.relativePublishPath, attachment.repositoryPath, attachment.remoteURL]
        .compactMap { $0 }.contains {
          Self.normalizedImageReference($0)
            == Self.normalizedImageReference(occurrence.image.reference)
        }
    }
    return MarkdownInlineImageTarget(
      source: occurrence.image, range: occurrence.range, body: bodyMarkdown,
      attachment: matches.count == 1 ? matches.first : nil)
  }

  private static func normalizedImageReference(_ reference: String) -> String {
    var result = reference.removingPercentEncoding ?? reference
    while result.hasPrefix("./") { result.removeFirst(2) }
    return result
  }
}

extension MarkdownEditorCommandTarget {
  func isCurrentInlineImage(_ target: MarkdownInlineImageTarget, draftID: UUID) -> Bool {
    guard documentID == draftID, let coordinator, coordinator.allowsLiveBodyChanges,
      !coordinator.isShowingReadOnlyPresentation, let textView = coordinator.textView,
      !textView.hasMarkedText()
    else { return false }
    coordinator.flushPendingBindingWrites(notifyingDocumentCommit: true)
    return coordinator.bodyMarkdown == target.body
  }

  func applyInlineImageSource(
    _ source: MarkdownImageSource, target: MarkdownInlineImageTarget, draftID: UUID,
    beforeApply: () -> Bool = { true }
  ) -> Bool {
    guard isCurrentInlineImage(target, draftID: draftID), let coordinator,
      let textView = coordinator.textView
    else { return false }
    let replacement = source.rendered()
    let selection = textView.selectedRange()
    let bodySelection = NSRange(
      location: max(0, selection.location - coordinator.bodyUTF16Offset),
      length: selection.length)
    let replacementLength = (replacement as NSString).length
    let updatedSelection: NSRange
    if bodySelection.location >= NSMaxRange(target.range) {
      updatedSelection = NSRange(
        location: bodySelection.location + replacementLength - target.range.length,
        length: bodySelection.length)
    } else if NSMaxRange(bodySelection) <= target.range.location {
      updatedSelection = bodySelection
    } else {
      updatedSelection = NSRange(
        location: target.range.location + replacementLength, length: 0)
    }
    let request = MarkdownTextEditRequest(
      expectedText: target.body,
      edit: MarkdownSmartEdit(
        replacedRange: target.range, replacement: replacement,
        selectedRange: updatedSelection))
    textView.undoManager?.beginUndoGrouping()
    defer { textView.undoManager?.endUndoGrouping() }
    guard
      coordinator.handle(request, in: textView, beforeApply: { _ in beforeApply() })?.wasApplied
        == true
    else { return false }
    coordinator.flushPendingBindingWrites(notifyingDocumentCommit: true)
    closeInlineImageTools()
    return true
  }

  func closeInlineImageTools() {
    (coordinator?.textView as? DroppableMarkdownTextView)?.inlineImagePopover?.close()
  }

  var inlineImageUndoManager: UndoManager? { coordinator?.textView?.undoManager }
}

extension DroppableMarkdownTextView {
  func inlineImageContextMenu(for event: NSEvent) -> NSMenu? {
    guard inlineImageToolsProvider != nil else { return nil }
    let point = convert(event.locationInWindow, from: nil)
    let index = characterIndexForInsertion(at: point)
    let nsString = string as NSString
    guard index <= nsString.length else { return nil }
    let clampedLocation = min(index, max(0, nsString.length - 1))
    let lineRange = nsString.lineRange(for: NSRange(location: clampedLocation, length: 0))
    let lineText = nsString.substring(with: lineRange)
    let lineOffset = index - lineRange.location
    guard
      MarkdownImageSource.occurrences(in: lineText).contains(where: {
        NSLocationInRange(lineOffset, $0.range)
      })
    else { return nil }
    setSelectedRange(NSRange(location: index, length: 0))
    let menu = NSMenu()
    let item = NSMenuItem(
      title: String(localized: "打开图片工具"), action: #selector(openSelectedImageTools(_:)),
      keyEquivalent: "")
    item.target = self
    menu.addItem(item)
    return menu
  }

  func showInlineImageTools(forKey key: String) -> Bool {
    guard let drawing = markdownInlineAttachmentDrawings[key], case .image = drawing.content,
      drawing.documentRange.location >= 0,
      NSMaxRange(drawing.documentRange) <= (string as NSString).length,
      (string as NSString).substring(with: drawing.documentRange) == drawing.sourceText
    else { return false }
    return showInlineImageTools(range: drawing.documentRange, rect: drawing.frame)
  }

  func showInlineImageTools(at point: NSPoint) -> Bool {
    if let drawing = markdownInlineAttachmentDrawings.values.first(where: {
      if case .image = $0.content { return $0.frame.contains(point) }
      return false
    }) {
      return showInlineImageTools(forKey: drawing.key)
    }
    return false
  }

  @objc func openSelectedImageTools(_ sender: Any?) {
    let screenRect = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
    let rect =
      window.map { convert($0.convertFromScreen(screenRect), from: nil) }
      ?? NSRect(origin: visibleRect.origin, size: NSSize(width: 1, height: 1))
    _ = showInlineImageTools(range: selectedRange(), rect: rect)
  }

  func showInlineImageTools(range: NSRange, rect: NSRect) -> Bool {
    guard !hasMarkedText(), let content = inlineImageToolsProvider?(range), window != nil else {
      return false
    }
    inlineImagePopover?.close()
    let popover = NSPopover()
    popover.behavior = .transient
    popover.contentViewController = NSHostingController(rootView: content)
    inlineImagePopover = popover
    popover.show(relativeTo: rect, of: self, preferredEdge: .maxY)
    return true
  }
}
