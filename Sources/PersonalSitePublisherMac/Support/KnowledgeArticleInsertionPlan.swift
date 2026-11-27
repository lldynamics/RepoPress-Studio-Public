import Foundation

enum KnowledgeArticleInsertionStyle: String {
  case blockquote
  case footnote
}

/// A write target captured before RSS/knowledge work suspends. It prevents an
/// asynchronous import from following a later editor selection into a
/// different article.
struct RSSDraftInsertionTarget {
  let draftID: UUID
  let siteProfileID: UUID
  let bodyMarkdown: String
  let bodyRevision: UInt64
  let selectionRange: NSRange?
}

enum KnowledgeArticleInsertionPlan {
  static func make(
    fragment: String,
    body: String,
    range requestedRange: NSRange?
  ) -> (updatedBody: String, cursorLocation: Int) {
    let bodyNSString = body as NSString
    let range: NSRange
    if let requestedRange, requestedRange.location != NSNotFound {
      let location = min(max(0, requestedRange.location), bodyNSString.length)
      let length = min(max(0, requestedRange.length), bodyNSString.length - location)
      range = NSRange(location: location, length: length)
    } else {
      range = NSRange(location: bodyNSString.length, length: 0)
    }
    let before = bodyNSString.substring(with: NSRange(location: 0, length: range.location))
    let afterStart = range.location + range.length
    let after = bodyNSString.substring(
      with: NSRange(location: afterStart, length: bodyNSString.length - afterStart)
    )
    let nl = body.contains("\r\n") ? "\r\n" : "\n"
    let leadingSeparator = before.isEmpty || before.last?.isNewline == true ? "" : nl + nl
    let trailingSeparator = after.isEmpty || after.first?.isNewline == true ? "" : nl + nl
    let normalizedFragment = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
    let replacement = leadingSeparator + normalizedFragment + trailingSeparator
    return (
      bodyNSString.replacingCharacters(in: range, with: replacement),
      range.location
        + (leadingSeparator as NSString).length
        + (normalizedFragment as NSString).length
    )
  }

}
