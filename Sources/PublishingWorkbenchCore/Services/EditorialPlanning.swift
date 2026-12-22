import Foundation
import PublishingDomainContracts

public enum EditorialPlanning {
  public static func series(
    for article: ArticleDraft, among drafts: [ArticleDraft],
    profile: SiteProfile
  ) -> [ArticleDraft] {
    guard let name = article.seriesName?.trimmingCharacters(in: .whitespacesAndNewlines),
      !name.isEmpty, ArticleLinkRecommendation.supports(article, in: profile)
    else { return [] }
    return drafts.filter {
      $0.seriesName?.trimmingCharacters(in: .whitespacesAndNewlines) == name
        && ArticleLinkRecommendation.supports($0, in: profile)
    }.sorted {
      ($0.seriesPosition ?? 1, $0.date, $0.id.uuidString)
        < ($1.seriesPosition ?? 1, $1.date, $1.id.uuidString)
    }
  }

  public static func directory(_ articles: [ArticleDraft], profile: SiteProfile) -> String {
    articles.compactMap { ArticleLinkRecommendation(target: $0, profile: profile) }
      .map { "1. " + $0.markdownLink }.joined(separator: "\n")
  }

  public static func progress(
    _ drafts: [ArticleDraft], today: Date = Date(),
    calendar: Calendar = .current
  ) -> (added: Int, streak: Int) {
    let start = calendar.startOfDay(for: today)
    let weekday = (calendar.component(.weekday, from: start) + 5) % 7
    let week = Set(
      (0...weekday).compactMap {
        calendar.date(byAdding: .day, value: -$0, to: start).map {
          WritingCalendarDate.dayKey(for: $0, timeZone: calendar.timeZone)
        }
      })
    var total = 0
    var days = Set<String>()
    for draft in drafts where draft.softwareGuideID == nil {
      for day in draft.writingActivity ?? [] where day.bodySaveCount > 0 {
        days.insert(day.dayKey)
        if week.contains(day.dayKey), let added = day.quantifiedTotals?.added {
          total = min(total, Int.max - added) + added
        }
      }
    }
    var streak = 0
    while let date = calendar.date(byAdding: .day, value: -streak, to: start),
      days.contains(WritingCalendarDate.dayKey(for: date, timeZone: calendar.timeZone))
    {
      streak += 1
    }
    return (total, streak)
  }
}
