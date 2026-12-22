import SwiftUI

struct ContentHealthPrimaryHeader: View {
  let snapshot: ContentHealthSnapshot
  let summary: ContentHealthSiteSummary
  let isRefreshing: Bool
  let showsFilters: Bool
  @Binding var contextFilter: ContentHealthContextFilter
  @Binding var severity: ContentHealthSeverityFilter
  @Binding var source: ContentHealthSourceFilter
  @Binding var aiFix: ContentHealthAIFixFilter
  @Binding var grouping: ContentHealthArticleGrouping
  @Binding var search: String
  let recheck: () -> Void
  let recheckExternalLinks: () -> Void
  @Environment(\.workbenchAccentColor) private var accentColor

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      HStack(alignment: .top, spacing: WorkbenchSpacing.card) {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          HStack(alignment: .firstTextBaseline, spacing: WorkbenchSpacing.control) {
            Text("站点检查")
              .font(.workbenchPageTitle)
            passedArticlesBadge
          }
          Text(
            String(
              localized:
                "上次扫描 \(snapshot.generatedAt.workbenchShortText) · \(snapshot.profileName) · \(snapshot.contentHealthSummaries.count) 篇文章"
            )
          )
          .font(.workbenchPageSubtitle)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
          if isRefreshing {
            Text("正在更新")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
        }
        Spacer(minLength: 0)
        recheckSplitControl
      }

      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: 132), spacing: WorkbenchSpacing.control)],
        spacing: WorkbenchSpacing.control
      ) {
        countCard("错误", value: summary.errorCount, section: .errors, filter: .errors)
        countCard("警告", value: summary.warningCount, section: .warnings, filter: .warnings)
        countCard(
          "优化建议", value: snapshot.optimizationCount, section: .optimizations,
          filter: .optimizations)
        countCard(
          "维护", value: summary.maintenanceCount, section: .maintenance, filter: .maintenance)
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel("内容健康摘要")

      if showsFilters {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: WorkbenchSpacing.control) {
            searchField
            filterControls
          }
          VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
            searchField
            ViewThatFits(in: .horizontal) {
              HStack(spacing: WorkbenchSpacing.control) { filterControls }
              VStack(alignment: .leading, spacing: WorkbenchSpacing.control) { filterControls }
            }
          }
        }
      }
    }
  }

  private var passedArticlesBadge: some View {
    HStack(spacing: WorkbenchSpacing.tight) {
      Text("无错误或警告").foregroundStyle(.workbenchSecondary)
      Text("\(summary.passingDraftCount) 篇")
        .monospacedDigit()
        .fontWeight(.semibold)
        .foregroundStyle(.primary)
    }
    .font(.workbenchMetadata)
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, 2)
    .background(
      WorkbenchTheme.secondaryText.opacity(WorkbenchOpacity.accentBackground),
      in: Capsule()
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("无错误或警告的文章")
    .accessibilityValue("\(summary.passingDraftCount) 篇")
    .accessibilityIdentifier("content-health-count-passed")
    .help(String(localized: "通过是当前站点没有错误或警告的文章统计，不能作为筛选条件。"))
  }

  private var recheckSplitControl: some View {
    let shape = RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
    return HStack(spacing: 0) {
      Button(action: recheck) {
        Label("重新检查", systemImage: "arrow.clockwise")
          .font(.workbenchButtonLabel)
          .padding(.horizontal, WorkbenchSpacing.control)
          .frame(minHeight: 28)
          .contentShape(Rectangle())
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .accessibilityIdentifier("content-health-recheck")

      Rectangle()
        .fill(Color(nsColor: .separatorColor).opacity(0.6))
        .frame(width: 1, height: 16)
        .accessibilityHidden(true)

      Menu {
        Button("强制重新核验外部链接", action: recheckExternalLinks)
      } label: {
        Image(systemName: "chevron.down")
          .font(.system(size: WorkbenchIconSize.indicator, weight: .semibold))
          .foregroundStyle(.workbenchSecondary)
          .frame(width: 24, height: 28)
          .contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .accessibilityLabel("重新检查选项")
      .accessibilityIdentifier("content-health-recheck-options")
    }
    .background(WorkbenchBackgroundStyle.control, in: shape)
    .overlay {
      shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1)
    }
    .clipShape(shape)
    .fixedSize()
    .disabled(isRefreshing)
  }

  private var hasActiveFilters: Bool {
    severity != .all || source != .all || aiFix != .all
      || !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || contextFilter != .overview
  }

  private func resetFilters() {
    search = ""
    severity = .all
    source = .all
    aiFix = .all
    contextFilter = .overview
  }

  private var searchField: some View {
    HStack(spacing: WorkbenchSpacing.icon) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)
      TextField("筛选问题或文章", text: $search)
        .textFieldStyle(.plain)
        .accessibilityLabel("筛选问题或文章")
        .accessibilityIdentifier("content-health-search")
      if !search.isEmpty {
        Button {
          search = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.workbenchSecondary)
            .padding(2)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help(String(localized: "清除搜索"))
        .accessibilityLabel(String(localized: "清除搜索"))
        .accessibilityIdentifier("content-health-search-clear")
      }
    }
    .padding(WorkbenchSpacing.control)
    .frame(minWidth: 120, maxWidth: .infinity)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
  }

  @ViewBuilder
  private var filterControls: some View {
    WorkbenchScaledMenuPicker(
      title: String(localized: "问题来源筛选"),
      selection: Binding(
        get: { source.rawValue },
        set: { rawValue in
          guard let value = ContentHealthSourceFilter(rawValue: rawValue) else { return }
          source = value
          contextFilter = .overview
          if value == .maintenance { severity = .all }
          if value == .site { aiFix = .all }
        }
      ),
      options: ContentHealthSourceFilter.allCases.map {
        .init(value: $0.rawValue, title: $0.title)
      },
      accessibilityIdentifier: "content-health-source-filter"
    )
    .fixedSize()

    if source != .site {
      Toggle(
        "可 AI 修复",
        isOn: Binding(
          get: { aiFix == .fixable },
          set: { enabled in
            aiFix = enabled ? .fixable : .all
            contextFilter = .overview
          })
      )
      .toggleStyle(.checkbox)
      .fixedSize()
      .accessibilityLabel("AI 修复能力筛选")
      .accessibilityIdentifier("content-health-ai-filter")
    }

    if source.includesArticles {
      WorkbenchScaledMenuPicker(
        title: String(localized: "文章分组方式"),
        selection: Binding(
          get: { grouping.rawValue },
          set: { rawValue in
            if let value = ContentHealthArticleGrouping(rawValue: rawValue) { grouping = value }
          }
        ),
        options: ContentHealthArticleGrouping.visibleCases.map { option in
          .init(
            value: option.rawValue,
            title: option == .actionQueue ? String(localized: "按问题分组") : option.title
          )
        },
        accessibilityIdentifier: "content-health-grouping"
      )
      .fixedSize()
    }

    if hasActiveFilters {
      Button(action: resetFilters) {
        Label("重置筛选", systemImage: "arrow.counterclockwise")
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .fixedSize()
      .help(String(localized: "清除搜索词并恢复全部问题筛选"))
      .accessibilityIdentifier("content-health-reset-filters")
    }
  }

  private func countCard(
    _ title: LocalizedStringKey, value: Int,
    section: ContentHealthIssueSection, filter: ContentHealthCountFilter
  ) -> some View {
    let isSelected = filter.isSelected(severity: severity, source: source)
    return Button {
      let next = filter.toggled(severity: severity, source: source)
      contextFilter = .overview
      source = next.source
      severity = next.severity
      aiFix = .all
    } label: {
      metric(
        title, value: value, systemImage: section.systemImage, color: section.color,
        isSelected: isSelected)
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.card))
    .accessibilityLabel(title)
    .accessibilityValue(
      isSelected ? String(localized: "\(value) 项，已筛选") : String(localized: "\(value) 项，未筛选")
    )
    .accessibilityHint("点击切换筛选，再次点击取消")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("content-health-count-\(filter.rawValue)")
  }

  private func metric(
    _ title: LocalizedStringKey, value: Int, systemImage: String, color: Color, isSelected: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      Label(title, systemImage: systemImage)
        .font(.workbenchMetadata)
        .foregroundStyle(color)
        .lineLimit(1)
      Text("\(value) 项")
        .font(.workbenchMetricValue)
        .monospacedDigit()
        .foregroundStyle(.primary)
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      isSelected
        ? AnyShapeStyle(accentColor.opacity(WorkbenchOpacity.selectionBackground))
        : WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .strokeBorder(
          isSelected ? accentColor : Color.primary.opacity(WorkbenchOpacity.noticeBackground),
          lineWidth: 1)
    }
  }
}

extension ContentHealthIssueSection {
  var color: Color {
    switch self {
    case .errors: WorkbenchTheme.risk
    case .warnings: WorkbenchTheme.warning
    case .optimizations: WorkbenchTheme.info
    case .maintenance: WorkbenchTheme.progress
    }
  }
}
