import Foundation

/// Reminder data never starts a publication or changes the public article date.
public struct ArticlePublishReminderPlan: Equatable, Sendable {
  public static let identifierPrefix = "repopress.publish-reminder."
  public let draftID: UUID
  public let title: String
  public let date: Date
  public let isReview: Bool

  public init(draftID: UUID, title: String, date: Date, isReview: Bool = false) {
    self.isReview = isReview
    self.draftID = draftID
    self.title = title
    self.date = date
  }

  public var identifier: String {
    Self.identifierPrefix + (isReview ? "review." : "") + draftID.uuidString
  }

  public static func plans(for drafts: [ArticleDraft], now: Date) -> [Self] {
    drafts.flatMap { draft -> [Self] in
      var plans: [Self] = []
      if let date = draft.publishReminderAt, date > now, date.timeIntervalSince1970.isFinite {
        plans.append(Self(draftID: draft.id, title: draft.title, date: date))
      }
      if let review = draft.reviewDueAt, review > now, review.timeIntervalSince1970.isFinite {
        plans.append(
          Self(
            draftID: draft.id, title: draft.isPrivate ? "" : draft.title,
            date: review, isReview: true))
      }
      return plans
    }
  }
}
