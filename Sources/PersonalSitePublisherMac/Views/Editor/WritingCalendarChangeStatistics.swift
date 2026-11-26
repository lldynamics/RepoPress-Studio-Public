import PublishingDomainContracts
import SwiftUI

struct WritingCalendarChangeStatistics: View {
  @Environment(\.locale) private var locale
  let report: WritingCalendarMonth
  let onOpenDraft: (UUID) -> Void

  /// Known records form a subtotal. An unrepresentable total remains unknown.
  static func knownTotals(for changes: [WritingCalendarChange]) -> (added: Int, removed: Int)? {
    var totals = (added: 0, removed: 0)
    var hasKnownChange = false
    for change in changes {
      guard let added = change.addedWritingUnits, let removed = change.removedWritingUnits,
        added >= 0, removed >= 0
      else { continue }
      hasKnownChange = true
      let nextAdded = totals.added.addingReportingOverflow(added)
      let nextRemoved = totals.removed.addingReportingOverflow(removed)
      guard !nextAdded.overflow, !nextRemoved.overflow else { return nil }
      totals = (nextAdded.partialValue, nextRemoved.partialValue)
    }
    return hasKnownChange ? totals : nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let totals = Self.knownTotals(for: report.writingChanges) {
        Text(
          "有记录的增加：\(totals.added.formatted(.number.locale(locale))) 字/词；减少：\(totals.removed.formatted(.number.locale(locale))) 字/词"
        )
      } else {
        Text("增加：未知；减少：未知。")
      }
      LazyVStack(alignment: .leading, spacing: 8) {
        ForEach(report.writingChanges) { change in
          Button {
            onOpenDraft(change.article.id)
          } label: {
            HStack {
              Text(change.dayKey)
              Text(change.article.title.isEmpty ? String(localized: "未命名文章") : change.article.title)
              Spacer()
              if let added = change.addedWritingUnits, let removed = change.removedWritingUnits {
                Text(
                  "增加 \(added.formatted(.number.locale(locale))) · 减少 \(removed.formatted(.number.locale(locale)))"
                )
              } else {
                Text("增加与减少未知")
              }
            }
          }
        }
      }
    }
    .font(.workbenchBody)
    .help("按保存日统计已记录的增删；缺失记录显示未知，推送不重复计入。")
    .accessibilityIdentifier("writing-calendar-change-statistics")
  }
}
