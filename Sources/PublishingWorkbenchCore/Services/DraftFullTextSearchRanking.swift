import Foundation

extension DraftFullTextSearchService {
  struct SearchSource {
    let field: DraftFullTextSearchField
    let value: String
  }

  /// Save the original field and UTF-16 range. Only the final page needs
  /// composed-character expansion and the three display strings.
  struct SearchMatch {
    let draftIndex: Int
    let source: SearchSource
    let range: NSRange
    let score: Int
  }

  struct Ranking {
    let drafts: [ArticleDraft]
    let limit: Int
    private(set) var matches: [SearchMatch] = []

    init(drafts: [ArticleDraft], limit: Int) {
      self.drafts = drafts
      self.limit = limit
    }

    func precedes(_ lhs: SearchMatch, _ rhs: SearchMatch) -> Bool {
      if lhs.score != rhs.score { return lhs.score > rhs.score }
      if lhs.draftIndex != rhs.draftIndex {
        let leftDate = drafts[lhs.draftIndex].updatedAt
        let rightDate = drafts[rhs.draftIndex].updatedAt
        if leftDate != rightDate { return leftDate > rightDate }
        let order = drafts[lhs.draftIndex].title.localizedStandardCompare(
          drafts[rhs.draftIndex].title)
        if order != .orderedSame { return order == .orderedAscending }
        let leftID = drafts[lhs.draftIndex].id
        let rightID = drafts[rhs.draftIndex].id
        if leftID != rightID { return leftID.uuidString < rightID.uuidString }
      }
      if lhs.source.field != rhs.source.field {
        return lhs.source.field.rawValue < rhs.source.field.rawValue
      }
      if lhs.range.location != rhs.range.location { return lhs.range.location < rhs.range.location }
      // Keep input order for otherwise indistinguishable repeated drafts.
      return lhs.draftIndex < rhs.draftIndex
    }

    /// Keep the worst retained match at the root once the page fills. A
    /// sparse search need not build a heap or allocate its entire limit.
    mutating func insert(_ match: SearchMatch) {
      guard limit > 0 else { return }
      if matches.count < limit {
        matches.append(match)
        if matches.count == limit {
          for parent in (0..<(matches.count / 2)).reversed() { siftDown(from: parent) }
        }
      } else if precedes(match, matches[0]) {
        matches[0] = match
        siftDown(from: 0)
      }
    }

    func results<Result>(_ render: (SearchMatch) -> Result) -> [Result] {
      guard !Task.isCancelled else { return [] }
      var output: [Result] = []
      output.reserveCapacity(matches.count)
      for match in matches.sorted(by: precedes) {
        guard !Task.isCancelled else { return [] }
        output.append(render(match))
      }
      return Task.isCancelled ? [] : output
    }

    private mutating func siftDown(from start: Int) {
      var parent = start
      while parent < matches.count / 2 {
        var worst = parent * 2 + 1
        let right = worst + 1
        if right < matches.count, precedes(matches[worst], matches[right]) { worst = right }
        guard precedes(matches[parent], matches[worst]) else { return }
        matches.swapAt(parent, worst)
        parent = worst
      }
    }
  }
}
