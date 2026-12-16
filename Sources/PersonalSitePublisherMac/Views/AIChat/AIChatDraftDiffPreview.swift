import PublishingWorkbenchCore
import SwiftUI

enum AIChatDraftDiffApplicationKind {
  case appendedReply
  case structuredEdit
}

struct AIChatDraftDiffPreview: Identifiable {
  let id = UUID()
  let originalDraft: ArticleDraft
  let updatedDraft: ArticleDraft
  let citations: [KnowledgeCitation]
  let applicationKind: AIChatDraftDiffApplicationKind

  init(
    originalDraft: ArticleDraft,
    updatedDraft: ArticleDraft,
    citations: [KnowledgeCitation],
    applicationKind: AIChatDraftDiffApplicationKind = .appendedReply
  ) {
    self.originalDraft = originalDraft
    self.updatedDraft = updatedDraft
    self.citations = citations
    self.applicationKind = applicationKind
  }

  var citationCount: Int { citations.count }

  var rewriteReview: AIRewriteReview? {
    let original = originalDraft.bodyMarkdown
    let proposed = updatedDraft.bodyMarkdown
    guard !original.isEmpty, !proposed.hasPrefix(original) else { return nil }
    return AIRewriteReview(before: original, after: proposed)
  }
}

enum AIChatDraftDiffApplicationPolicy {
  @MainActor
  static func appliedDraft(
    in ai: WorkbenchAIFeatureFacade,
    draftID: UUID,
    preview: AIChatDraftDiffPreview
  ) -> ArticleDraft? {
    guard let current = ai.chatDraftForDiffApplication(draftID) else { return nil }
    return appliedDraft(currentDraft: current, preview: preview)
  }

  static func canApply(
    currentDraft: ArticleDraft,
    preview: AIChatDraftDiffPreview
  ) -> Bool {
    appliedDraft(currentDraft: currentDraft, preview: preview) != nil
  }

  /// Keep settings and ownership from the live draft. The preview can change
  /// only the body and the four metadata fields displayed in its Diff.
  static func appliedDraft(
    currentDraft: ArticleDraft,
    preview: AIChatDraftDiffPreview
  ) -> ArticleDraft? {
    let original = preview.originalDraft
    let proposed = preview.updatedDraft
    guard currentDraft.id == original.id,
      proposed.id == original.id,
      currentDraft.scope == original.scope,
      proposed.scope == original.scope,
      currentDraft.siteProfileID == original.siteProfileID,
      proposed.siteProfileID == original.siteProfileID,
      currentDraft.repositoryContentFingerprint == original.repositoryContentFingerprint
    else { return nil }

    var applied = currentDraft
    applied.bodyMarkdown = proposed.bodyMarkdown
    applied.title = proposed.title
    applied.slug = proposed.slug
    applied.summary = proposed.summary
    applied.tags = proposed.tags
    // Fail closed if a producer starts changing a field that this preview
    // neither displays nor applies. That change must receive an explicit patch.
    guard applied.repositoryContentFingerprint == proposed.repositoryContentFingerprint
    else { return nil }
    return applied
  }
}

enum AIChatDraftDiffFilter {
  static func filteredLines(
    _ lines: [DraftVersionLineDiff],
    searchText: String,
    changesOnly: Bool
  ) -> [DraftVersionLineDiff] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty || changesOnly else { return lines }
    return lines.filter { line in
      if line.kind == .skipped { return false }
      if changesOnly, line.kind != .added, line.kind != .removed {
        return false
      }
      if !query.isEmpty, !line.text.localizedCaseInsensitiveContains(query) {
        return false
      }
      return true
    }
  }
}

struct AIChatDraftDiffPreviewSheet: View {
  @Environment(\.dismiss) private var dismiss
  let preview: AIChatDraftDiffPreview
  let onApply: () -> Void
  @State private var wrapLines = true
  @State private var diffSearchText = ""
  @State private var changesOnly = false
  @State private var didCopyUpdatedMarkdown = false

  init(
    preview: AIChatDraftDiffPreview,
    onApply: @escaping () -> Void
  ) {
    self.preview = preview
    self.onApply = onApply
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label("AI 修改预览", systemImage: "rectangle.split.2x1")
          .font(.workbenchHeadline)
        if preview.citationCount > 0 {
          Label("附带 \(preview.citationCount) 条资料引用", systemImage: "books.vertical")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
        Spacer()
      }
      .padding(WorkbenchSpacing.content)
      Divider()

      VStack(alignment: .leading, spacing: 10) {
        if !metadataChanges.isEmpty {
          DisclosureGroup("元数据变化（\(metadataChanges.count) 项）") {
            ScrollView {
              VStack(spacing: 0) {
                ForEach(metadataChanges) { change in
                  VStack(alignment: .leading, spacing: 6) {
                    Text(change.title)
                      .font(.workbenchMetadata.weight(.semibold))
                      .foregroundStyle(.workbenchSecondary)
                    AIChangeComparisonView(before: change.before, after: change.after)
                  }
                  .padding(WorkbenchSpacing.control)

                  if change.id != metadataChanges.last?.id {
                    Divider()
                  }
                }
              }
            }
            .frame(maxHeight: 160)
            .background(
              WorkbenchBackgroundStyle.subtle,
              in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
          }
          .font(.workbenchBody.weight(.semibold))

          Divider()
        }

        HStack(spacing: WorkbenchSpacing.control) {
          Label("行级差异", systemImage: "list.number")
            .font(.workbenchBody.weight(.semibold))
          Spacer()
          Button {
            changesOnly.toggle()
          } label: {
            Label(
              changesOnly ? "显示上下文" : "仅看增删",
              systemImage: changesOnly
                ? "line.3.horizontal"
                : "line.3.horizontal.decrease.circle"
            )
            .font(.workbenchMetadata)
          }
          .buttonStyle(.borderless)
          .foregroundStyle(changesOnly ? WorkbenchTheme.primary : WorkbenchTheme.secondaryText)
          .accessibilityIdentifier("ai-draft-diff-changes-only")

          Button {
            wrapLines.toggle()
          } label: {
            Label(
              wrapLines ? "已开启自动换行" : "单行横向微滚动",
              systemImage: wrapLines ? "text.word.spacing" : "arrow.left.and.right"
            )
            .font(.workbenchMetadata)
          }
          .buttonStyle(.borderless)
          .foregroundStyle(.workbenchSecondary)
          .help(wrapLines ? "点击切换为单行横向微滚动模式" : "点击切换为长行自动换行模式")

          Text("−\(comparison.removedLineCount) 行 · +\(comparison.addedLineCount) 行")
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
        }
        .reviewingAIRewrite(preview.rewriteReview)

        if !comparison.bodyLineDiffs.isEmpty {
          HStack(spacing: WorkbenchSpacing.icon) {
            Image(systemName: "magnifyingglass")
              .foregroundStyle(.workbenchSecondary)
            TextField(String(localized: "筛选差异行内容"), text: $diffSearchText)
              .textFieldStyle(.plain)
              .font(.workbenchMetadata)
              .accessibilityLabel("筛选差异行内容")
              .accessibilityIdentifier("ai-draft-diff-search")
            if !diffSearchText.isEmpty {
              Button {
                diffSearchText = ""
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .foregroundStyle(.workbenchSecondary)
              }
              .buttonStyle(.borderless)
              .accessibilityLabel("清空差异筛选")
              .accessibilityIdentifier("ai-draft-diff-search-clear")
            }
          }
          .padding(.horizontal, WorkbenchSpacing.control)
          .padding(.vertical, WorkbenchSpacing.tight)
          .background(
            WorkbenchBackgroundStyle.control,
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          )
        }

        if comparison.bodyLineDiffs.isEmpty {
          EmptyStateView(
            title: "正文没有变化",
            systemImage: "equal.circle",
            density: .compactPane
          )
        } else if filteredBodyDiffs.isEmpty {
          EmptyStateView(
            title: "无匹配差异行",
            systemImage: "magnifyingglass",
            density: .compactPane
          )
        } else {
          ScrollView([.vertical, wrapLines ? [] : .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(filteredBodyDiffs) { line in
                AIChatLineDiffRow(line: line, wrapLines: wrapLines)
              }
            }
            .frame(minWidth: wrapLines ? nil : 780, maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
          }
          .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
          )
          .overlay {
            RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
              .stroke(.separator, lineWidth: 1)
          }
        }
      }
      .padding(WorkbenchSpacing.content)

      Divider()
      footerControls
        .padding(WorkbenchSpacing.card)
    }
    .frame(minWidth: 640, idealWidth: 1_020, minHeight: 620, idealHeight: 760)
    .workbenchGlassContainer(material: .regularMaterial)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("AI 修改 Diff 预览")
    .accessibilityIdentifier("ai-draft-diff-sheet")
  }

  private var comparison: DraftVersionComparison {
    DraftVersionComparisonService().compare(
      previous: preview.originalDraft,
      current: preview.updatedDraft,
      contextLineCount: 4
    )
  }

  private var filteredBodyDiffs: [DraftVersionLineDiff] {
    AIChatDraftDiffFilter.filteredLines(
      comparison.bodyLineDiffs,
      searchText: diffSearchText,
      changesOnly: changesOnly
    )
  }

  private var changeSummary: String {
    let before = preview.originalDraft.bodyMarkdown.count
    let after = preview.updatedDraft.bodyMarkdown.count
    let delta = after - before
    return "修改前 \(before) 字符 · 修改后 \(after) 字符 · \(delta >= 0 ? "+" : "")\(delta)"
  }

  private var metadataChanges: [AIChatMetadataDiffItem] {
    var changes: [AIChatMetadataDiffItem] = []
    appendMetadataChange(
      title: "标题",
      before: preview.originalDraft.title,
      after: preview.updatedDraft.title,
      to: &changes
    )
    appendMetadataChange(
      title: "Slug",
      before: preview.originalDraft.slug,
      after: preview.updatedDraft.slug,
      to: &changes
    )
    appendMetadataChange(
      title: "摘要",
      before: preview.originalDraft.summary,
      after: preview.updatedDraft.summary,
      to: &changes
    )
    appendMetadataChange(
      title: "Tags",
      before: preview.originalDraft.tags.joined(separator: "、"),
      after: preview.updatedDraft.tags.joined(separator: "、"),
      to: &changes
    )
    return changes
  }

  private func appendMetadataChange(
    title: String,
    before: String,
    after: String,
    to changes: inout [AIChatMetadataDiffItem]
  ) {
    guard before != after else { return }
    changes.append(AIChatMetadataDiffItem(title: title, before: before, after: after))
  }

  private var footerControls: some View {
    ViewThatFits(in: .horizontal) {
      HStack {
        footerSummary
        Spacer()
        footerActions
      }
      VStack(alignment: .trailing, spacing: 8) {
        footerSummary
        footerActions
      }
    }
  }

  private var footerSummary: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(changeSummary)
        .font(.workbenchMetadata.monospacedDigit())
        .foregroundStyle(.workbenchSecondary)
      Text("应用前不会改动文章，可随时取消。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
  }

  private var footerActions: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      if !preview.updatedDraft.bodyMarkdown.isEmpty {
        Button {
          ClipboardWriter.copy(
            preview.updatedDraft.bodyMarkdown,
            successMessage: String(localized: "已复制修改后正文。")
          ) { _ in
            didCopyUpdatedMarkdown = true
          }
        } label: {
          Label(
            didCopyUpdatedMarkdown ? "已复制正文" : "复制修改后正文",
            systemImage: didCopyUpdatedMarkdown ? "checkmark" : "doc.on.doc"
          )
        }
        .accessibilityIdentifier("ai-draft-diff-copy-updated")
      }

      Button("取消") { dismiss() }
        .keyboardShortcut(.cancelAction)

      Button("应用修改") {
        onApply()
        dismiss()
      }
      .workbenchProminentActionStyle()
      .keyboardShortcut(.defaultAction)
      .accessibilityIdentifier(
        "ai-draft-diff-accept"
      )
    }
  }

}

private struct AIChatMetadataDiffItem: Identifiable {
  var id: String { title }
  let title: String
  let before: String
  let after: String
}

private struct AIChatLineDiffRow: View {
  let line: DraftVersionLineDiff
  let wrapLines: Bool

  var body: some View {
    if line.kind == .skipped {
      Text("省略 \(line.skippedLineCount) 行未变化内容")
        .font(.workbenchMetadata.monospaced())
        .foregroundStyle(.workbenchSecondary)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, WorkbenchSpacing.tight)
        .background(.quaternary.opacity(0.35))
    } else {
      HStack(alignment: .top, spacing: 0) {
        lineNumber(line.previousLineNumber)
        lineNumber(line.currentLineNumber)
        Text(verbatim: prefix)
          .foregroundStyle(foregroundColor)
          .frame(width: 22, alignment: .center)
        Text(verbatim: line.text.isEmpty ? " " : line.text)
          .font(.workbenchBody.monospaced())
          .foregroundStyle(foregroundColor)
          .lineLimit(wrapLines ? nil : 1)
          .fixedSize(horizontal: !wrapLines, vertical: wrapLines)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.trailing, WorkbenchSpacing.card)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 2)
      .background(backgroundColor)
      .accessibilityElement(children: .combine)
      .accessibilityLabel(accessibilityLabel)
    }
  }

  private func lineNumber(_ number: Int?) -> some View {
    Text(number.map(String.init) ?? "")
      .font(.workbenchMetadata.monospacedDigit())
      .foregroundStyle(.workbenchSecondary)
      .frame(width: 42, alignment: .trailing)
      .padding(.trailing, WorkbenchSpacing.control)
  }

  private var prefix: String {
    switch line.kind {
    case .removed: "−"
    case .added: "+"
    case .unchanged: " "
    case .skipped: "…"
    }
  }

  private var foregroundColor: Color {
    switch line.kind {
    case .removed: WorkbenchTheme.risk
    case .added: WorkbenchTheme.success
    case .unchanged, .skipped: .primary
    }
  }

  private var backgroundColor: Color {
    switch line.kind {
    case .removed: WorkbenchTheme.risk.opacity(WorkbenchOpacity.diffLineBackground)
    case .added: WorkbenchTheme.success.opacity(WorkbenchOpacity.diffLineBackground)
    case .unchanged, .skipped: .clear
    }
  }

  private var accessibilityLabel: String {
    switch line.kind {
    case .removed: "删除第 \(line.previousLineNumber ?? 0) 行：\(line.text)"
    case .added: "新增第 \(line.currentLineNumber ?? 0) 行：\(line.text)"
    case .unchanged: "未变化：\(line.text)"
    case .skipped: "省略 \(line.skippedLineCount) 行"
    }
  }
}
