import Foundation
import PublishingDomainContracts
import PublishingMarkdownCore

/// Publication-date archive with independent saved-body observations per civil
/// day. Editing activity never moves an archived article. No files or Git reads.
public struct WritingCalendarService: Sendable {
  public init() {}

  public func publicationDate(for draft: ArticleDraft, profile: SiteProfile) -> Date? {
    guard draft.date.timeIntervalSinceReferenceDate.isFinite,
      LocalContentImportService().hasCalendarArticleDateEvidence(draft, profile: profile)
    else { return nil }
    return draft.date
  }

  public func report(
    month: Date, drafts: [ArticleDraft], profile: SiteProfile, scope: ArticleDraftScope,
    rangeStart: Date? = nil, rangeEnd: Date? = nil,
    maskedDraftIDs: Set<UUID> = [], timeZone: TimeZone = .current
  ) -> WritingCalendarMonth {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let start =
      calendar.dateInterval(of: .month, for: month)?.start ?? calendar.startOfDay(for: Date())
    let startKey =
      rangeStart.map { WritingCalendarDate.dayKey(for: $0, timeZone: timeZone) } ?? "0001-01-01"
    let endKey =
      rangeEnd.map { WritingCalendarDate.dayKey(for: $0, timeZone: timeZone) } ?? "9999-12-31"
    let range = calendar.range(of: .day, in: .month, for: start) ?? 1..<1
    var days = range.compactMap { number -> WritingCalendarDay? in
      guard let date = calendar.date(byAdding: .day, value: number - 1, to: start) else {
        return nil
      }
      let key = WritingCalendarDate.dayKey(for: date, timeZone: timeZone)
      return WritingCalendarDay(
        dayKey: key, date: date, isInRange: key >= startKey && key <= endKey)
    }
    let indices = Dictionary(
      uniqueKeysWithValues: days.enumerated().map { ($0.element.dayKey, $0.offset) })
    var seen = Set<UUID>()
    var articles: [WritingCalendarArticle] = []
    var changes: [WritingCalendarChange] = []
    var undated = 0
    for draft in drafts
    where draft.scope == scope && draft.softwareGuideID == nil && !maskedDraftIDs.contains(draft.id)
    {
      guard seen.insert(draft.id).inserted else { continue }
      // Day cells describe saves in the current scope, even for articles
      // outside the publication range or without a trusted publication date.
      for activity in draft.writingActivity ?? [] where activity.bodySaveCount > 0 {
        guard let index = indices[activity.dayKey], days[index].isInRange else { continue }
        guard let totals = activity.quantifiedTotals else {
          days[index].hasUnquantifiedEditingActivity = true
          continue
        }
        let addedTotal = (days[index].observedAddedWritingUnits ?? 0)
          .addingReportingOverflow(totals.added)
        let removedTotal = (days[index].observedRemovedWritingUnits ?? 0)
          .addingReportingOverflow(totals.removed)
        guard !addedTotal.overflow, !removedTotal.overflow else {
          days[index].hasUnquantifiedEditingActivity = true
          continue
        }
        days[index].observedAddedWritingUnits = addedTotal.partialValue
        days[index].observedRemovedWritingUnits = removedTotal.partialValue
      }
      guard let publicationDate = publicationDate(for: draft, profile: profile)
      else {
        undated += 1
        continue
      }
      let key = WritingCalendarDate.dayKey(for: publicationDate, timeZone: timeZone)
      guard key >= startKey && key <= endKey else { continue }
      let count =
        draft.wordCountNeedsRefresh
        ? MarkdownWritingStatisticsService.statistics(in: draft.bodyMarkdown).writingUnitCount
        : draft.wordCount
      let article = WritingCalendarArticle(
        id: draft.id, title: draft.title, currentWritingUnits: count, publicationDate: draft.date)
      articles.append(article)
      if let index = indices[key] { days[index].archivedArticles.append(article) }
      // These observations describe the selected articles. Their save dates do
      // not participate in publication-date grouping or range membership.
      changes += (draft.writingActivity ?? []).filter { $0.bodySaveCount > 0 }
        .map { WritingCalendarChange(article: article, activity: $0) }
    }
    articles.sort {
      $0.publicationDate == $1.publicationDate
        ? $0.id.uuidString < $1.id.uuidString : $0.publicationDate < $1.publicationDate
    }
    for index in days.indices {
      days[index].archivedArticles.sort { $0.id.uuidString < $1.id.uuidString }
    }
    changes.sort { $0.dayKey == $1.dayKey ? $0.id < $1.id : $0.dayKey < $1.dayKey }
    return WritingCalendarMonth(
      monthStart: start, days: days, undatedArticleCount: undated,
      rangeArticles: articles, writingChanges: changes)
  }
}

extension LocalContentImportService {
  /// A legacy import may have used file mtime as its article date. Only accept
  /// an actual source date or dated path; never promote that fallback to evidence.
  func hasCalendarArticleDateEvidence(_ draft: ArticleDraft, profile: SiteProfile) -> Bool {
    if let trusted = draft.articleDateIsTrusted { return trusted }
    if let source = draft.importedFrontMatter {
      let values = ArticleFrontMatterPreservation.values(from: source, profile: profile)
      let value =
        values["date"]?.first ?? values["published"]?.first
        ?? values["publishdate"]?.first ?? values["created"]?.first
      if parsedDate(value, profile: profile) != nil { return true }
    }
    return draft.repositoryPath.flatMap(dateFromPath) != nil
  }
}
