import Foundation

public enum MarkdownAdvancedFormattingCommand: Equatable, Sendable {
  case bold
  case italic
  case strikethrough
  case inlineCode
  case blockquote
  case callout(MarkdownCalloutKind)
  case unorderedList
  case orderedList
  case taskList
  case removeFormatting
}

public enum MarkdownLineEditingCommand: Equatable, Sendable {
  case moveUp
  case moveDown
  case duplicateAbove
  case duplicateBelow
  case toggleTaskCompletion
  case deleteLine
  case toggleComment
}

/// Plans advanced Markdown edits without owning editor or undo state.
///
/// Every operation returns one `MarkdownSmartEdit`, so AppKit and SwiftUI
/// callers can apply it as a single undoable transaction.
public struct MarkdownAdvancedEditingService: Sendable {
  public init() {}

  /// Returns whether an input can change automatic-pairing state. Editors use
  /// this inexpensive gate before materializing their document body.
  public static func isAutomaticPairingCandidate(_ typedText: String) -> Bool {
    switch typedText {
    case "(", "[", "{", "（", "【", "《", "\"", "'", "“", "‘", "`", "$",
      ")", "]", "}", "）", "】", "》", "”", "’", "```", "~~~":
      true
    default:
      false
    }
  }

  public func formattingEdit(
    in markdown: String,
    selectedRange: NSRange,
    command: MarkdownAdvancedFormattingCommand
  ) -> MarkdownSmartEdit? {
    let source = markdown as NSString
    guard let selection = clamped(selectedRange, in: markdown) else {
      return nil
    }

    switch command {
    case .bold:
      return inlineFormattingEdit(in: source, selection: selection, style: .bold)
    case .italic:
      return inlineFormattingEdit(in: source, selection: selection, style: .italic)
    case .strikethrough:
      return inlineFormattingEdit(in: source, selection: selection, style: .strikethrough)
    case .inlineCode:
      return inlineFormattingEdit(in: source, selection: selection, style: .inlineCode)
    case .blockquote:
      return blockFormattingEdit(in: source, selection: selection, style: .blockquote)
    case .callout(let kind):
      guard let affectedRange = affectedLineRange(in: source, selection: selection),
        !intersectsFencedCode(in: source, range: affectedRange)
      else {
        return nil
      }
      return MarkdownCalloutAndPairingSupport.calloutEdit(
        in: source,
        selection: selection,
        affectedRange: affectedRange,
        kind: kind,
        newline: preferredNewline(in: markdown)
      )
    case .unorderedList:
      return blockFormattingEdit(in: source, selection: selection, style: .unorderedList)
    case .orderedList:
      return blockFormattingEdit(in: source, selection: selection, style: .orderedList)
    case .taskList:
      return blockFormattingEdit(in: source, selection: selection, style: .taskList)
    case .removeFormatting:
      return removeFormattingEdit(in: source, selection: selection)
    }
  }

  public func lineEdit(
    in markdown: String,
    selectedRange: NSRange,
    command: MarkdownLineEditingCommand
  ) -> MarkdownSmartEdit? {
    let source = markdown as NSString
    guard let selection = clamped(selectedRange, in: markdown),
      let affectedRange = affectedLineRange(in: source, selection: selection)
    else {
      return nil
    }
    if intersectsFencedCode(in: source, range: affectedRange) {
      return MarkdownCodeBlockEditingService().lineEdit(
        in: source,
        selection: selection,
        affectedRange: affectedRange,
        command: command
      )
    }

    switch command {
    case .moveUp:
      return moveUpEdit(in: source, selection: selection, affectedRange: affectedRange)
    case .moveDown:
      return moveDownEdit(in: source, selection: selection, affectedRange: affectedRange)
    case .duplicateAbove:
      return duplicateEdit(
        in: source,
        selection: selection,
        affectedRange: affectedRange,
        above: true
      )
    case .duplicateBelow:
      return duplicateEdit(
        in: source,
        selection: selection,
        affectedRange: affectedRange,
        above: false
      )
    case .toggleTaskCompletion:
      return toggleTaskCompletionEdit(
        in: source,
        selection: selection,
        affectedRange: affectedRange
      )
    case .deleteLine:
      return deleteLineEdit(
        in: source,
        selection: selection,
        affectedRange: affectedRange
      )
    case .toggleComment:
      return toggleCommentEdit(
        in: source,
        selection: selection,
        affectedRange: affectedRange
      )
    }
  }

  /// Plans automatic symbol pairing for text the editor is about to insert.
  ///
  /// Supported inputs include ASCII and Chinese brackets and quotes, one
  /// backtick for inline code, and triple-backtick or triple-tilde fences.
  /// A zero-length replacement with a moved selection means "skip over the
  /// existing closing symbol".
  public func pairingEdit(
    in markdown: String,
    selectedRange: NSRange,
    typedText: String
  ) -> MarkdownSmartEdit? {
    guard Self.isAutomaticPairingCandidate(typedText) else { return nil }
    let source = markdown as NSString
    guard let selection = clamped(selectedRange, in: markdown) else {
      return nil
    }

    if typedText == "```" || typedText == "~~~" {
      return MarkdownCalloutAndPairingSupport.fencePairingEdit(
        in: source,
        selection: selection,
        fence: typedText,
        newline: preferredNewline(in: markdown)
      )
    }
    if typedText == "$" {
      return MarkdownCalloutAndPairingSupport.dollarPairingEdit(
        in: markdown,
        source: source,
        selection: selection
      )
    }

    let pairs: [String: String] = [
      "(": ")",
      "[": "]",
      "{": "}",
      "（": "）",
      "【": "】",
      "《": "》",
      "\"": "\"",
      "'": "'",
      "“": "”",
      "‘": "’",
      "`": "`",
    ]

    let closingSymbols = Set(pairs.values)
    if selection.length == 0,
      closingSymbols.contains(typedText) || pairs[typedText] == typedText,
      text(at: selection.location, length: typedText.utf16.count, in: source) == typedText
    {
      return MarkdownSmartEdit(
        replacedRange: selection,
        replacement: "",
        selectedRange: NSRange(
          location: selection.location + typedText.utf16.count,
          length: 0
        )
      )
    }

    guard let closing = pairs[typedText] else { return nil }
    let selectedText = source.substring(with: selection)
    let replacement = typedText + selectedText + closing
    return MarkdownSmartEdit(
      replacedRange: selection,
      replacement: replacement,
      selectedRange: NSRange(
        location: selection.location + typedText.utf16.count,
        length: selection.length
      )
    )
  }

  private func inlineFormattingEdit(
    in source: NSString,
    selection: NSRange,
    style: MarkdownInlineStyle
  ) -> MarkdownSmartEdit? {
    let inspectionRange =
      selection.length == 0
      ? affectedLineRange(in: source, selection: selection) ?? selection
      : selection
    guard !intersectsFencedCode(in: source, range: inspectionRange) else {
      return nil
    }

    if selection.length == 0 {
      let marker = style.defaultMarker
      return MarkdownSmartEdit(
        replacedRange: selection,
        replacement: marker + marker,
        selectedRange: NSRange(
          location: selection.location + marker.utf16.count,
          length: 0
        )
      )
    }

    let selectedText = source.substring(with: selection)
    if selectedText.contains(where: \.isNewline) {
      return multilineInlineFormattingEdit(
        selectedText,
        selection: selection,
        style: style
      )
    }

    if let unwrapped = unwrappedInlineText(selectedText, style: style) {
      return MarkdownSmartEdit(
        replacedRange: selection,
        replacement: unwrapped,
        selectedRange: NSRange(
          location: selection.location,
          length: unwrapped.utf16.count
        )
      )
    }

    if let surroundingMarker = surroundingMarker(
      selection,
      in: source,
      style: style
    ) {
      let markerLength = surroundingMarker.utf16.count
      return MarkdownSmartEdit(
        replacedRange: NSRange(
          location: selection.location - markerLength,
          length: selection.length + markerLength * 2
        ),
        replacement: selectedText,
        selectedRange: NSRange(
          location: selection.location - markerLength,
          length: selection.length
        )
      )
    }

    let marker = wrappingMarker(for: selectedText, style: style)
    return MarkdownSmartEdit(
      replacedRange: selection,
      replacement: marker + selectedText + marker,
      selectedRange: NSRange(
        location: selection.location + marker.utf16.count,
        length: selection.length
      )
    )
  }

  private func multilineInlineFormattingEdit(
    _ selectedText: String,
    selection: NSRange,
    style: MarkdownInlineStyle
  ) -> MarkdownSmartEdit? {
    let block = selectedText as NSString
    let segments = lineSegments(in: block)
    let formattedSegments = segments.filter {
      !$0.content.trimmingCharacters(in: .whitespaces).isEmpty
    }
    guard !formattedSegments.isEmpty else { return nil }

    let shouldRemove = formattedSegments.allSatisfy {
      unwrappedInlineText($0.content, style: style) != nil
    }
    let replacement = segments.map { segment -> String in
      guard !segment.content.trimmingCharacters(in: .whitespaces).isEmpty else {
        return segment.content + segment.ending
      }

      let content: String
      if shouldRemove {
        content = unwrappedInlineText(segment.content, style: style) ?? segment.content
      } else {
        let marker = wrappingMarker(for: segment.content, style: style)
        content = marker + segment.content + marker
      }
      return content + segment.ending
    }
    .joined()

    return MarkdownSmartEdit(
      replacedRange: selection,
      replacement: replacement,
      selectedRange: NSRange(
        location: selection.location,
        length: replacement.utf16.count
      )
    )
  }

  private func blockFormattingEdit(
    in source: NSString,
    selection: NSRange,
    style: MarkdownBlockStyle
  ) -> MarkdownSmartEdit? {
    guard let affectedRange = affectedLineRange(in: source, selection: selection),
      !intersectsFencedCode(in: source, range: affectedRange)
    else {
      return nil
    }

    let block = source.substring(with: affectedRange) as NSString
    let segments = lineSegments(in: block)
    let nonEmptyLines = segments.filter {
      !$0.content.trimmingCharacters(in: .whitespaces).isEmpty
    }
    guard !nonEmptyLines.isEmpty else { return nil }

    let shouldRemove = nonEmptyLines.allSatisfy {
      parsedBlockLine($0.content).style == style
    }
    var orderedNumber = 1
    var firstPrefixChange: MarkdownPrefixChange?

    let replacement = segments.enumerated().map { index, segment -> String in
      guard !segment.content.trimmingCharacters(in: .whitespaces).isEmpty else {
        return segment.content + segment.ending
      }

      let parsed = parsedBlockLine(segment.content)
      let updated: String
      if shouldRemove {
        updated = parsed.indentation + parsed.content
      } else {
        let prefix: String
        switch style {
        case .blockquote:
          prefix = "> "
        case .unorderedList:
          prefix = "- "
        case .orderedList:
          prefix = "\(orderedNumber). "
          orderedNumber += 1
        case .taskList:
          prefix = "- [ ] "
        }
        updated = parsed.indentation + prefix + parsed.content
      }

      if index == 0 {
        firstPrefixChange = MarkdownPrefixChange(
          oldLength: parsed.prefix.utf16.count,
          newLength: max(
            0, updated.utf16.count - parsed.content.utf16.count - parsed.indentation.utf16.count)
        )
      }
      return updated + segment.ending
    }
    .joined()

    let updatedSelection = selectionAfterLineTransformation(
      originalSelection: selection,
      affectedRange: affectedRange,
      replacement: replacement,
      firstPrefixChange: firstPrefixChange
    )
    return MarkdownSmartEdit(
      replacedRange: affectedRange,
      replacement: replacement,
      selectedRange: updatedSelection
    )
  }

  private func removeFormattingEdit(
    in source: NSString,
    selection: NSRange
  ) -> MarkdownSmartEdit? {
    let editRange: NSRange
    if selection.length == 0 {
      guard let lineRange = affectedLineRange(in: source, selection: selection) else {
        return nil
      }
      editRange = lineContentsRange(in: source, lineRange: lineRange)
    } else {
      editRange = selection
    }

    guard !intersectsFencedCode(in: source, range: editRange) else {
      return nil
    }

    let selectedText = source.substring(with: editRange) as NSString
    let segments = lineSegments(in: selectedText)
    let replacement = segments.map { segment -> String in
      let parsed = parsedBlockLine(segment.content)
      return parsed.indentation
        + removingInlineFormatting(from: parsed.content)
        + segment.ending
    }
    .joined()
    guard replacement != selectedText as String else { return nil }

    return MarkdownSmartEdit(
      replacedRange: editRange,
      replacement: replacement,
      selectedRange: NSRange(
        location: editRange.location,
        length: replacement.utf16.count
      )
    )
  }

  public func backspacePairEdit(
    in markdown: String,
    selectedRange: NSRange
  ) -> MarkdownSmartEdit? {
    guard selectedRange.location >= 0,
      selectedRange.length >= 0,
      Range(selectedRange, in: markdown) != nil
    else {
      return nil
    }
    return MarkdownCalloutAndPairingSupport.backspacePairEdit(
      in: markdown,
      selectedRange: selectedRange
    )
  }

}
