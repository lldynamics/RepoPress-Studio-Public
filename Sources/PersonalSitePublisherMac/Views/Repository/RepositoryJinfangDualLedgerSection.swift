import PublishingDomainContracts
import PublishingWorkbenchCore
import SwiftUI

struct JinfangDualLedgerPresentation: Equatable {
  static let cellSize: CGFloat = 9
  static let cellGap: CGFloat = 2.5
  static let cellCornerRadius: CGFloat = 2
  static let rowCount = 7

  static func columnCount(for cellCount: Int) -> Int {
    guard cellCount > 0 else { return 52 }
    return max(1, (cellCount + rowCount - 1) / rowCount)
  }

  static func intensityLevel(articleCount: Int, writingUnits: Int) -> Int {
    if articleCount >= 2 || writingUnits >= 1_800 { return 4 }
    if writingUnits >= 900 { return 3 }
    if writingUnits >= 300 { return 2 }
    return articleCount > 0 ? 1 : 0
  }

  static func cellIndex(at location: CGPoint, cellCount: Int) -> Int? {
    guard cellCount > 0, location.x >= 0, location.y >= 0 else { return nil }
    let step = cellSize + cellGap
    let col = Int(location.x / step)
    let row = Int(location.y / step)
    guard row >= 0, row < rowCount, col >= 0 else { return nil }
    let localX = location.x - CGFloat(col) * step
    let localY = location.y - CGFloat(row) * step
    guard localX <= cellSize + 1, localY <= cellSize + 1 else { return nil }
    let index = col * rowCount + row
    return index < cellCount ? index : nil
  }

  static func defaultFeaturedCell(
    in report: JinfangDualLedgerHeatmapReport
  ) -> JinfangDualLedgerDayCell? {
    report.cells.last(where: { $0.ledger != .none })
  }

  static func detailLine(for cell: JinfangDualLedgerDayCell) -> String {
    switch cell.ledger {
    case .none:
      return String(format: String(localized: "%@ · 无创作记录"), cell.dayKey)
    case .publicOnly:
      return String(
        format: String(localized: "%1$@ · 公开 %2$lld 篇（约 %3$lld 字）"),
        cell.dayKey, Int64(cell.publicArticleCount), Int64(cell.publicWritingUnits)
      )
    case .privateOnly:
      return String(
        format: String(localized: "%1$@ · 私密 %2$lld 篇（约 %3$lld 字）"),
        cell.dayKey, Int64(cell.privateArticleCount), Int64(cell.privateWritingUnits)
      )
    case .dualOverlap:
      return String(
        format: String(localized: "%1$@ · 公开 %2$lld 篇（%3$lld 字） + 私密 %4$lld 篇（%5$lld 字）"),
        cell.dayKey, Int64(cell.publicArticleCount), Int64(cell.publicWritingUnits),
        Int64(cell.privateArticleCount), Int64(cell.privateWritingUnits)
      )
    }
  }
}

private enum JinfangDualLedgerPalette {
  static let emptyCell = WorkbenchAdaptiveColor(
    light: (0.48, 0.52, 0.50),
    dark: (0.55, 0.59, 0.57)
  ).color.opacity(0.16)

  static func publicShade(level: Int) -> Color {
    switch level {
    case 4:
      return WorkbenchAdaptiveColor(light: (0.02, 0.44, 0.30), dark: (0.46, 0.91, 0.72)).color
    case 3:
      return WorkbenchAdaptiveColor(light: (0.06, 0.56, 0.39), dark: (0.36, 0.84, 0.64)).color
    case 2:
      return WorkbenchAdaptiveColor(light: (0.16, 0.68, 0.48), dark: (0.28, 0.76, 0.56)).color
    default:
      return WorkbenchAdaptiveColor(light: (0.36, 0.80, 0.62), dark: (0.22, 0.66, 0.49)).color
    }
  }

  static func privateShade(level: Int) -> Color {
    switch level {
    case 4:
      return WorkbenchAdaptiveColor(light: (0.66, 0.36, 0.02), dark: (0.98, 0.82, 0.36)).color
    case 3:
      return WorkbenchAdaptiveColor(light: (0.80, 0.48, 0.04), dark: (0.94, 0.73, 0.25)).color
    case 2:
      return WorkbenchAdaptiveColor(light: (0.90, 0.62, 0.12), dark: (0.86, 0.64, 0.18)).color
    default:
      return WorkbenchAdaptiveColor(light: (0.95, 0.76, 0.30), dark: (0.76, 0.55, 0.14)).color
    }
  }
}

extension RepositoryWorkspaceView {
  @ViewBuilder
  var repositoryJinfangDualLedgerSection: some View {
    if store.activeProfile.purpose != .generalDraftBackup {
      RepositoryJinfangDualLedgerCard(
        store: store,
        metricColumns: repositoryMetricGridColumns
      )
    }
  }
}

private struct RepositoryJinfangDualLedgerCard: View {
  let store: WorkbenchStore
  let metricColumns: [GridItem]
  @State private var showsQuickNotePopover = false
  @State private var quickNoteBody = ""
  @State private var quickNoteIsPrivate = false

  var body: some View {
    let report = store.jinfangDualLedgerHeatmapReport()

    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      HStack(alignment: .center, spacing: WorkbenchSpacing.control) {
        Label("阴阳双账本 · 近 52 周热力图", systemImage: "square.grid.3x3.topleft.filled")
          .font(.workbenchSectionTitle)
          .accessibilityAddTraits(.isHeader)
          .help("本机联合聚合 content/ 公开创作与 private/ 私密手稿；私密统计绝不进入公开站点。")
        Spacer()
        Button {
          showsQuickNotePopover.toggle()
        } label: {
          Label("速记", systemImage: "bolt.horizontal")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("1 秒记入公开微笔记 (content/notes/) 或本地私密手稿 (private/notes/)")
        .accessibilityIdentifier("repository-jinfang-quick-note-button")
        .popover(isPresented: $showsQuickNotePopover, arrowEdge: .bottom) {
          quickNotePopoverContent
        }
      }

      Divider()

      LazyVGrid(columns: metricColumns, spacing: 10) {
        MetricTile(
          title: "翠绿公开",
          value: String(
            format: String(localized: "%1$lld 天 · %2$lld 篇"),
            Int64(report.publicDays), Int64(report.publicArticleCount)
          ),
          systemImage: "globe"
        )
        MetricTile(
          title: "琥珀私密",
          value: String(
            format: String(localized: "%1$lld 天 · %2$lld 篇"),
            Int64(report.privateDays), Int64(report.privateArticleCount)
          ),
          systemImage: "lock"
        )
        MetricTile(
          title: "阴阳同日",
          value: String(format: String(localized: "%lld 天"), Int64(report.overlapDays)),
          systemImage: "circle.lefthalf.filled"
        )
        MetricTile(
          title: "52 周活跃",
          value: String(format: String(localized: "%lld 天"), Int64(report.activeDays)),
          systemImage: "calendar"
        )
      }

      RepositoryJinfangDualLedgerInteractiveHeatmap(report: report)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("repository-section-jinfang-dual-ledger")
  }

  private var quickNotePopoverContent: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Text("速记微笔记")
        .font(.workbenchHeadline)
      TextField("写下一句想法或片段…", text: $quickNoteBody, axis: .vertical)
        .lineLimit(3...6)
        .textFieldStyle(.roundedBorder)
        .font(.workbenchBody)
        .accessibilityLabel("速记内容")
        .accessibilityIdentifier("repository-jinfang-quick-note-input")
      Toggle("存入本地私密库 (private/notes/)", isOn: $quickNoteIsPrivate)
        .font(.workbenchSupporting)
        .accessibilityIdentifier("repository-jinfang-quick-note-private")
      HStack {
        Spacer()
        Button("取消") {
          showsQuickNotePopover = false
        }
        Button("保存速记") {
          let trimmed = quickNoteBody.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !trimmed.isEmpty else { return }
          _ = store.captureQuickNote(
            bodyMarkdown: trimmed,
            isPrivate: quickNoteIsPrivate,
            selectCreatedDraft: true
          )
          quickNoteBody = ""
          showsQuickNotePopover = false
        }
        .workbenchProminentActionStyle()
        .disabled(quickNoteBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("repository-jinfang-quick-note-submit")
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(width: 320)
  }
}

/// Isolated hover leaf so continuous pointer motion over the 52-week heatmap
/// updates only the inspected day readout without recomputing the report.
private struct RepositoryJinfangDualLedgerInteractiveHeatmap: View {
  let report: JinfangDualLedgerHeatmapReport
  @State private var hoveredDayKey: String?

  var body: some View {
    let activeCell =
      hoveredDayKey.flatMap { key in report.cells.first(where: { $0.dayKey == key }) }
      ?? JinfangDualLedgerPresentation.defaultFeaturedCell(in: report)

    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      dualLedgerCanvas

      HStack(spacing: WorkbenchSpacing.card) {
        legendDot(color: JinfangDualLedgerPalette.publicShade(level: 3), label: "公开 content/")
        legendDot(color: JinfangDualLedgerPalette.privateShade(level: 3), label: "私密 private/")
        overlapLegendDot
        Spacer(minLength: 0)
        Text("仅本机可见")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      if let activeCell {
        Text(verbatim: JinfangDualLedgerPresentation.detailLine(for: activeCell))
          .font(.workbenchMetadata.monospaced())
          .foregroundStyle(.workbenchSecondary)
          .accessibilityIdentifier("repository-jinfang-dual-ledger-detail")
      }
    }
  }

  private var dualLedgerCanvas: some View {
    let cols = JinfangDualLedgerPresentation.columnCount(for: report.cells.count)
    let size = JinfangDualLedgerPresentation.cellSize
    let gap = JinfangDualLedgerPresentation.cellGap
    let step = size + gap
    let width = CGFloat(cols) * step - gap
    let height = CGFloat(JinfangDualLedgerPresentation.rowCount) * step - gap
    let radius = JinfangDualLedgerPresentation.cellCornerRadius

    return ScrollView(.horizontal, showsIndicators: false) {
      Canvas { context, _ in
        for (index, cell) in report.cells.enumerated() {
          let col = index / JinfangDualLedgerPresentation.rowCount
          let row = index % JinfangDualLedgerPresentation.rowCount
          let rect = CGRect(
            x: CGFloat(col) * step,
            y: CGFloat(row) * step,
            width: size,
            height: size
          )
          let rounded = Path(roundedRect: rect, cornerRadius: radius)

          switch cell.ledger {
          case .none:
            context.fill(rounded, with: .color(JinfangDualLedgerPalette.emptyCell))
          case .publicOnly:
            let lvl = JinfangDualLedgerPresentation.intensityLevel(
              articleCount: cell.publicArticleCount,
              writingUnits: cell.publicWritingUnits
            )
            context.fill(rounded, with: .color(JinfangDualLedgerPalette.publicShade(level: lvl)))
          case .privateOnly:
            let lvl = JinfangDualLedgerPresentation.intensityLevel(
              articleCount: cell.privateArticleCount,
              writingUnits: cell.privateWritingUnits
            )
            context.fill(rounded, with: .color(JinfangDualLedgerPalette.privateShade(level: lvl)))
          case .dualOverlap:
            let pubLvl = JinfangDualLedgerPresentation.intensityLevel(
              articleCount: cell.publicArticleCount,
              writingUnits: cell.publicWritingUnits
            )
            let privLvl = JinfangDualLedgerPresentation.intensityLevel(
              articleCount: cell.privateArticleCount,
              writingUnits: cell.privateWritingUnits
            )
            context.fill(rounded, with: .color(JinfangDualLedgerPalette.publicShade(level: pubLvl)))
            var lowerTriangle = Path()
            lowerTriangle.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            lowerTriangle.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            lowerTriangle.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            lowerTriangle.closeSubpath()
            var clipped = context
            clipped.clip(to: rounded)
            clipped.fill(
              lowerTriangle,
              with: .color(JinfangDualLedgerPalette.privateShade(level: privLvl))
            )
          }
        }
      }
      .frame(width: max(width, 200), height: height)
      .onContinuousHover { phase in
        switch phase {
        case .active(let location):
          if let idx = JinfangDualLedgerPresentation.cellIndex(
            at: location,
            cellCount: report.cells.count
          ) {
            hoveredDayKey = report.cells[idx].dayKey
          } else {
            hoveredDayKey = nil
          }
        case .ended:
          hoveredDayKey = nil
        }
      }
      .accessibilityLabel("阴阳双账本近 52 周创作热力图")
      .accessibilityValue(
        "公开 \(report.publicDays) 天，私密 \(report.privateDays) 天，同日交叠 \(report.overlapDays) 天"
      )
      .accessibilityIdentifier("repository-jinfang-dual-ledger-canvas")
    }
  }

  private func legendDot(color: Color, label: LocalizedStringKey) -> some View {
    HStack(spacing: WorkbenchSpacing.tight) {
      RoundedRectangle(cornerRadius: JinfangDualLedgerPresentation.cellCornerRadius)
        .fill(color)
        .frame(width: 9, height: 9)
        .accessibilityHidden(true)
      Text(label)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
  }

  private var overlapLegendDot: some View {
    HStack(spacing: WorkbenchSpacing.tight) {
      Canvas { context, canvasSize in
        let rect = CGRect(origin: .zero, size: canvasSize)
        let rounded = Path(
          roundedRect: rect,
          cornerRadius: JinfangDualLedgerPresentation.cellCornerRadius
        )
        context.fill(rounded, with: .color(JinfangDualLedgerPalette.publicShade(level: 3)))
        var lower = Path()
        lower.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        lower.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        lower.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        lower.closeSubpath()
        var clipped = context
        clipped.clip(to: rounded)
        clipped.fill(lower, with: .color(JinfangDualLedgerPalette.privateShade(level: 3)))
      }
      .frame(width: 9, height: 9)
      .accessibilityHidden(true)
      Text("双账本同日")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
  }
}
