import Foundation
import PublishingCoreSupport

/// The text actually supplied to a calculation can stay fixed across many
/// live editor revisions. Keep its copy-on-write value and exact spelling.
struct DraftMarkdownSnapshot: Equatable, Sendable {
  let id: UUID
  let markdown: String

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id && sameSource(lhs.markdown, rhs.markdown)
  }

  static func sameSource(_ lhs: String, _ rhs: String) -> Bool {
    MarkdownSourceEquality.matches(lhs, rhs)
  }
}
