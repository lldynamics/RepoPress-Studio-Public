import Foundation
import PublishingDomainContracts
import PublishingMarkdownCore

extension ArticleDraft {
  /// A local editor update owns the save observation and explicit date edits.
  mutating func recordLocalUpdate(replacing previous: ArticleDraft) {
    recordLocalBodySave(replacing: previous)
    articleDateIsTrusted = date == previous.date ? previous.articleDateIsTrusted : true
  }

  /// Always inherit the live draft's ledger: editor values and restored versions
  /// may hold an older copy. Metadata-only updates cannot erase newer observations.
  mutating func recordLocalBodySave(
    replacing previous: ArticleDraft,
    at date: Date = Date(),
    timeZone: TimeZone = .current
  ) {
    writingActivity = previous.writingActivity
    if let carried = previous.workspaceExchangeMetadata?.editingActivity {
      if workspaceExchangeMetadata == nil {
        workspaceExchangeMetadata = previous.workspaceExchangeMetadata
      }
      workspaceExchangeMetadata?.editingActivity = carried
    }
    if isPrivate || previous.isPrivate {
      if workspaceExchangeMetadata == nil { workspaceExchangeMetadata = .init() }
      if workspaceExchangeMetadata?.editingActivity == nil {
        workspaceExchangeMetadata?.editingActivity = .init()
      }
      workspaceExchangeMetadata?.editingActivity?.privateHistory = true
    }
    guard !DraftMarkdownSnapshot.sameSource(bodyMarkdown, previous.bodyMarkdown),
      date.timeIntervalSinceReferenceDate.isFinite
    else { return }
    let change = MarkdownWritingStatisticsService.savedBodyChange(
      from: previous.bodyMarkdown, to: bodyMarkdown)
    _ = storeWordCount(change.currentWritingUnits, for: bodyMarkdown)
    let dayKey = WritingCalendarDate.dayKey(for: date, timeZone: timeZone)
    var days = writingActivity ?? []
    if let index = days.firstIndex(where: { $0.dayKey == dayKey }) {
      let previousDay = days[index]
      let net = previousDay.netWritingUnits.addingReportingOverflow(change.netWritingUnits)
      let saves = previousDay.bodySaveCount.addingReportingOverflow(1)
      // Preserve the last representable stored counters for older readers.
      // Gross nil below prevents either counter being presented as exact.
      if !net.overflow { days[index].netWritingUnits = net.partialValue }
      if previousDay.bodySaveCount <= 0 {
        days[index].bodySaveCount = 1
      } else if !saves.overflow {
        days[index].bodySaveCount = saves.partialValue
      }
      if previousDay.bodySaveCount > 0, !net.overflow, !saves.overflow,
        let totals = previousDay.quantifiedTotals,
        let nextAdded = change.addedWritingUnits, let nextRemoved = change.removedWritingUnits
      {
        let added = totals.added.addingReportingOverflow(nextAdded)
        let removed = totals.removed.addingReportingOverflow(nextRemoved)
        if !added.overflow, !removed.overflow {
          days[index].addedWritingUnits = added.partialValue
          days[index].removedWritingUnits = removed.partialValue
        } else {
          days[index].addedWritingUnits = nil
          days[index].removedWritingUnits = nil
        }
      } else {
        days[index].addedWritingUnits = nil
        days[index].removedWritingUnits = nil
      }
    } else {
      days.append(
        DraftWritingActivityDay(
          dayKey: dayKey, netWritingUnits: change.netWritingUnits, bodySaveCount: 1,
          addedWritingUnits: change.addedWritingUnits,
          removedWritingUnits: change.removedWritingUnits))
    }
    writingActivity = days.sorted { $0.dayKey < $1.dayKey }
  }
}
