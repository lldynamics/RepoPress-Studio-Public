import Foundation
import PublishingWorkbenchCore

struct MarkdownComposerSelectionMutation {
  var draft: ArticleDraft
  var selectedRange: NSRange
}

/// The body, selection and optimistic revisions that an asynchronous media
/// import must still match before it can insert its Markdown. Keeping this
/// value immutable prevents a later caret move from redirecting the import.
struct MarkdownComposerAttachmentInsertionSnapshot: Equatable {
  let bodyMarkdown: String
  let selectedRange: NSRange
  let bodyRevision: UInt64
  let editorMetadataRevision: UInt64

  init(
    bodyMarkdown: String,
    selectedRange: NSRange,
    bodyRevision: UInt64,
    editorMetadataRevision: UInt64,
    selectionEditingService: MarkdownComposerSelectionEditingService =
      MarkdownComposerSelectionEditingService()
  ) {
    self.bodyMarkdown = bodyMarkdown
    self.selectedRange = selectionEditingService.clamped(
      selectedRange,
      length: (bodyMarkdown as NSString).length
    )
    self.bodyRevision = bodyRevision
    self.editorMetadataRevision = editorMetadataRevision
  }

  func matches(
    bodyMarkdown: String,
    bodyRevision: UInt64,
    editorMetadataRevision: UInt64
  ) -> Bool {
    self.bodyMarkdown == bodyMarkdown
      && self.bodyRevision == bodyRevision
      && self.editorMetadataRevision == editorMetadataRevision
  }

  func replacingSelection(
    in draft: ArticleDraft,
    with markdown: String,
    selectionEditingService: MarkdownComposerSelectionEditingService =
      MarkdownComposerSelectionEditingService()
  ) -> MarkdownComposerSelectionMutation {
    var sourceDraft = draft
    sourceDraft.bodyMarkdown = bodyMarkdown
    return selectionEditingService.replacingSelection(
      in: sourceDraft,
      selectedRange: selectedRange,
      with: markdown
    )
  }
}

struct MarkdownComposerSelectionEditingService {
  func replacingSelection(
    in draft: ArticleDraft,
    selectedRange: NSRange,
    with markdown: String
  ) -> MarkdownComposerSelectionMutation {
    var updated = draft
    let source = updated.bodyMarkdown as NSString
    let range = editingRange(in: source, selectedRange: selectedRange)
    let nl = updated.bodyMarkdown.contains("\r\n") ? "\r\n" : "\n"
    let before = source.substring(to: range.location)
    let after = source.substring(from: range.location + range.length)
    let needsLeadingBreak = range.location > 0 && before.last?.isNewline != true
    let needsTrailingBreak =
      range.location + range.length < source.length && after.first?.isNewline != true
    let insertion = "\(needsLeadingBreak ? nl : "")\(markdown)\(needsTrailingBreak ? nl : "")"
    updated.bodyMarkdown = source.replacingCharacters(in: range, with: insertion)
    return MarkdownComposerSelectionMutation(
      draft: updated,
      selectedRange: NSRange(
        location: range.location + (insertion as NSString).length,
        length: 0
      )
    )
  }

  func replacingRawSelection(
    in draft: ArticleDraft,
    selectedRange: NSRange,
    with text: String
  ) -> MarkdownComposerSelectionMutation {
    var updated = draft
    let source = updated.bodyMarkdown as NSString
    let range = editingRange(in: source, selectedRange: selectedRange)
    updated.bodyMarkdown = source.replacingCharacters(in: range, with: text)
    return MarkdownComposerSelectionMutation(
      draft: updated,
      selectedRange: NSRange(
        location: range.location + (text as NSString).length,
        length: 0
      )
    )
  }

  func selectedText(in text: String, selectedRange: NSRange) -> String {
    let source = text as NSString
    let range = clamped(selectedRange, length: source.length)
    guard range.length > 0 else { return "" }
    return source.substring(with: range)
  }

  func editingRange(in source: NSString, selectedRange: NSRange) -> NSRange {
    clamped(selectedRange, length: source.length)
  }

  func clamped(_ range: NSRange, length: Int) -> NSRange {
    let location = min(max(range.location, 0), length)
    let maxLength = max(0, length - location)
    return NSRange(location: location, length: min(max(range.length, 0), maxLength))
  }
}
