import AppKit
import PublishingMarkdownCore

@MainActor
enum MarkdownTextKit2RangeAdapter {
  /// TextKit and NSRange both use UTF-16. Reading the storage length avoids
  /// requesting a Swift String snapshot just to validate a viewport range.
  static func documentLength(in textView: NSTextView) -> Int {
    textView.textStorage?.length ?? (textView.string as NSString).length
  }

  /// Validate before adding the front matter offset or calling NSMaxRange.
  nonisolated static func documentRange(
    _ range: NSRange, offset: Int = 0, length: Int
  ) -> NSRange? {
    guard offset >= 0, offset <= length, range.location != NSNotFound,
      range.location >= 0, range.location <= length - offset, range.length >= 0,
      range.length <= length - offset - range.location
    else { return nil }
    return NSRange(location: offset + range.location, length: range.length)
  }

  struct RangeResolver {
    let manager: NSTextLayoutManager
    let contentManager: NSTextContentManager
    let baseRange: NSRange
    let baseTextRange: NSTextRange

    func textRange(for range: NSRange) -> NSTextRange? {
      guard range.location != NSNotFound,
        range.location >= baseRange.location,
        NSMaxRange(range) <= NSMaxRange(baseRange),
        let start = contentManager.location(
          baseTextRange.location,
          offsetBy: range.location - baseRange.location
        ),
        let end = contentManager.location(start, offsetBy: range.length)
      else { return nil }
      return NSTextRange(location: start, end: end)
    }
  }

  static func textRange(
    for range: NSRange,
    in textView: NSTextView
  ) -> NSTextRange? {
    guard let contentManager = textView.textLayoutManager?.textContentManager else {
      return nil
    }
    let length = documentLength(in: textView)
    guard documentRange(range, length: length) != nil,
      let start = contentManager.location(
        contentManager.documentRange.location,
        offsetBy: range.location
      ),
      let end = contentManager.location(start, offsetBy: range.length)
    else {
      return nil
    }
    return NSTextRange(location: start, end: end)
  }

  static func range(
    for textRange: NSTextRange,
    in textView: NSTextView
  ) -> NSRange? {
    guard let contentManager = textView.textLayoutManager?.textContentManager else {
      return nil
    }
    let location = contentManager.offset(
      from: contentManager.documentRange.location,
      to: textRange.location
    )
    let length = contentManager.offset(
      from: textRange.location,
      to: textRange.endLocation
    )
    guard location >= 0, length >= 0 else { return nil }
    return NSRange(location: location, length: length)
  }

  static func visibleRange(in textView: NSTextView) -> NSRange? {
    guard
      let viewportRange = textView.textLayoutManager?
        .textViewportLayoutController.viewportRange
    else {
      return nil
    }
    return range(for: viewportRange, in: textView)
  }

  /// Returns the part of a document range that can be positioned from the
  /// current viewport without forcing TextKit to lay out an offscreen range.
  static func visibleGeometryRange(
    for range: NSRange,
    in textView: NSTextView
  ) -> NSRange? {
    guard let visibleRange = visibleRange(in: textView) else { return nil }
    return visibleGeometryRange(for: range, within: visibleRange)
  }

  nonisolated static func visibleGeometryRange(
    for range: NSRange,
    within visibleRange: NSRange
  ) -> NSRange? {
    if range.length == 0 {
      guard range.location >= visibleRange.location,
        range.location <= NSMaxRange(visibleRange)
      else { return nil }
      return range
    }
    let intersection = NSIntersectionRange(range, visibleRange)
    return intersection.length > 0 ? intersection : nil
  }

  static func rangeResolver(
    for baseRange: NSRange,
    in textView: NSTextView
  ) -> RangeResolver? {
    guard let manager = textView.textLayoutManager,
      let contentManager = manager.textContentManager,
      let baseTextRange = textRange(for: baseRange, in: textView)
    else { return nil }
    return RangeResolver(
      manager: manager,
      contentManager: contentManager,
      baseRange: baseRange,
      baseTextRange: baseTextRange
    )
  }

  static func addRenderingAttributes(
    _ attributes: [NSAttributedString.Key: Any],
    for range: NSRange,
    in textView: NSTextView
  ) {
    guard let manager = textView.textLayoutManager,
      let textRange = textRange(for: range, in: textView)
    else { return }
    for (attribute, value) in attributes {
      manager.addRenderingAttribute(attribute, value: value, for: textRange)
    }
  }

  static func addRenderingAttributes(
    _ attributes: [NSAttributedString.Key: Any],
    for range: NSRange,
    using resolver: RangeResolver
  ) {
    guard let textRange = resolver.textRange(for: range) else { return }
    for (attribute, value) in attributes {
      resolver.manager.addRenderingAttribute(attribute, value: value, for: textRange)
    }
  }

  @discardableResult
  static func applySyntaxHighlighting(
    _ snapshot: MarkdownSyntaxHighlightSnapshot,
    defaultAttributes: [NSAttributedString.Key: Any],
    styleAttributes: [MarkdownSyntaxHighlightStyle: [NSAttributedString.Key: Any]],
    codeTokenAttributes: [MarkdownCodeTokenKind: [NSAttributedString.Key: Any]] = [:],
    unclippedCodeBlockRanges: [NSRange]? = nil,
    in textView: NSTextView
  ) -> Int {
    guard let resolver = rangeResolver(for: snapshot.range, in: textView) else {
      return 0
    }

    for (attribute, value) in defaultAttributes {
      resolver.manager.addRenderingAttribute(
        attribute,
        value: value,
        for: resolver.baseTextRange
      )
    }

    var appliedRunCount = 0
    var hasCodeBlockRun = false
    for run in snapshot.runs {
      let intersection = NSIntersectionRange(run.range, snapshot.range)
      guard intersection.length > 0,
        let attributes = styleAttributes[run.style],
        let runRange = resolver.textRange(for: intersection)
      else {
        continue
      }
      if run.style == .codeBlock {
        hasCodeBlockRun = true
      }
      for (attribute, value) in attributes {
        resolver.manager.addRenderingAttribute(attribute, value: value, for: runRange)
      }
      appliedRunCount += 1
    }
    if hasCodeBlockRun, !codeTokenAttributes.isEmpty {
      let source = textView.string as NSString
      let candidateBlocks =
        unclippedCodeBlockRanges
        ?? MarkdownCodeRangeScanner.scan(textView.string).blockRanges
      for blockRange in candidateBlocks {
        guard NSIntersectionRange(blockRange, snapshot.range).length > 0 else { continue }
        let tokenRuns = MarkdownCodeSyntaxHighlighter.utf16TokenRuns(
          in: source,
          fencedBlockRange: blockRange,
          clipTo: snapshot.range
        )
        for tokenRun in tokenRuns {
          guard let attrs = codeTokenAttributes[tokenRun.kind],
            let textRange = resolver.textRange(for: tokenRun.range)
          else { continue }
          for (attribute, value) in attrs {
            resolver.manager.addRenderingAttribute(attribute, value: value, for: textRange)
          }
          appliedRunCount += 1
        }
      }
    }
    for fontRun in MarkdownTextViewSemanticAttributeApplier.composedFontRuns(
      snapshot,
      within: snapshot.range,
      defaultAttributes: defaultAttributes,
      styleAttributes: styleAttributes
    ) {
      guard let runRange = resolver.textRange(for: fontRun.range) else { continue }
      resolver.manager.addRenderingAttribute(.font, value: fontRun.font, for: runRange)
    }
    return appliedRunCount
  }

  static func removeRenderingAttributes(
    _ attributes: [NSAttributedString.Key],
    for range: NSRange,
    in textView: NSTextView
  ) {
    guard let manager = textView.textLayoutManager,
      let textRange = textRange(for: range, in: textView)
    else {
      return
    }
    for attribute in attributes {
      manager.removeRenderingAttribute(attribute, for: textRange)
    }
  }

  static func removeRenderingAttribute(
    _ attribute: NSAttributedString.Key,
    for range: NSRange,
    in textView: NSTextView
  ) {
    guard let manager = textView.textLayoutManager,
      let textRange = textRange(for: range, in: textView)
    else { return }
    manager.removeRenderingAttribute(attribute, for: textRange)
  }

  static func rect(for range: NSRange, in textView: NSTextView) -> NSRect? {
    guard let manager = textView.textLayoutManager,
      let textRange = textRange(for: range, in: textView)
    else { return nil }

    manager.ensureLayout(for: textRange)
    var result = NSRect.null
    manager.enumerateTextSegments(
      in: textRange,
      type: .standard,
      options: []
    ) { _, rect, _, _ in
      result = result.union(rect)
      return true
    }
    if !result.isNull, !result.isEmpty {
      return result.offsetBy(
        dx: textView.textContainerOrigin.x,
        dy: textView.textContainerOrigin.y
      )
    }

    let screenRect = textView.firstRect(
      forCharacterRange: range,
      actualRange: nil
    )
    guard !screenRect.isEmpty else { return nil }
    let windowRect = textView.window?.convertFromScreen(screenRect) ?? screenRect
    return textView.convert(windowRect, from: nil)
  }

  static func rect(
    for range: NSRange,
    using resolver: RangeResolver,
    in textView: NSTextView,
    ensuringLayout: Bool = true
  ) -> NSRect? {
    guard let textRange = resolver.textRange(for: range) else { return nil }
    if ensuringLayout {
      resolver.manager.ensureLayout(for: textRange)
    }
    var result = NSRect.null
    resolver.manager.enumerateTextSegments(
      in: textRange,
      type: .standard,
      options: []
    ) { _, rect, _, _ in
      result = result.union(rect)
      return true
    }
    if !result.isNull, !result.isEmpty {
      return result.offsetBy(
        dx: textView.textContainerOrigin.x,
        dy: textView.textContainerOrigin.y
      )
    }
    return nil
  }
}
