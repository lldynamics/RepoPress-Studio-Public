import Foundation
import PublishingDomainContracts
import PublishingMarkdownCore

/// Computes the 52-week local Yin-Yang Dual-Ledger Heatmap combining public site
/// entries (`content/`) and local-only private entries (`private/`).
public struct JinfangDualLedgerHeatmapService: Sendable {
  private struct DayAccumulator {
    var pubCount = 0
    var pubUnits = 0
    var privCount = 0
    var privUnits = 0
  }

  public init() {}

  public func report(
    drafts: [ArticleDraft],
    profile: SiteProfile,
    referenceDate: Date? = nil,
    timeZone: TimeZone = .current
  ) -> JinfangDualLedgerHeatmapReport {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let calendarService = WritingCalendarService()

    var byDay: [String: DayAccumulator] = [:]
    var latestDate: Date?
    var seen = Set<UUID>()

    for draft in drafts
    where !draft.isGeneralDraft && draft.softwareGuideID == nil
      && draft.belongs(toSiteProfileID: profile.id)
    {
      guard seen.insert(draft.id).inserted else { continue }
      let effectiveDate =
        calendarService.publicationDate(for: draft, profile: profile)
        ?? (draft.isPrivate ? draft.date : nil)
      guard let effectiveDate, effectiveDate.timeIntervalSinceReferenceDate.isFinite else {
        continue
      }
      if let currentLatest = latestDate {
        if effectiveDate > currentLatest { latestDate = effectiveDate }
      } else {
        latestDate = effectiveDate
      }
      let key = WritingCalendarDate.dayKey(for: effectiveDate, timeZone: timeZone)
      let units =
        draft.wordCountNeedsRefresh
        ? MarkdownWritingStatisticsService.statistics(in: draft.bodyMarkdown).writingUnitCount
        : draft.wordCount

      var acc = byDay[key] ?? DayAccumulator()
      if draft.isPrivate {
        acc.privCount += 1
        acc.privUnits += max(0, units)
      } else {
        acc.pubCount += 1
        acc.pubUnits += max(0, units)
      }
      byDay[key] = acc
    }

    let anchor = calendar.startOfDay(for: referenceDate ?? latestDate ?? Date())
    let weekday = calendar.component(.weekday, from: anchor)  // 1=Sun ... 7=Sat
    let daysSinceMonday = (weekday + 5) % 7
    let lastMonday =
      calendar.date(byAdding: .day, value: -daysSinceMonday, to: anchor) ?? anchor
    let startMonday =
      calendar.date(byAdding: .day, value: -(51 * 7), to: lastMonday) ?? lastMonday
    let anchorKey = WritingCalendarDate.dayKey(for: anchor, timeZone: timeZone)

    var cells: [JinfangDualLedgerDayCell] = []
    cells.reserveCapacity(52 * 7)

    var publicDays = 0
    var privateDays = 0
    var overlapDays = 0
    var publicArticleCount = 0
    var privateArticleCount = 0
    var publicWritingUnits = 0
    var privateWritingUnits = 0

    for offset in 0..<(52 * 7) {
      guard let date = calendar.date(byAdding: .day, value: offset, to: startMonday) else {
        continue
      }
      let key = WritingCalendarDate.dayKey(for: date, timeZone: timeZone)
      if key > anchorKey { break }
      let acc = byDay[key] ?? DayAccumulator()
      let hasPub = acc.pubCount > 0
      let hasPriv = acc.privCount > 0

      if hasPub {
        publicDays += 1
        publicArticleCount += acc.pubCount
        publicWritingUnits += acc.pubUnits
      }
      if hasPriv {
        privateDays += 1
        privateArticleCount += acc.privCount
        privateWritingUnits += acc.privUnits
      }
      if hasPub && hasPriv {
        overlapDays += 1
      }

      let ledger: JinfangDualLedgerKind
      if hasPub && hasPriv {
        ledger = .dualOverlap
      } else if hasPub {
        ledger = .publicOnly
      } else if hasPriv {
        ledger = .privateOnly
      } else {
        ledger = .none
      }

      cells.append(
        JinfangDualLedgerDayCell(
          dayKey: key,
          ledger: ledger,
          publicArticleCount: acc.pubCount,
          publicWritingUnits: acc.pubUnits,
          privateArticleCount: acc.privCount,
          privateWritingUnits: acc.privUnits
        )
      )
    }

    return JinfangDualLedgerHeatmapReport(
      cells: cells,
      publicDays: publicDays,
      privateDays: privateDays,
      overlapDays: overlapDays,
      publicArticleCount: publicArticleCount,
      privateArticleCount: privateArticleCount,
      publicWritingUnits: publicWritingUnits,
      privateWritingUnits: privateWritingUnits
    )
  }
}
