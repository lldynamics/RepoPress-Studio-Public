import PublishingDomainContracts
import SwiftUI

struct WritingCalendarView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.locale) private var locale
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  var weeklyAdded: Int = 0
  var writingStreak: Int = 0
  var weekGoal = 0
  var saveGoal: (Int) -> Bool = { _ in false }
  @State private var goalSaveFailed = false
  let scopeTitle: String
  let loadMonth: @MainActor (Date, Date, Date, TimeZone) async -> WritingCalendarMonth
  let onOpenDraft: (UUID) -> Void
  @State private var month = Date()
  @State private var rangeStart = WritingCalendarDate.defaultStartDate()
  @State private var rangeEnd = Date()
  @State private var report: WritingCalendarMonth?
  @State private var selectedDayKey: String?
  @State private var refreshID = UUID()

  private var calendar: Calendar {
    var value = Calendar(identifier: .gregorian)
    value.locale = locale
    return value
  }

  private var queryID: String {
    [monthKey(month), key(rangeStart), key(rangeEnd), refreshID.uuidString].joined(separator: ":")
  }

  private var selectedDay: WritingCalendarDay? {
    report?.days.first { $0.dayKey == selectedDayKey }
  }

  private var todayKey: String {
    key(Date())
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text("写作日历").font(.workbenchSectionTitle)
          Text(scopeTitle).font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
        }
        Spacer()
        Button("刷新") { refreshID = UUID() }
          .accessibilityIdentifier("writing-calendar-refresh")
        Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
      }.padding()
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
            HStack {
              Text("本周已记录新增 \(weeklyAdded) 字/词 · 连续保存 \(writingStreak) 天")
              Spacer()
              Stepper(
                "周目标 \(weekGoal)",
                value: Binding(get: { weekGoal }, set: { goalSaveFailed = !saveGoal($0) }),
                in: 0...1_000_000, step: 500)
            }
            if goalSaveFailed {
              Text("未能保存写作偏好，请检查工作区状态。")
                .font(.workbenchSupporting).foregroundStyle(WorkbenchTheme.warning)
            }
            if weekGoal > 0 {
              ProgressView(value: Double(min(weeklyAdded, weekGoal)), total: Double(weekGoal))
                .accessibilityLabel("本周写作进度")
            }
            Text("按本机时间从周一计算，仅统计有记录的新增量。目标为零时关闭进度条。")
              .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
          }
          dateFilter
          monthNavigation
          Text("发布数按文章日期；绿 + / 红 − 按保存日统计增删（字/词）。没有记录不表示没写。")
            .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
          if key(rangeStart) > key(rangeEnd) {
            Text("开始日期不能晚于结束日期。")
          } else if let report {
            calendarGrid(report)
            WritingCalendarDayDetail(day: selectedDay, onOpenDraft: onOpenDraft)
            rangeResults(report)
            DisclosureGroup("字数变化（独立统计）") {
              WritingCalendarChangeStatistics(report: report, onOpenDraft: onOpenDraft)
            }
            evidenceNotes(report)
          } else {
            ProgressView().frame(maxWidth: .infinity)
          }
        }.padding()
      }
    }
    .frame(minWidth: 700, idealWidth: 860, minHeight: 600, idealHeight: 780)
    .onExitCommand { dismiss() }
    .task(id: queryID) { await refresh() }
    .accessibilityIdentifier("writing-calendar")
  }

  private var dateFilter: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.control) {
        DatePicker("开始日期", selection: $rangeStart, displayedComponents: .date)
          .accessibilityIdentifier("writing-calendar-range-start")
        DatePicker("结束日期", selection: $rangeEnd, displayedComponents: .date)
          .accessibilityIdentifier("writing-calendar-range-end")
        Spacer(minLength: 0)
        Button("按本月筛选") { filterMonth(month) }
        Button("近 30 天") { applyRecentDaysRange(30) }
          .accessibilityIdentifier("writing-calendar-preset-30d")
        Button("近 90 天") { applyRecentDaysRange(90) }
          .accessibilityIdentifier("writing-calendar-preset-90d")
        Button("今年") { applyCurrentYearRange() }
          .accessibilityIdentifier("writing-calendar-preset-year")
      }
    }
  }

  private var monthNavigation: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Button {
        moveMonth(-1)
      } label: {
        Image(systemName: "chevron.left")
      }
      .accessibilityLabel("上个月")
      Text(month.formatted(.dateTime.year().month(.wide).locale(locale)))
        .font(.workbenchBody.weight(.semibold))
        .frame(maxWidth: .infinity)
      Button("回到今天") {
        jumpToToday()
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .accessibilityIdentifier("writing-calendar-jump-today")
      Button {
        moveMonth(1)
      } label: {
        Image(systemName: "chevron.right")
      }
      .accessibilityLabel("下个月")
    }
  }

  func calendarGrid(_ report: WritingCalendarMonth) -> some View {
    let weekdays = calendar.veryShortStandaloneWeekdaySymbols
    let leading =
      (calendar.component(.weekday, from: report.monthStart) - calendar.firstWeekday + 7) % 7
    return LazyVGrid(
      columns: Array(repeating: GridItem(.flexible(), alignment: .top), count: 7), spacing: 8
    ) {
      ForEach(0..<7, id: \.self) { offset in
        Text(weekdays[(calendar.firstWeekday - 1 + offset) % 7])
          .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
      }
      ForEach(0..<leading, id: \.self) { _ in Color.clear.frame(height: 1) }
      ForEach(report.days) { day in
        let presentation = WritingCalendarDayCellPresentation(day: day, locale: locale)
        Button {
          selectedDayKey = day.dayKey
        } label: {
          VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: WorkbenchSpacing.tight) {
              Text(day.date.formatted(.dateTime.day().locale(locale)))
                .font(.workbenchBody.weight(.semibold))
              if day.dayKey == todayKey {
                Text("今天")
                  .font(.workbenchMetadata.weight(.semibold))
                  .foregroundStyle(workbenchAccentColor)
              }
            }
            if let publicationText = presentation.publicationText {
              Text(publicationText).font(.workbenchSupporting)
            }
            if presentation.addedText != nil || presentation.removedText != nil {
              ViewThatFits(in: .horizontal) {
                editingCounts(presentation, style: .full)
                editingCounts(presentation, style: .compact)
                editingCounts(presentation, style: .scientific)
              }
              .help(presentation.accessibilityValue)
            }
          }
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
          .padding(.horizontal, WorkbenchSpacing.tight)
          .padding(.vertical, WorkbenchSpacing.tight * 2)
          .background(
            (presentation.intensityLevel > 0
              ? workbenchAccentColor : WorkbenchTheme.secondaryText)
              .opacity(presentation.backgroundOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
          )
          .overlay {
            RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
              .strokeBorder(
                day.dayKey == selectedDayKey ? workbenchAccentColor : Color.clear,
                lineWidth: 2
              )
          }
          .opacity(day.isInRange ? 1 : 0.4)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.card))
        .disabled(!day.isInRange)
        .accessibilityLabel(day.date.formatted(date: .complete, time: .omitted))
        .accessibilityValue(presentation.accessibilityValue)
        .accessibilityAddTraits(day.dayKey == selectedDayKey ? .isSelected : [])
        .accessibilityIdentifier("writing-calendar-day-\(day.dayKey)")
      }
    }
  }

  private func editingCounts(
    _ presentation: WritingCalendarDayCellPresentation,
    style: WritingCalendarDayCellPresentation.EditingNumberStyle
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      if let added = presentation.addedText(style: style) {
        Text(added).foregroundStyle(WorkbenchTheme.success)
      }
      if let removed = presentation.removedText(style: style) {
        Text(removed).foregroundStyle(WorkbenchTheme.risk)
      }
    }
    .font(.workbenchSupporting.monospacedDigit())
    .lineLimit(1)
    .fixedSize(horizontal: true, vertical: false)
  }

  private func rangeResults(_ report: WritingCalendarMonth) -> some View {
    let articleTotalText = report.rangeArticles.count.formatted(.number.locale(locale))
    return VStack(alignment: .leading, spacing: 8) {
      Text("发布日期范围内的文章").font(.workbenchSectionTitle)
      Text("\(articleTotalText) 篇")
      LazyVStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        ForEach(report.rangeArticles) { article in
          Button {
            onOpenDraft(article.id)
          } label: {
            HStack(spacing: WorkbenchSpacing.control) {
              Text(article.publicationDate.formatted(date: .abbreviated, time: .omitted))
                .font(.workbenchMetadata.monospacedDigit())
                .foregroundStyle(.workbenchSecondary)
              Text(article.title.isEmpty ? String(localized: "未命名文章") : article.title)
                .font(.workbenchBody.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
              Spacer()
              Text("\(article.currentWritingUnits.formatted(.number.locale(locale))) 字/词")
                .font(.workbenchMetadata.monospacedDigit())
                .foregroundStyle(.workbenchSecondary)
              Image(systemName: "chevron.right")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
                .accessibilityHidden(true)
            }
            .padding(.horizontal, WorkbenchSpacing.card)
            .padding(.vertical, WorkbenchSpacing.control)
            .background(
              WorkbenchBackgroundStyle.control,
              in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
            )
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        }
      }
    }.font(.workbenchBody)
  }

  private func evidenceNotes(_ report: WritingCalendarMonth) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("按发布日期归档；文章字数显示当前保存总数，编辑增删另计。")
        .help("不使用修改或提交时间归档；当前总字数不是当日新增，发布日期不证明网站已上线。")
        .accessibilityHint("不使用修改或提交时间归档；当前总字数不是当日新增，发布日期不证明网站已上线。")
      if report.undatedArticleCount > 0 {
        let missingDateText = report.undatedArticleCount.formatted(.number.locale(locale))
        Text("\(missingDateText) 篇文章的日期缺少可信来源，未归入日期格。")
      }
    }.font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
  }

  private func key(_ date: Date) -> String {
    WritingCalendarDate.dayKey(for: date, timeZone: calendar.timeZone)
  }

  private func monthKey(_ date: Date) -> String { String(key(date).prefix(7)) }

  private func filterMonth(_ date: Date) {
    guard let interval = calendar.dateInterval(of: .month, for: date) else { return }
    rangeStart = interval.start
    rangeEnd = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.start
  }

  private func moveMonth(_ amount: Int) {
    let start = calendar.dateInterval(of: .month, for: month)?.start ?? month
    month = calendar.date(byAdding: .month, value: amount, to: start) ?? start
    filterMonth(month)
  }

  private func jumpToToday() {
    let now = Date()
    month = now
    filterMonth(now)
    selectedDayKey = key(now)
  }

  private func applyRecentDaysRange(_ days: Int) {
    let now = Date()
    month = now
    rangeEnd = now
    rangeStart = calendar.date(byAdding: .day, value: -max(days - 1, 0), to: now) ?? now
  }

  private func applyCurrentYearRange() {
    let now = Date()
    month = now
    let yearStart = calendar.dateInterval(of: .year, for: now)?.start ?? now
    rangeStart = yearStart
    rangeEnd = now
  }

  private func refresh() async {
    report = nil
    guard key(rangeStart) <= key(rangeEnd) else { return }
    let result = await loadMonth(month, rangeStart, rangeEnd, calendar.timeZone)
    guard !Task.isCancelled else { return }
    report = result
    if !result.days.contains(where: { $0.dayKey == selectedDayKey && $0.isInRange }) {
      selectedDayKey = result.days.last(where: \.isInRange)?.dayKey
    }
  }
}
