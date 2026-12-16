import AppKit
import Foundation
import PublishingMarkdownCore
import PublishingWorkbenchCore
import SwiftUI

enum SelectionPreviewComparisonMode: String, CaseIterable, Identifiable {
  case wordDiff
  case sideBySide

  var id: String { rawValue }
}

struct SelectionEditPreviewPresentation {
  enum PrimaryAction: Equatable {
    case apply(isEnabled: Bool)
    case copy(text: String?)
  }

  let preview: AIPublishingSelectionEditPreview

  var title: String {
    let format =
      preview.destination == .bodyEdit
      ? String(localized: "%@预览")
      : String(localized: "%@结果")
    return String(format: format, preview.kind.localizedDisplayName)
  }

  var destinationLabel: String {
    switch preview.destination {
    case .bodyEdit: preview.application.localizedDisplayName
    case .articleInfo: String(localized: "文章信息")
    case .report: String(localized: "只读报告")
    case .externalCopy: String(localized: "外部文案")
    }
  }

  var supportsWordDiff: Bool {
    preview.destination == .bodyEdit
      && preview.application == .replaceRange
      && !preview.originalText.isEmpty
      && !preview.trimmedReplacementText.isEmpty
  }

  var rewriteReview: AIRewriteReview? {
    guard supportsWordDiff, preview.canApply else { return nil }
    return AIRewriteReview(before: preview.originalText, after: preview.trimmedReplacementText)
  }

  var wordDiffSummary: MarkdownWordDiffSummary? {
    guard supportsWordDiff else { return nil }
    return MarkdownWordDiffService.compare(
      before: preview.originalText,
      after: preview.trimmedReplacementText
    )
  }

  var diffStatsLabel: String? {
    guard let summary = wordDiffSummary else { return nil }
    let deltaPrefix = summary.characterDelta >= 0 ? "+" : ""
    return
      "−\(summary.removedTokenCount) / +\(summary.addedTokenCount) · \(deltaPrefix)\(summary.characterDelta) 字"
  }

  var primaryAction: PrimaryAction {
    if preview.destination == .bodyEdit {
      return .apply(isEnabled: preview.canApply)
    }
    guard !preview.trimmedReplacementText.isEmpty else { return .copy(text: nil) }
    let text = preview.replacementText
    if preview.isTruncated {
      return .copy(text: AIPublishingTruncationNotice.marker + "\n\n" + text)
    }
    return .copy(text: text)
  }

  var statusNotice: String? {
    if preview.isTruncated { return AIPublishingTruncationNotice.marker }
    if preview.trimmedReplacementText.isEmpty {
      return preview.destination == .bodyEdit
        ? AIPublishingSelectionEditPreviewApplyError.emptyReplacement.localizedDescription
        : String(localized: "暂无内容")
    }
    if preview.destination == .bodyEdit, preview.isUnchangedReplacement {
      return AIPublishingSelectionEditPreviewApplyError.unchangedReplacement.localizedDescription
    }
    return nil
  }

  func completionMessage(actionName: String) -> String {
    if preview.isTruncated {
      return AIPublishingTruncationNotice.previewGenerated(actionName: actionName)
    }
    if let statusNotice { return statusNotice }
    let format =
      preview.destination == .bodyEdit
      ? String(localized: "%@预览已生成。")
      : String(localized: "%@结果已生成，可查看或复制。")
    return String(format: format, actionName)
  }
}

struct SelectionEditPreviewPanel: View {
  let preview: AIPublishingSelectionEditPreview
  var isRefining: Bool = false
  var refiningMessage: String = ""
  let onApply: (AIPublishingSelectionEditPreview) -> Void
  var onRefine:
    ((AIPublishingSelectionEditPreview, AIPublishingSelectionQuickRefinement) -> Void)? =
      nil
  let onDiscard: () -> Void

  @State private var comparisonMode: SelectionPreviewComparisonMode = .wordDiff
  @State private var followUpInstruction = ""
  @State private var copyMessage: String?

  private var trimmedFollowUp: String {
    followUpInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var body: some View {
    let presentation = SelectionEditPreviewPresentation(preview: preview)
    let primaryAction = presentation.primaryAction
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      header(presentation)

      if let notice = presentation.statusNotice {
        Label(
          notice,
          systemImage: preview.isTruncated ? "exclamationmark.triangle" : "info.circle"
        )
        .font(.workbenchMetadata.weight(.medium))
        .foregroundStyle(
          preview.isTruncated ? WorkbenchTheme.warning : WorkbenchTheme.secondaryText
        )
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier(
          preview.isTruncated ? "ai-selection-preview-truncated" : "ai-selection-preview-status"
        )
      }

      previewBody(presentation: presentation, primaryAction: primaryAction)
        .reviewingAIRewrite(presentation.rewriteReview)

      if preview.canRefineSelection, onRefine != nil {
        quickRefinementSection
      }

      footerActions(primaryAction: primaryAction)
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: 740)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55))
    }
    .onExitCommand {
      onDiscard()
    }
    .onChange(of: preview.id) { _, _ in
      copyMessage = nil
    }
  }

  @ViewBuilder
  private func previewBody(
    presentation: SelectionEditPreviewPresentation,
    primaryAction: SelectionEditPreviewPresentation.PrimaryAction
  ) -> some View {
    if case .apply = primaryAction {
      if let diffSummary = presentation.wordDiffSummary, comparisonMode == .wordDiff {
        wordDiffBox(diffSummary)
      } else if preview.application == .replaceRange {
        HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
          selectionPreviewColumn(
            title: "原文",
            text: preview.originalText.nilIfEmpty ?? String(localized: "将在当前光标位置插入。")
          )
          selectionPreviewColumn(title: "AI 建议", text: preview.trimmedReplacementText)
        }
      } else {
        insertionPreviewBox(text: preview.trimmedReplacementText)
      }
    } else {
      selectionPreviewColumn(text: preview.replacementText)
    }
  }

  private func header(_ presentation: SelectionEditPreviewPresentation) -> some View {
    HStack(spacing: WorkbenchSpacing.icon) {
      Label(presentation.title, systemImage: "doc.text.magnifyingglass")
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(.workbenchSecondary)
      badge(presentation.destinationLabel)
      if let diffStatsLabel = presentation.diffStatsLabel {
        badge(diffStatsLabel)
          .monospacedDigit()
          .accessibilityIdentifier("ai-selection-preview-diff-stats")
      }
      if let modelSummary = preview.modelSummary {
        badge(modelSummary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer(minLength: WorkbenchSpacing.tight)
      if presentation.supportsWordDiff {
        Button {
          comparisonMode = comparisonMode == .wordDiff ? .sideBySide : .wordDiff
        } label: {
          Label(
            comparisonMode == .wordDiff
              ? String(localized: "并排对照")
              : String(localized: "词级差异"),
            systemImage: comparisonMode == .wordDiff
              ? "rectangle.split.2x1"
              : "character.textbox"
          )
          .font(.workbenchMetadata)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.workbenchSecondary)
        .help(
          comparisonMode == .wordDiff
            ? String(localized: "切换为原文与 AI 建议左右并排")
            : String(localized: "切换为单栏词级增删高亮差异")
        )
        .accessibilityIdentifier("ai-selection-preview-mode-toggle")
      }
      let closeLabel =
        preview.destination == .bodyEdit
        ? String(localized: "丢弃 AI 预览")
        : String(localized: "关闭")
      Button(action: onDiscard) {
        Image(systemName: "xmark")
      }
      .buttonStyle(.borderless)
      .help(closeLabel)
      .accessibilityLabel(closeLabel)
    }
  }

  private func wordDiffBox(_ summary: MarkdownWordDiffSummary) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      HStack(spacing: WorkbenchSpacing.control) {
        Label("词级修改高亮", systemImage: "character.textbox")
          .font(.workbenchMetadata.weight(.semibold))
          .foregroundStyle(.workbenchSecondary)
        Spacer()
        HStack(spacing: WorkbenchSpacing.icon) {
          Text("删除")
            .font(.workbenchMetadata)
            .strikethrough()
            .foregroundStyle(WorkbenchTheme.risk)
          Text("新增")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(WorkbenchTheme.success)
        }
        .accessibilityHidden(true)
      }

      ScrollView {
        Text(attributedWordDiff(summary))
          .font(.workbenchBody)
          .lineSpacing(3)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 260)
      .padding(WorkbenchSpacing.control)
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("ai-selection-preview-word-diff")
    }
  }

  private func attributedWordDiff(_ summary: MarkdownWordDiffSummary) -> AttributedString {
    var result = AttributedString()
    for segment in summary.segments {
      var piece = AttributedString(segment.text)
      switch segment.kind {
      case .unchanged:
        piece.foregroundColor = .primary
      case .removed:
        piece.foregroundColor = WorkbenchTheme.risk
        piece.backgroundColor = WorkbenchTheme.risk.opacity(WorkbenchOpacity.diffWordBackground)
        piece.strikethroughStyle = .single
      case .added:
        piece.foregroundColor = WorkbenchTheme.success
        piece.backgroundColor = WorkbenchTheme.success.opacity(WorkbenchOpacity.diffWordBackground)
        piece.inlinePresentationIntent = .stronglyEmphasized
      }
      result.append(piece)
    }
    return result
  }

  private func insertionPreviewBox(text: String) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      Label("待插入内容", systemImage: "plus.bubble")
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(WorkbenchTheme.success)
      ScrollView {
        Text(text)
          .font(.workbenchBody)
          .foregroundStyle(WorkbenchTheme.success)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 260)
      .padding(WorkbenchSpacing.control)
      .background(
        WorkbenchTheme.success.opacity(WorkbenchOpacity.diffLineBackground),
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
    }
  }

  private var quickRefinementSection: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
      HStack(spacing: WorkbenchSpacing.icon) {
        refinementPresetButton(
          title: "重新生成",
          systemImage: "arrow.clockwise",
          refinement: .regenerate,
          identifier: "ai-selection-preview-regenerate"
        )
        refinementPresetButton(
          title: "缩短一点",
          systemImage: "arrow.down.right.and.arrow.up.left",
          refinement: .shorter,
          identifier: "ai-selection-preview-shorter"
        )
        refinementPresetButton(
          title: "更口语化",
          systemImage: "bubble.left.and.text.bubble.right",
          refinement: .moreConversational,
          identifier: "ai-selection-preview-conversational"
        )

        if isRefining {
          HStack(spacing: WorkbenchSpacing.tight) {
            ProgressView()
              .controlSize(.small)
            Text(refiningMessage.nilIfEmpty ?? String(localized: "正在微调…"))
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(1)
          }
          .accessibilityIdentifier("ai-selection-preview-refining-status")
        }

        Spacer(minLength: 0)
      }

      HStack(spacing: WorkbenchSpacing.icon) {
        Image(systemName: "sparkles")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        TextField("快捷追问微调（如：保留代码块、语气再克制一点）…", text: $followUpInstruction)
          .textFieldStyle(.plain)
          .font(.workbenchMetadata)
          .disabled(isRefining)
          .onSubmit {
            submitCustomFollowUp()
          }
          .accessibilityLabel(String(localized: "快捷追问微调指令"))
          .accessibilityIdentifier("ai-selection-preview-followup-input")

        if !followUpInstruction.isEmpty && !isRefining {
          Button {
            followUpInstruction = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
          .buttonStyle(.borderless)
          .accessibilityLabel(String(localized: "清空微调指令"))
          .accessibilityIdentifier("ai-selection-preview-followup-clear")
        }

        Button {
          submitCustomFollowUp()
        } label: {
          Label("继续微调", systemImage: "arrow.up.circle.fill")
            .labelStyle(.iconOnly)
            .font(.workbenchBody)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .foregroundStyle(
          trimmedFollowUp.isEmpty || isRefining
            ? WorkbenchTheme.secondaryText
            : Color.accentColor
        )
        .disabled(trimmedFollowUp.isEmpty || isRefining)
        .help(String(localized: "按当前微调指令重新生成建议"))
        .accessibilityLabel(String(localized: "发送微调指令"))
        .accessibilityIdentifier("ai-selection-preview-followup-submit")
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.icon)
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
      .overlay {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45))
      }
    }
  }

  private func refinementPresetButton(
    title: LocalizedStringKey,
    systemImage: String,
    refinement: AIPublishingSelectionQuickRefinement,
    identifier: String
  ) -> some View {
    Button {
      onRefine?(preview, refinement)
    } label: {
      Label(title, systemImage: systemImage)
        .font(.workbenchMetadata)
    }
    .controlSize(.small)
    .disabled(isRefining)
    .accessibilityIdentifier(identifier)
  }

  private func submitCustomFollowUp() {
    let instruction = trimmedFollowUp
    guard !instruction.isEmpty, !isRefining else { return }
    followUpInstruction = ""
    onRefine?(preview, .custom(instruction))
  }

  private func footerActions(
    primaryAction: SelectionEditPreviewPresentation.PrimaryAction
  ) -> some View {
    HStack(spacing: WorkbenchSpacing.control) {
      primaryButton(primaryAction)

      if case .apply = primaryAction, !preview.trimmedReplacementText.isEmpty {
        Button {
          let payload =
            preview.isTruncated
            ? AIPublishingTruncationNotice.marker + "\n\n" + preview.trimmedReplacementText
            : preview.trimmedReplacementText
          ClipboardWriter.copy(payload, successMessage: String(localized: "已复制建议到剪贴板。")) {
            message in
            copyMessage = message
            EditorAccessibilityAnnouncementCenter.announce(message)
          }
        } label: {
          Label("复制建议", systemImage: "doc.on.doc")
        }
        .disabled(isRefining)
        .accessibilityIdentifier("ai-selection-preview-copy-suggestion")
      }

      Button(action: onDiscard) {
        Label(
          preview.destination == .bodyEdit
            ? String(localized: "丢弃")
            : String(localized: "关闭"),
          systemImage: "xmark.circle"
        )
      }

      if let copyMessage {
        Text(copyMessage)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      Spacer()
    }
  }

  private func badge(_ title: String) -> some View {
    Text(title)
      .font(.workbenchMetadata.weight(.medium))
      .foregroundStyle(.workbenchSecondary)
      .padding(.horizontal, WorkbenchSpacing.icon)
      .padding(.vertical, 2)
      .background(WorkbenchBackgroundStyle.control, in: Capsule())
  }

  @ViewBuilder
  private func primaryButton(_ action: SelectionEditPreviewPresentation.PrimaryAction) -> some View
  {
    switch action {
    case .apply(let isEnabled):
      Button {
        onApply(preview)
      } label: {
        Label(preview.application.localizedDisplayName, systemImage: "checkmark.circle")
      }
      .workbenchProminentActionStyle()
      .disabled(!isEnabled || isRefining)
      .accessibilityIdentifier("ai-selection-preview-apply")
    case .copy(let text):
      Button {
        guard let text else { return }
        ClipboardWriter.copy(text, successMessage: String(localized: "已复制到剪贴板。")) { message in
          copyMessage = message
          EditorAccessibilityAnnouncementCenter.announce(message)
        }
      } label: {
        Label("复制结果", systemImage: "doc.on.doc")
      }
      .disabled(text == nil || isRefining)
      .accessibilityIdentifier("ai-selection-preview-copy")
    }
  }

  private func selectionPreviewColumn(title: LocalizedStringKey? = nil, text: String) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      if let title {
        Text(title)
          .font(.workbenchMetadata.weight(.semibold))
          .foregroundStyle(.workbenchSecondary)
      }
      ScrollView {
        Text(text)
          .font(.workbenchBody)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 260)
      .padding(WorkbenchSpacing.control)
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
