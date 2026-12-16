import AppKit
import PublishingWorkbenchCore
import SwiftUI

/// Both columns share each row's height and one vertical scroll position.
/// Long paragraphs wrap rather than introducing independently scrolling panes.
struct DraftVersionAlignedBodyView: View {
  let rows: [DraftVersionAlignedRow]
  let changesOnly: Bool
  let availableWidth: CGFloat
  var selection: Binding<Set<Int>>?
  private var selectionWidth: CGFloat { selection == nil ? 0 : 34 }

  private var isSideBySide: Bool { availableWidth >= 760 }
  private var visibleRows: [DraftVersionAlignedRow] {
    changesOnly ? rows.filter(\.hasChanges) : rows
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("正文差异", systemImage: "doc.text.magnifyingglass")
        .font(.workbenchHeadline)
      Text("绿色加号表示新增，红色减号表示删除；突出显示具体字词变化。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)

      if visibleRows.isEmpty {
        Text("正文没有变化")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      } else {
        VStack(spacing: 0) {
          if isSideBySide {
            HStack(spacing: 0) {
              if selection != nil { Color.clear.frame(width: selectionWidth, height: 1) }
              paneHeading("旧版（左侧）")
              Divider()
              paneHeading("新版（右侧）")
            }
            .fixedSize(horizontal: false, vertical: true)
            Divider()
          }
          LazyVStack(spacing: 0) {
            ForEach(visibleRows) { row in
              HStack(alignment: .top, spacing: 0) {
                if let selection {
                  if row.hasChanges {
                    Toggle(row.restoreActionLabel, isOn: selection.containsSelection(row.id))
                      .labelsHidden()
                      .toggleStyle(.checkbox)
                      .padding(.top, WorkbenchSpacing.card)
                      .frame(width: selectionWidth)
                      .accessibilityIdentifier("draft-version-select-row-\(row.id)")
                  } else {
                    Color.clear.frame(width: selectionWidth, height: 1)
                  }
                }
                alignedRow(row)
              }
              Divider()
            }
          }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
        .overlay {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
            .stroke(.separator, lineWidth: 1)
        }
        .accessibilityIdentifier(
          isSideBySide ? "draft-version-side-by-side" : "draft-version-stacked"
        )
      }
    }
  }

  private func paneHeading(_ title: LocalizedStringKey) -> some View {
    Text(title)
      .font(.workbenchMetadata.weight(.semibold))
      .padding(WorkbenchSpacing.card)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.quaternary.opacity(0.35))
  }

  @ViewBuilder
  private func alignedRow(_ row: DraftVersionAlignedRow) -> some View {
    if isSideBySide {
      HStack(alignment: .top, spacing: 0) {
        DraftVersionAlignedLineView(line: row.previous, isPrevious: true)
          .frame(width: (availableWidth - selectionWidth - 1) / 2, alignment: .topLeading)
        Divider()
        DraftVersionAlignedLineView(line: row.current, isPrevious: false)
          .frame(width: (availableWidth - selectionWidth - 1) / 2, alignment: .topLeading)
      }
      .fixedSize(horizontal: false, vertical: true)
    } else {
      VStack(alignment: .leading, spacing: 0) {
        if row.previous != nil {
          paneHeading("旧版（左侧）")
          DraftVersionAlignedLineView(line: row.previous, isPrevious: true)
        }
        if row.current != nil {
          paneHeading("新版（右侧）")
          DraftVersionAlignedLineView(line: row.current, isPrevious: false)
        }
      }
    }
  }
}

private struct DraftVersionAlignedLineView: View {
  let line: DraftVersionAlignedLine?
  let isPrevious: Bool

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(verbatim: line.map { String($0.lineNumber) } ?? "")
        .font(.workbenchMetadata.monospacedDigit())
        .foregroundStyle(.workbenchSecondary)
        .frame(minWidth: 24, alignment: .trailing)
        .accessibilityHidden(true)
      Text(verbatim: marker)
        .font(.workbenchBody.monospaced().weight(.semibold))
        .foregroundStyle(changeColor)
        .frame(width: 16)
        .accessibilityHidden(true)
      Text(highlightedText)
        .font(.workbenchBody)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(changeColor.opacity(isChanged ? WorkbenchOpacity.diffLineBackground : 0))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
  }

  private var isChanged: Bool { line?.kind == .removed || line?.kind == .added }
  private var marker: String {
    switch line?.kind {
    case .removed: "−"
    case .added: "+"
    default: " "
    }
  }
  private var changeColor: Color {
    switch line?.kind {
    case .removed: WorkbenchTheme.risk
    case .added: WorkbenchTheme.success
    default: WorkbenchTheme.secondaryText
    }
  }

  private var highlightedText: AttributedString {
    guard let line else { return AttributedString(" ") }
    var result = AttributedString()
    for segment in line.segments {
      var piece = AttributedString(segment.text)
      if segment.isChanged {
        piece.backgroundColor = changeColor.opacity(WorkbenchOpacity.diffWordBackground)
        piece.foregroundColor = changeColor
        piece.font = .workbenchBody.weight(.semibold)
        if line.kind == .removed { piece.strikethroughStyle = .single }
      }
      result.append(piece)
    }
    return result.characters.isEmpty ? AttributedString(" ") : result
  }

  private var accessibilityLabel: String {
    guard let line else { return String(localized: "此版本无对应段落") }
    switch line.kind {
    case .removed: return String(localized: "删除行 \(line.lineNumber)：\(line.text)")
    case .added: return String(localized: "新增行 \(line.lineNumber)：\(line.text)")
    default:
      return isPrevious
        ? String(localized: "旧版第 \(line.lineNumber) 行：\(line.text)")
        : String(localized: "新版第 \(line.lineNumber) 行：\(line.text)")
    }
  }
}

struct DraftVersionMetadataChangesView: View {
  let changes: [DraftVersionFieldChange]
  let selection: Binding<Set<DraftVersionEditableField>>?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("元数据变化", systemImage: "list.bullet.rectangle")
        .font(.workbenchHeadline)

      if changes.isEmpty {
        Text("元数据没有变化")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      } else {
        ForEach(changes, id: \.field) { change in
          HStack {
            if let selection,
              DraftVersionPartialRestore.supportedFields.contains(change.field)
            {
              Toggle(
                change.field.localizedDisplayName,
                isOn: selection.containsSelection(change.field)
              )
              .toggleStyle(.checkbox)
              .labelsHidden()
              .accessibilityIdentifier("draft-version-select-\(change.field.rawValue)")
            }
            ViewThatFits(in: .horizontal) {
              metadataChangeRow(change)
              metadataChangeColumn(change)
            }
          }
        }
      }
    }
  }

  private func metadataChangeRow(_ change: DraftVersionFieldChange) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Text(change.field.localizedDisplayName)
        .font(.workbenchMetadata.weight(.semibold))
        .frame(width: 84, alignment: .leading)
      comparisonValue(change.previousValue, color: WorkbenchTheme.risk)
      Image(systemName: "arrow.right")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)
      comparisonValue(change.currentValue, color: WorkbenchTheme.success)
    }
    .padding(WorkbenchSpacing.card)
    .background(
      .quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
  }

  private func metadataChangeColumn(_ change: DraftVersionFieldChange) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(change.field.localizedDisplayName)
        .font(.workbenchMetadata.weight(.semibold))
      comparisonValue(change.previousValue, color: WorkbenchTheme.risk)
      Image(systemName: "arrow.down")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)
        .frame(maxWidth: .infinity, alignment: .center)
      comparisonValue(change.currentValue, color: WorkbenchTheme.success)
    }
    .padding(WorkbenchSpacing.card)
    .background(
      .quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
  }

  private func comparisonValue(_ value: String, color: Color) -> some View {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let isEmpty = trimmed.isEmpty
    return Text(isEmpty ? String(localized: "（空）") : value)
      .font(.workbenchBody)
      .foregroundStyle(isEmpty ? WorkbenchTheme.secondaryText : color)
      .italic(isEmpty)
      .textSelection(.enabled)
      .padding(.horizontal, WorkbenchSpacing.icon)
      .padding(.vertical, WorkbenchSpacing.tight)
      .background(
        isEmpty ? Color.clear : color.opacity(0.08),
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
      )
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension DraftVersionEditableField {
  var localizedDisplayName: String {
    switch self {
    case .title: String(localized: "标题")
    case .date: String(localized: "日期")
    case .slug: String(localized: "Slug")
    case .tags: String(localized: "标签")
    case .categories: String(localized: "分类")
    case .authors: String(localized: "作者")
    case .aliases: String(localized: "旧地址别名")
    case .permalink: String(localized: "固定地址")
    case .translationKey: String(localized: "翻译关联键")
    case .draftState: String(localized: "草稿状态")
    case .visibility: String(localized: "可见性")
    case .summary: String(localized: "摘要")
    case .cover: String(localized: "封面")
    case .attachments: String(localized: "附件")
    case .customFrontMatter: String(localized: "Front Matter")
    }
  }
}

extension Binding {
  func containsSelection<Element: Hashable & Sendable>(_ value: Element) -> Binding<Bool>
  where Value == Set<Element> {
    Binding<Bool>(
      get: { wrappedValue.contains(value) },
      set: { selected in
        if selected {
          wrappedValue.insert(value)
        } else {
          wrappedValue.remove(value)
        }
      })
  }
}

extension DraftVersionAlignedRow {
  var restoreActionLabel: String {
    if let previous {
      return String(format: String(localized: "恢复旧版第 %lld 行"), Int64(previous.lineNumber))
    }
    if let current {
      return String(format: String(localized: "删除当前第 %lld 行"), Int64(current.lineNumber))
    }
    return String(localized: "此版本无对应段落")
  }
}

struct DraftVersionRestoreReview: View {
  let plan: DraftVersionPartialRestore
  let apply: () -> DraftVersionPartialRestoreResult
  @Environment(\.dismiss) private var dismiss
  @State private var failure: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("预览局部恢复").font(.workbenchHeadline)
      Text("只恢复下列内容，其他改动将保留。恢复前会保存当前版本。")
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 10) {
          ForEach(plan.fields, id: \.field) { change in
            reviewItem(
              title: change.field.localizedDisplayName,
              current: change.currentValue, restored: change.previousValue)
          }
          ForEach(plan.rows) { row in
            reviewItem(
              title: row.restoreActionLabel,
              current: row.current?.text, restored: row.previous?.text)
          }
        }
      }
      if let failure {
        Text(failure)
          .foregroundStyle(WorkbenchTheme.risk)
          .fixedSize(horizontal: false, vertical: true)
      }
      Divider()
      HStack {
        Spacer()
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("恢复所选") {
          if MacMarkdownEditorTerminationFlushRegistry.hasUncommittedInput(for: plan.source.draftID)
          {
            failure = String(localized: "请先在编辑器中完成输入或修正文章信息，再重新预览。")
            return
          }
          switch apply() {
          case .restored: break
          case .stale:
            failure = String(localized: "文章或历史版本已变化，请重新选择。")
          case .unavailable:
            failure = String(localized: "暂时无法保存恢复前的版本，请检查工作台状态后重试。")
          case .saveFailed:
            failure = String(localized: "工作台保存失败，未恢复所选内容。")
          }
        }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("draft-version-confirm-selection")
      }
    }
    .padding(WorkbenchSpacing.content)
    .frame(minWidth: 420, idealWidth: 580, minHeight: 300, idealHeight: 470)
    .accessibilityIdentifier("draft-version-restore-review")
  }

  private func reviewItem(title: String, current: String?, restored: String?) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: title)
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(.workbenchSecondary)
      if let current { line(current, prefix: "−", color: WorkbenchTheme.risk) }
      if let restored { line(restored, prefix: "+", color: WorkbenchTheme.success) }
      Divider()
    }
  }

  private func line(_ value: String, prefix: String, color: Color) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(verbatim: prefix).foregroundStyle(color)
      Text(verbatim: value.isEmpty ? String(localized: "（空）") : value)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
    .font(.workbenchBody)
  }
}
