import Foundation
import PublishingMarkdownCore

/// Two snapshots cannot distinguish an accidental omission from an intentional
/// deletion. Suggest insertions for review only, never replacements or removals.
enum DraftVersionMergeSuggestion {
  static func rowIDs(
    in rows: [DraftVersionAlignedRow], previous: String, current: String
  ) -> Set<Int> {
    guard rows.contains(where: { $0.previous != nil && $0.current == nil }) else { return [] }
    var left = Context(body: previous)
    var right = Context(body: current)
    for row in rows {
      if let line = row.previous { left.record(line.text, rowID: row.id) }
      if let line = row.current { right.record(line.text, rowID: row.id) }
    }

    var suggested = Set<Int>()
    var gapStart: Int?
    for (index, row) in rows.enumerated() {
      guard let old = row.previous, let live = row.current,
        old.kind == .unchanged, live.kind == .unchanged
      else { continue }
      let key = normalized(old.text)
      if key.isEmpty { continue }
      // Stop at the nearest unchanged text on each side. An ambiguous or
      // protected line cannot be skipped to reach a more convenient anchor.
      guard left.occurrences[key] == 1, right.occurrences[key] == 1,
        old.text.utf8.elementsEqual(live.text.utf8),
        !left.protectedRows.contains(row.id), !right.protectedRows.contains(row.id)
      else {
        gapStart = nil
        continue
      }
      if let gapStart, gapStart < index {
        let gap = rows[gapStart..<index]
        if qualifies(gap, left: left, right: right) {
          for line in gap where line.current == nil { suggested.insert(line.id) }
        }
      }
      gapStart = index + 1
    }
    return suggested
  }

  /// Keep paragraph separators with their missing lines. A nearby rewrite,
  /// moved line or duplicate disqualifies the entire gap, including blank rows.
  private static func qualifies(
    _ gap: ArraySlice<DraftVersionAlignedRow>, left: Context, right: Context
  ) -> Bool {
    var hasProse = false
    for row in gap {
      guard let old = row.previous, !left.protectedRows.contains(row.id),
        !right.protectedRows.contains(row.id)
      else { return false }
      let key = normalized(old.text)
      if !row.hasChanges && key.isEmpty { continue }
      guard old.kind == .removed, row.current == nil else { return false }
      guard let first = key.first else { continue }
      guard left.occurrences[key] == 1, right.occurrences[key] == nil,
        !"#>+-*~`![]<|={}".contains(first), !key.contains("|"),
        !key.contains("![")
      else { return false }
      hasProse = true
    }
    return hasProse
  }

  private static func normalized(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  private struct Context {
    private(set) var occurrences: [String: Int] = [:]
    private(set) var protectedRows = Set<Int>()
    private let code: [NSRange]
    private var codeIndex = 0
    private var offset = 0
    private var inComment = false

    init(body: String) {
      code =
        body.utf8.contains(96) || body.utf8.contains(126)
        ? MarkdownCodeRangeScanner.scan(body).allRanges : []
    }

    mutating func record(_ text: String, rowID: Int) {
      let key = normalized(text)
      if !key.isEmpty { occurrences[key, default: 0] += 1 }
      let end = offset + text.utf16.count
      defer { offset = end + 1 }
      while codeIndex < code.count && NSMaxRange(code[codeIndex]) <= offset { codeIndex += 1 }
      if codeIndex < code.count && code[codeIndex].location < end {
        protectedRows.insert(rowID)
        if code[codeIndex].location <= offset && NSMaxRange(code[codeIndex]) >= end { return }
      }
      if inComment || text.contains("<!--") {
        inComment = !text.contains("-->")
        protectedRows.insert(rowID)
      }
      if text.hasPrefix("    ") || text.hasPrefix("\t") { protectedRows.insert(rowID) }
    }
  }
}
