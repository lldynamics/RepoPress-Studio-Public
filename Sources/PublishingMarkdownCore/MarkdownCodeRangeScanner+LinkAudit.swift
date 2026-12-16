import Foundation
import SwiftTreeSitter
import TreeSitterMarkdown

extension MarkdownCodeRangeScanner {
  private static let linkAuditQuery = try? Query(
    language: Language(tree_sitter_markdown()),
    data: Data(
      """
      [(fenced_code_block) (indented_code_block)] @code
      [(inline) (pipe_table_cell)] @inline
      """.utf8))

  /// Comments are not editable links. A comment marker in a code sample must
  /// not hide the rest of the article, even when the sample has no closing tag.
  public static func literalRangesForLinkAudit(in markdown: String) -> [NSRange] {
    let code = linkAuditCodeRanges(in: markdown)
    guard markdown.contains("<!--") else { return code }
    let source = markdown as NSString
    let ordered = code.sorted { $0.location < $1.location }
    var index = 0
    var start = 0
    var ranges = code
    func next(_ token: String) -> NSRange {
      source.range(
        of: token, options: .literal, range: NSRange(location: start, length: source.length - start)
      )
    }
    while start < source.length {
      let opening = next("<!--")
      guard opening.location != NSNotFound else { break }
      while index < ordered.count && NSMaxRange(ordered[index]) <= opening.location { index += 1 }
      if index < ordered.count, ordered[index].location <= opening.location {
        start = NSMaxRange(ordered[index])
        continue
      }
      start = NSMaxRange(opening)
      let closing = next("-->")
      start = closing.location == NSNotFound ? source.length : NSMaxRange(closing)
      ranges.append(NSRange(location: opening.location, length: start - opening.location))
    }
    return ranges
  }

  private static func linkAuditCodeRanges(in markdown: String) -> [NSRange] {
    let source = markdown as NSString
    func contains(_ marker: String) -> Bool {
      source.range(of: marker, options: .literal).location != NSNotFound
    }
    let hasBacktick = contains("`")
    let mayContainCodeBlock = ["~~~", "    ", "\t"].contains(where: contains)
    guard hasBacktick || mayContainCodeBlock else { return [] }

    // Single-line spans cannot cross paragraph, heading or list-item boundaries.
    // Tables, reference definitions, HTML and metadata have their own inline rules.
    if !mayContainCodeBlock, !["```", "|", "]:", "<", "---", "+++"].contains(where: contains) {
      let spans = inlineRanges(in: source, excluding: [])
      if spans.allSatisfy({
        source.rangeOfCharacter(from: .newlines, options: [], range: $0).location == NSNotFound
      }) {
        return spans
      }
    }

    let parser = Parser()
    guard source.length <= Int(UInt32.max) / 2, let query = linkAuditQuery,
      (try? parser.setLanguage(Language(tree_sitter_markdown()))) != nil,
      let tree = parser.parse(markdown)
    else { return scan(markdown).allRanges }

    var ranges: [NSRange] = []
    for match in query.execute(in: tree) {
      for capture in match.captures {
        if capture.nameComponents.first == "code" {
          ranges.append(capture.range)
        } else if hasBacktick {
          ranges.append(contentsOf: inlineRanges(in: source, excluding: [], within: capture.range))
        }
      }
    }
    return ranges
  }
}
