import Foundation

package enum RSSArticleDateRange: String, CaseIterable, Identifiable, Sendable {
  case all, today, lastSevenDays, lastThirtyDays

  package var id: String { rawValue }

  fileprivate func includes(_ date: Date, now: Date, calendar: Calendar) -> Bool {
    switch self {
    case .all:
      return true
    case .today:
      return calendar.isDate(date, inSameDayAs: now)
    case .lastSevenDays:
      let start = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) ?? now
      return date >= start && date <= now
    case .lastThirtyDays:
      let start =
        calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now)) ?? now
      return date >= start && date <= now
    }
  }
}

extension RSSArticleHeader {
  package func matches(
    author: String?, tag: String?, dateRange: RSSArticleDateRange, now: Date, calendar: Calendar
  ) -> Bool {
    if let author, self.author?.localizedCaseInsensitiveCompare(author) != .orderedSame {
      return false
    }
    if let tag, !tags.contains(where: { $0.localizedCaseInsensitiveCompare(tag) == .orderedSame }) {
      return false
    }
    return dateRange.includes(publishedAt ?? fetchedAt, now: now, calendar: calendar)
  }
}
