import AppKit
import NaturalLanguage
import PublishingCoreSupport
import PublishingMarkdownCore

/// The remaining suggestion is valid only at this exact position in this body.
struct MarkdownGhostSuggestion {
  let draftID: UUID
  let body: String
  let cursor: Int
  let text: String

  func matches(_ selection: NSRange) -> Bool {
    selection.length == 0 && selection.location == cursor
  }
}

enum MarkdownGhostAcceptance {
  case word, sentence, all

  /// Always slice the original suggestion. Tokenizers can skip whitespace,
  /// punctuation and symbols, none of which may disappear between accepts.
  func prefix(in text: String) -> String {
    guard self != .all, let start = text.firstIndex(where: { !$0.isWhitespace }) else {
      return text
    }
    let limit = text[start...].firstIndex(where: \.isNewline) ?? text.endIndex
    let tokenizer = NLTokenizer(unit: self == .word ? .word : .sentence)
    tokenizer.string = text
    var end = self == .word ? text.index(after: start) : limit
    tokenizer.enumerateTokens(in: start..<limit) { range, _ in
      if self == .sentence || range.lowerBound == start
        || (range.lowerBound > start
          && text[start..<range.lowerBound].allSatisfy({
            $0.isPunctuation || $0.isWhitespace
          }))
      {
        end = min(range.upperBound, limit)
      }
      return false
    }
    // Token boundaries are UTF-16 based. Never split a composed character
    // (for example, a family emoji) when converting the split back to Swift.
    if end.samePosition(in: text) == nil {
      end = text.indices.first(where: { $0 > end }) ?? text.endIndex
    }
    if self == .sentence {
      // A Chinese sentence need not be followed by a space. Keep a paragraph
      // break for the next acceptance even if the system grouped both lines.
      if let stop = text[start..<end].firstIndex(where: { "。！？".contains($0) }) {
        end = text.index(after: stop)
      }
      while start < end, text[text.index(before: end)].isWhitespace {
        end = text.index(before: end)
      }
    }
    // Keep closing punctuation with the preceding word/sentence. The next
    // invocation takes intervening spaces together with the next token.
    while end < limit, "，、。！？：；,.!?;:…’”」』】）》".contains(text[end]) {
      end = text.index(after: end)
    }
    if text[end...].allSatisfy(\.isWhitespace) { return text }
    return String(text[..<end])
  }
}

extension MarkdownEditorCommandTarget {
  /// Run the same guarded native edit as other keyboard completions, before
  /// another key event can consume the remainder at an out-of-date cursor.
  func insertGhostPrefix(
    _ prefix: String, of suggestion: MarkdownGhostSuggestion
  ) -> MarkdownGhostSuggestion? {
    guard documentID == suggestion.draftID, let coordinator,
      coordinator.commandTarget === self, let view = coordinator.textView,
      view.isEditable, !view.hasMarkedText(), coordinator.allowsLiveBodyChanges,
      !coordinator.isShowingReadOnlyPresentation, coordinator.hasValidDocumentBodyMapping,
      !coordinator.isApplyingAutomaticPairing, !coordinator.isApplyingCollaborativeEdits,
      view.selectedRange()
        == NSRange(
          location: coordinator.bodyUTF16Offset + suggestion.cursor, length: 0),
      MarkdownSourceEquality.matches(suggestion.body, coordinator.bodyMarkdown)
    else { return nil }

    let next = suggestion.cursor + prefix.utf16.count
    let edit = MarkdownSmartEdit(
      replacedRange: NSRange(location: suggestion.cursor, length: 0),
      replacement: prefix,
      selectedRange: NSRange(location: next, length: 0)
    )
    // A literal prefix can itself be an opening bracket. Do not pair it.
    coordinator.isApplyingAutomaticPairing = true
    defer { coordinator.isApplyingAutomaticPairing = false }
    view.breakUndoCoalescing()
    let request = MarkdownTextEditRequest(expectedText: suggestion.body, edit: edit)
    guard coordinator.handle(request, in: view)?.wasApplied == true else { return nil }
    view.breakUndoCoalescing()
    coordinator.flushPendingBindingWrites()
    guard documentID == suggestion.draftID, self.coordinator === coordinator,
      coordinator.bodyMarkdown.utf16.count == suggestion.body.utf16.count + prefix.utf16.count,
      view.selectedRange() == NSRange(location: coordinator.bodyUTF16Offset + next, length: 0)
    else { return nil }
    let result = MarkdownGhostSuggestion(
      draftID: suggestion.draftID, body: coordinator.bodyMarkdown, cursor: next,
      text: String(suggestion.text.dropFirst(prefix.count))
    )
    coordinator.updateGhostText(result.text, in: view)
    return result
  }
}
