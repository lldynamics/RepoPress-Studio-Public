import Foundation

extension MarkdownAdvancedEditingService {
  func deleteLineEdit(
    in source: NSString,
    selection: NSRange,
    affectedRange: NSRange
  ) -> MarkdownSmartEdit? {
    var rangeToDelete = affectedRange
    // If deleting the last line which has no trailing newline, consume preceding newline if available
    let stepBack = crlfAwareDeleteStepBack(in: source, range: rangeToDelete)
    if stepBack > 0 {
      rangeToDelete = NSRange(
        location: rangeToDelete.location - stepBack,
        length: rangeToDelete.length + stepBack
      )
    }
    let remainingLength = max(0, source.length - rangeToDelete.length)
    let newCursorLocation = min(rangeToDelete.location, remainingLength)
    return MarkdownSmartEdit(
      replacedRange: rangeToDelete,
      replacement: "",
      selectedRange: NSRange(location: newCursorLocation, length: 0)
    )
  }

  private func crlfAwareDeleteStepBack(in source: NSString, range: NSRange) -> Int {
    guard NSMaxRange(range) == source.length, range.location > 0 else { return 0 }
    if range.location >= 2,
      source.character(at: range.location - 2) == 13,
      source.character(at: range.location - 1) == 10
    {
      return 2
    }
    let prev = source.character(at: range.location - 1)
    return (prev == 10 || prev == 13) ? 1 : 0
  }
}
