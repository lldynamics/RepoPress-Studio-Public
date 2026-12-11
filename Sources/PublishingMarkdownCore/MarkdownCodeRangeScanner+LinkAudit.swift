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

  /// Returns absolute UTF-16 ranges for code examples excluded from link audits.
  public static func literalRangesForLinkAudit(in markdown: String) -> [NSRange] {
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
