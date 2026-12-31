import AppKit
import PublishingDomainContracts
import PublishingMarkdownCore
import PublishingWorkbenchCore
import SwiftUI

extension MacMarkdownComposerView {
  var editorPasteHint: String? {
    guard isActiveEditorPane, !isFrontMatterSelection, frontMatterIssue == nil else { return nil }
    if editorBody.isEmpty { return MarkdownToolbarFormattingItem.table.pasteHint }
    guard selectedRange.length > 0, hasSelectedText else { return nil }
    return MarkdownToolbarFormattingItem.link.pasteHint
  }
}

/// Save state, statistics and cursor workflows adapt without hidden horizontal
/// overflow. Completion controls remain available to pointer and keyboard users.
struct MacMarkdownEditorStatusBar: View {
  @Binding var draft: ArticleDraft
  let store: WorkbenchStore
  @ObservedObject var statisticsState: MarkdownComposerStatisticsState
  var pasteHint: String? = nil
  let diagnosticCount: Int
  let onShowDiagnostics: () -> Void
  let cursorPosition: MarkdownCursorPosition?
  let fenceMatch: MarkdownFenceMatch?
  let completion: MarkdownCompletionContext?
  let onJumpToLine: (Int) -> Void
  let onJumpToCounterpartFence: () -> Void
  let onApplyCompletion: (MarkdownCompletionCandidate) -> Void
  let onInsertCompletionTrigger: (MarkdownCompletionTrigger) -> Void
  var onFormatChineseTypography: (() -> Void)? = nil
  var onCopyCode: (() -> Bool)? = nil
  var onCopyForWeChatAndZhihu: (() -> Void)? = nil
  var body: some View {
    MarkdownEditorAdaptiveStatusLayout(
      saveStatus: saveStatus(isCompact: false),
      compactSaveStatus: saveStatus(isCompact: true),
      workflow: contextDetails,
      statistics: MarkdownEditorStatisticsControl(
        draft: $draft,
        statisticsState: statisticsState,
        onFormatChineseTypography: onFormatChineseTypography,
        onCopyForWeChatAndZhihu: onCopyForWeChatAndZhihu
      ),
      pasteHint: pasteHint
    )
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.tight)
    .controlSize(.small)
    .background(.bar)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("编辑器状态栏")
    .accessibilityIdentifier("markdown-editor-status-bar")
  }

  private func saveStatus(isCompact: Bool) -> some View {
    MacMarkdownEditorSaveStatusIcon(
      store: store, draftID: draft.id, isCompact: isCompact
    )
    .id(draft.id)
  }

  private var contextDetails: some View {
    HStack(spacing: WorkbenchSpacing.card) {
      if diagnosticCount > 0 { diagnosticsButton }
      if let fenceMatch, let onCopyCode, fenceMatch.closingMarkerRange != nil,
        fenceMatch.bodyRange.length > 0
      {
        WorkbenchFeedbackButton(perform: onCopyCode) { feedback in
          HStack(spacing: 4) {
            if let language = fenceMatch.languageHint, !language.isEmpty {
              Text(verbatim: String(language.prefix(16)))
                .font(.workbenchMetadata.monospaced()).lineLimit(1)
            }
            WorkbenchCopyIcon(feedback: feedback)
              .foregroundStyle(feedback.succeeded ? WorkbenchTheme.success : Color.primary)
          }
        }
        .id(fenceMatch.openingMarkerRange)
        .id(draft.id)
        .help("复制代码")
        .accessibilityLabel("复制代码")
        .accessibilityIdentifier("markdown-copy-current-code")
      }
      MarkdownCursorWorkflowControls(
        position: cursorPosition,
        lineCount: statisticsState.value.lineCount,
        fenceMatch: fenceMatch,
        completion: completion,
        showsCompletionMenu: true,
        showsTitle: false,
        onJumpToLine: onJumpToLine,
        onJumpToCounterpartFence: onJumpToCounterpartFence,
        onApplyCompletion: onApplyCompletion,
        onInsertCompletionTrigger: onInsertCompletionTrigger
      )
    }
  }

  /// Shown only when there is something to fix; a clean document stays quiet.
  private var diagnosticsButton: some View {
    Button(action: onShowDiagnostics) {
      Label(
        MarkdownEditorStatusBarPresentation.diagnosticsTitle(count: diagnosticCount),
        systemImage: "exclamationmark.triangle"
      )
      .font(.workbenchMetadata)
      .foregroundStyle(WorkbenchTheme.warning)
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
    .help(String(localized: "查看正文诊断"))
    .accessibilityLabel("正文诊断")
    .accessibilityValue(String(localized: "\(diagnosticCount) 项"))
    .accessibilityIdentifier("markdown-editor-diagnostics")
  }
}

/// Native intrinsic measurement includes localized text and the selected UI
/// font size. Narrow columns gain a second row instead of scrolling controls
/// outside the visible editor. Keep the save icon and statistics on the first
/// row, with the cursor, completion, diagnostics and fence controls below.
struct MarkdownEditorAdaptiveStatusLayout<
  SaveStatus: View, CompactSaveStatus: View, Workflow: View, Statistics: View
>: View {
  let saveStatus: SaveStatus
  let compactSaveStatus: CompactSaveStatus
  let workflow: Workflow
  let statistics: Statistics
  var pasteHint: String? = nil

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: WorkbenchSpacing.content) {
        saveStatus.fixedSize(horizontal: true, vertical: false)
        // Only use spare width. Changing the selection must never move the controls.
        Spacer(minLength: WorkbenchSpacing.content)
          .overlay(alignment: .leading) {
            if let pasteHint {
              ViewThatFits(in: .horizontal) {
                Text(verbatim: pasteHint)
                  .font(.workbenchMetadata)
                  .foregroundStyle(.workbenchSecondary)
                  .lineLimit(1)
                  .fixedSize()
                Color.clear.frame(width: 0, height: 0)
              }
              .allowsHitTesting(false)
            }
          }
        workflow.fixedSize(horizontal: true, vertical: false)
        statistics.fixedSize(horizontal: true, vertical: false)
      }

      VStack(spacing: WorkbenchSpacing.tight) {
        HStack(spacing: WorkbenchSpacing.content) {
          compactSaveStatus
          Spacer(minLength: WorkbenchSpacing.content)
          statistics
            .fixedSize(horizontal: false, vertical: true)
        }
        workflow
          .labelStyle(.iconOnly)
          .frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
    .frame(maxWidth: .infinity)
  }
}

enum MarkdownEditorStatusBarPresentation {
  static func writingProgressSummary(writingUnitCount: Int, targetWordCount: Int) -> String {
    let count = max(0, writingUnitCount)
    guard targetWordCount > 0 else {
      return String(format: String(localized: "%lld 字/词"), locale: .current, Int64(count))
    }
    let percent = Int(Double(count) / Double(targetWordCount) * 100)
    return String(
      format: String(localized: "%lld / %lld 字/词 · %lld%%"), locale: .current,
      Int64(count), Int64(targetWordCount), Int64(percent)
    )
  }

  static func diagnosticsTitle(count: Int) -> String {
    String(
      format: String(localized: "%lld 项正文问题"), locale: .current, Int64(max(0, count))
    )
  }

  static func statisticsSummary(writingUnitCount: Int, readingMinutes: Int) -> String {
    String(
      format: String(localized: "%1$lld 字/词 · 约 %2$lld 分钟"),
      locale: .current,
      Int64(writingUnitCount),
      Int64(readingMinutes)
    )
  }
}

private struct MarkdownEditorStatisticsControl: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @Binding var draft: ArticleDraft
  @ObservedObject var statisticsState: MarkdownComposerStatisticsState
  let onFormatChineseTypography: (() -> Void)?
  let onCopyForWeChatAndZhihu: (() -> Void)?
  @State private var isStatsPopoverPresented = false
  @State private var customGoalText = ""

  private var targetWordCount: Int { draft.targetWordCount ?? 0 }
  private var customGoal: Int? {
    guard let value = Int(customGoalText.trimmingCharacters(in: .whitespacesAndNewlines)),
      (1...1_000_000).contains(value)
    else { return nil }
    return value
  }

  private var characterCount: Int { statisticsState.value.characterCount }
  private var hanCharacterCount: Int { statisticsState.value.hanCharacterCount }
  private var wordCount: Int { statisticsState.value.wordCount }
  private var writingUnitCount: Int { statisticsState.value.writingUnitCount }
  private var lineCount: Int { statisticsState.value.lineCount }
  private var readingMinutes: Int { statisticsState.value.readingMinutes }

  var body: some View {
    statisticsLabel
  }

  private var statisticsLabel: some View {
    Button {
      customGoalText = draft.targetWordCount.map(String.init) ?? ""
      isStatsPopoverPresented.toggle()
    } label: {
      Label(statisticsSummary, systemImage: "timer")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .monospacedDigit()
        .padding(.horizontal, WorkbenchSpacing.tight)
        .padding(.vertical, 2)
        .background(
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
            .fill(isStatsPopoverPresented ? Color.primary.opacity(0.07) : Color.clear)
        )
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
    .help("点击查看详细统计与设定目标字数")
    .accessibilityLabel("文章统计与目标")
    .accessibilityIdentifier("markdown-editor-statistics")
    .accessibilityValue(statisticsAccessibilityValue)
    .popover(isPresented: $isStatsPopoverPresented, arrowEdge: .top) {
      statisticsDetailPopover
    }
    .onChange(of: draft.id) { _, _ in
      customGoalText = draft.targetWordCount.map(String.init) ?? ""
    }
  }

  private var statisticsDetailPopover: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("文章统计与目标", systemImage: "chart.bar.doc.horizontal")
          .font(.workbenchHeadline)
        Spacer()
        Label(readingTimeSummary, systemImage: "timer")
          .font(.workbenchMetadata.weight(.medium))
          .foregroundStyle(.workbenchSecondary)
      }

      Divider()

      Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
        GridRow {
          statCard(title: "中文字数", value: "\(hanCharacterCount)")
          statCard(title: "西文单词", value: "\(wordCount)")
        }
        GridRow {
          statCard(title: "合计字词", value: "\(writingUnitCount)")
          statCard(title: "全部字符", value: "\(characterCount)")
        }
        GridRow {
          statCard(title: "正文行数", value: "\(lineCount)")
          statCard(
            title: "预估阅读",
            value: String(format: String(localized: "%lld 分钟"), Int64(readingMinutes))
          )
        }
      }

      Text("字数按中文字数与西文单词合计。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)

      Divider()

      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Label("目标字数", systemImage: "target")
            .font(.workbenchMetadata.weight(.medium))
          Spacer()
          if targetWordCount > 0 && !statisticsState.isPending {
            let ratio = Double(writingUnitCount) / Double(targetWordCount)
            let percent = Int(ratio * 100)
            Text("\(percent)%")
              .font(.workbenchMetadata.monospacedDigit().weight(.semibold))
              .foregroundStyle(ratio >= 1.0 ? WorkbenchTheme.success : WorkbenchTheme.progress)
          }
        }

        if targetWordCount > 0 && !statisticsState.isPending {
          let ratio = min(1.0, Double(writingUnitCount) / Double(targetWordCount))
          ProgressView(value: ratio)
            .progressViewStyle(.linear)
            .tint(ratio >= 1.0 ? WorkbenchTheme.success : WorkbenchTheme.progress)

          if writingUnitCount >= targetWordCount {
            Text("🎉 已达成目标字数！（超出 \(writingUnitCount - targetWordCount) 字）")
              .font(.workbenchMetadata)
              .foregroundStyle(WorkbenchTheme.success)
          } else {
            Text("还需 \(targetWordCount - writingUnitCount) 字达成目标")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
        }

        WorkbenchFlowLayout(spacing: WorkbenchSpacing.tight, lineSpacing: WorkbenchSpacing.tight) {
          ForEach([0, 500, 1000, 2000, 3000, 5000], id: \.self) { goal in
            Button {
              setTargetWordCount(goal)
            } label: {
              Text(goal == 0 ? "无" : "\(goal)")
                .font(.workbenchMetadata.monospacedDigit())
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, WorkbenchSpacing.icon)
                .padding(.vertical, WorkbenchSpacing.tight)
                .background(
                  RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
                    .fill(
                      targetWordCount == goal
                        ? workbenchAccentColor.opacity(0.18) : Color.primary.opacity(0.05))
                )
                .foregroundStyle(targetWordCount == goal ? workbenchAccentColor : Color.primary)
            }
            .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
            .accessibilityAddTraits(targetWordCount == goal ? .isSelected : [])
          }
        }

        HStack(spacing: 8) {
          TextField("自定义字数", text: $customGoalText)
            .textFieldStyle(.roundedBorder)
            .frame(width: 120)
            .onSubmit(applyCustomGoal)
            .accessibilityLabel("自定义目标字数")
          Button("设定") {
            applyCustomGoal()
          }
          .disabled(customGoal == nil)
        }
      }

      if onFormatChineseTypography != nil || onCopyForWeChatAndZhihu != nil {
        Divider()

        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          if let onFormatChineseTypography {
            Button {
              isStatsPopoverPresented = false
              onFormatChineseTypography()
            } label: {
              Label("优化中英文间距", systemImage: "textformat.abc.dottedunderline")
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("markdown-stats-format-typography")
          }

          if let onCopyForWeChatAndZhihu {
            Button {
              isStatsPopoverPresented = false
              onCopyForWeChatAndZhihu()
            } label: {
              Label("复制到公众号/知乎富文本", systemImage: "doc.on.doc.fill")
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("markdown-stats-copy-wechat-zhihu")
          }
        }
      }
    }
    .padding(WorkbenchSpacing.content)
    .frame(minWidth: 280, idealWidth: min(360, (290 * WorkbenchTextScale.current).rounded()))
  }

  private func statCard(title: LocalizedStringKey, value: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      Text(statisticsState.isPending ? "—" : value)
        .font(.workbenchBody.monospacedDigit().weight(.semibold))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func setTargetWordCount(_ count: Int) {
    draft.targetWordCount = count == 0 ? nil : count
    customGoalText = draft.targetWordCount.map(String.init) ?? ""
  }

  private func applyCustomGoal() {
    guard let customGoal else { return }
    setTargetWordCount(customGoal)
  }

  // Explicit %lld templates keep the catalog key identical to the runtime
  // key; interpolating an Int extracted as %@ and never matched in English.
  private var statisticsSummary: String {
    guard !statisticsState.isPending else { return String(localized: "统计中…") }
    return MarkdownEditorStatusBarPresentation.writingProgressSummary(
      writingUnitCount: writingUnitCount, targetWordCount: targetWordCount
    )
  }

  private var readingTimeSummary: String {
    guard !statisticsState.isPending else { return String(localized: "统计中…") }
    return String(format: String(localized: "约 %lld 分钟"), locale: .current, Int64(readingMinutes))
  }

  private var statisticsAccessibilityValue: String {
    statisticsState.isPending ? statisticsSummary : "\(statisticsSummary) · \(readingTimeSummary)"
  }
}

/// Fixed width keeps persistence transitions inside this leaf and avoids
/// repeatedly measuring the adaptive toolbar while the user is typing.
struct MacMarkdownEditorSaveStatusIcon: View {
  let store: WorkbenchStore
  let draftID: UUID
  let isCompact: Bool
  let accessibilityIdentifier: String
  @StateObject private var saveStatus: WorkbenchMarkdownEditorSaveStatusFeatureFacade
  @State private var isDetailPresented = false
  @FocusedValue(\.markdownEditorVersionHistoryCommandAction)
  private var versionHistory: MarkdownEditorVersionHistoryCommandAction?

  init(
    store: WorkbenchStore,
    draftID: UUID,
    isCompact: Bool,
    accessibilityIdentifier: String = "markdown-editor-save-status"
  ) {
    self.store = store
    self.draftID = draftID
    self.isCompact = isCompact
    self.accessibilityIdentifier = accessibilityIdentifier
    _saveStatus = StateObject(
      wrappedValue: WorkbenchMarkdownEditorSaveStatusFeatureFacade(store: store, draftID: draftID)
    )
  }

  private var statusImage: String {
    if saveStatus.saveFailure != nil { return "exclamationmark.triangle.fill" }
    return saveStatus.hasUnsavedChanges ? "clock" : "checkmark.circle.fill"
  }

  var body: some View {
    let symbol = statusImage
    let saved = saveStatus.saveFailure == nil && !saveStatus.hasUnsavedChanges
    let icon = WorkbenchCompletionIcon(
      symbol: symbol, revision: saveStatus.saveCompletionRevision, succeeded: saved)
    Button {
      isDetailPresented.toggle()
    } label: {
      Group {
        if isCompact {
          icon.frame(width: 28, height: 28)
        } else {
          Label {
            WorkbenchFeedbackText(text: saveStatus.shortSaveStatus, widthReference: "正在保存到项目…")
          } icon: {
            icon
          }
        }
      }
      .font(.workbenchMetadata)
      .foregroundStyle(
        saveStatus.saveFailure != nil
          ? WorkbenchTheme.warning
          : (saveStatus.hasUnsavedChanges
            ? WorkbenchTheme.secondaryText : WorkbenchTheme.success)
      )
    }
    .buttonStyle(.borderless)
    .frame(width: isCompact ? 30 : nil, height: isCompact ? 30 : nil)
    .help(saveStatus.saveFailure?.message ?? saveStatus.lastSaveStatus)
    .accessibilityLabel("保存状态")
    .accessibilityValue(saveStatus.shortSaveStatus)
    .accessibilityIdentifier(accessibilityIdentifier)
    .popover(isPresented: $isDetailPresented) {
      VStack(alignment: .leading, spacing: 10) {
        Label(saveStatus.shortSaveStatus, systemImage: statusImage)
          .font(.workbenchHeadline)
        if let failure = saveStatus.saveFailure {
          Text(failure.message)
            .font(.workbenchBody)
            .textSelection(.enabled)
          if failure.scope == .project {
            Button(
              saveStatus.hasProjectFileConflict
                ? String(localized: "处理冲突…") : String(localized: "处理项目保存问题…")
            ) {
              isDetailPresented = false
              if saveStatus.hasProjectFileConflict {
                ProjectFileConflictReviewPanel.present(for: store, draftID: draftID)
              } else {
                ProjectFileSaveRecoveryPanel.present(for: store)
              }
            }
          } else if failure.canRetry {
            Button("重新保存") { saveStatus.retrySave() }
          }
        } else {
          if !saveStatus.hasUnsavedChanges {
            ArticlePublicationStatusView(
              store: store, selectedDraftID: draftID,
              statusIdentifier: "markdown-save-publication-status")
          }
          Text("发布进度请在右侧“发布检查”中查看。")
            .font(.workbenchBody)
            .foregroundStyle(.workbenchSecondary)
        }
        if let versionHistory, versionHistory.draftID == draftID {
          Button {
            isDetailPresented = false
            versionHistory.open()
          } label: {
            Label("历史版本", systemImage: "clock.arrow.circlepath")
          }
          .accessibilityIdentifier("markdown-save-version-history")
        }
        if let draft = store.draft(for: draftID), !draft.isGeneralDraft {
          let markdownPath = store.profile(for: draft).markdownPath(for: draft)
          HStack(spacing: WorkbenchSpacing.control) {
            Text(markdownPath)
              .font(.workbenchMetadata.monospaced())
              .foregroundStyle(.workbenchSecondary)
              .textSelection(.enabled)
            Spacer(minLength: 0)
            WorkbenchFeedbackButton {
              ClipboardWriter.copy(
                markdownPath, successMessage: String(localized: "已复制相对路径。"),
                announce: EditorAccessibilityAnnouncementCenter.announce
              ) { _ in }
            } label: { feedback in
              Label {
                WorkbenchFeedbackText(
                  text: feedback.succeeded ? String(localized: "已复制") : String(localized: "复制路径"),
                  widthReference: "复制路径")
              } icon: {
                WorkbenchCopyIcon(feedback: feedback)
              }
              .foregroundStyle(feedback.succeeded ? WorkbenchTheme.success : Color.primary)
            }
            .id(markdownPath)
            .buttonStyle(.borderless)
            .font(.workbenchMetadata)
            .accessibilityIdentifier("markdown-save-status-copy-path")
          }
        }
      }
      .padding(WorkbenchSpacing.content)
      .frame(width: 340, alignment: .leading)
      .accessibilityIdentifier("markdown-editor-save-details")
    }
    .onChange(of: draftID) { _, updatedDraftID in
      isDetailPresented = false
      saveStatus.trackDraft(updatedDraftID)
    }
  }
}
