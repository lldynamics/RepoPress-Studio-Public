import AppKit
import PublishingGitCore
import PublishingMarkdownCore
import SwiftUI

struct RepositoryMergeMaximizedSheet: View {
  @Environment(\.dismiss) private var dismiss
  let conflict: RepositoryMergeConflict
  var conflictCount: Int = 1
  @Binding var layoutMode: ConflictViewLayoutMode
  @Binding var dualColumnSource: DualColumnSource
  @Binding var semanticDraft: RepositoryMergeConflictSemanticDraft
  let resolvingPath: String?
  var feedbackMessage: String? = nil
  var feedbackSeverity: AccessibleStatusSeverity = .info
  var onStepConflict: ((Int) -> Void)? = nil
  let onChoose: (RepositoryMergeConflictDraftChoice) -> Void
  let onChooseDeletion: () -> Void
  let onResolve: () -> Void
  @State private var baseSheetConflict: RepositoryMergeConflict?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      sheetHeader
      Divider()
      mergeWorkspace
      RepositoryMergeQuickChoiceBar(
        conflict: conflict,
        isDeletionSelected: semanticDraft.isDeletionSelected,
        choose: onChoose,
        chooseDeletion: onChooseDeletion
      )
      .padding(.horizontal, WorkbenchSpacing.content)
      .padding(.bottom, WorkbenchSpacing.card)
      if let feedbackMessage {
        AccessibleStatusMessage(
          message: feedbackMessage,
          severity: feedbackSeverity,
          announcesNonUrgentStatus: true
        )
        .font(.workbenchMetadata)
        .padding(.horizontal, WorkbenchSpacing.content)
        .padding(.bottom, WorkbenchSpacing.card)
      }
      Divider()
      sheetFooter
    }
    .frame(minWidth: 960, idealWidth: 1100, minHeight: 640, idealHeight: 780)
    .onExitCommand {
      if resolvingPath == nil {
        dismiss()
      }
    }
    .accessibilityLabel("最大化冲突合并窗口")
    .sheet(item: $baseSheetConflict) { item in
      RepositoryMergeBaseSheet(path: item.repositoryPath, baseContent: item.base)
    }
  }

  private var sheetHeader: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      VStack(alignment: .leading, spacing: 3) {
        Label("冲突合并 - \(conflict.repositoryPath)", systemImage: "arrow.left.arrow.right.square")
          .font(.workbenchHeadline)
          .workbenchTruncatedIdentity(conflict.repositoryPath)
        Text("在此独立大窗口中比对并编辑最终合并内容。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      Spacer()
      if conflictCount > 1, let onStepConflict {
        Button {
          onStepConflict(-1)
        } label: {
          Image(systemName: "chevron.left")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(resolvingPath != nil)
        .help(String(localized: "上一个冲突文件"))
        .accessibilityLabel("上一个冲突文件")

        Button {
          onStepConflict(1)
        } label: {
          Image(systemName: "chevron.right")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(resolvingPath != nil)
        .help(String(localized: "下一个冲突文件"))
        .accessibilityLabel("下一个冲突文件")
      }
      if semanticDraft.mode != .semantic {
        Picker("视图模式", selection: $layoutMode) {
          ForEach(ConflictViewLayoutMode.allCases) { mode in
            Text(mode.titleKey).tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 180)
      }
      Button("关闭") { dismiss() }
        .keyboardShortcut(.cancelAction)
        .disabled(resolvingPath != nil)
    }
    .padding(WorkbenchSpacing.content)
  }

  @ViewBuilder
  private var mergeWorkspace: some View {
    if semanticDraft.mode == .semantic {
      ScrollView {
        RepositoryMergeConflictSemanticWorkspace(
          state: semanticDraft,
          isDisabled: resolvingPath != nil,
          selectMode: selectMode,
          selectFrontMatterChoice: { id, choice in
            selectFrontMatterChoice(choice, conflictID: id)
          },
          selectBodyChoice: { id, choice in selectBodyChoice(choice, conflictID: id) },
          copySemanticResultToSource: copySemanticResultToSource
        )
        .padding(WorkbenchSpacing.content)
      }
    } else {
      sourceWorkspace
    }
  }

  private var sourceWorkspace: some View {
    VStack(spacing: WorkbenchSpacing.card) {
      sourceModeSelector
      sourceComparison
    }
    .padding(WorkbenchSpacing.content)
    .frame(maxHeight: .infinity)
  }

  @ViewBuilder
  private var sourceComparison: some View {
    if layoutMode == .threeWay {
      HStack(alignment: .top, spacing: WorkbenchSpacing.card) {
        columnBox(
          title: "本地版本 (Ours)",
          subtitle: "Git stage 2",
          content: conflict.ours.displayText
        )
        columnBox(
          title: "远程版本 (Theirs)",
          subtitle: "Git stage 3",
          content: conflict.theirs.displayText
        )
        editorBox
      }
    } else {
      HStack(alignment: .top, spacing: WorkbenchSpacing.card) {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
          Picker("对比源版本", selection: $dualColumnSource) {
            ForEach(DualColumnSource.allCases) { source in
              Text(source.titleKey).tag(source)
            }
          }
          .pickerStyle(.segmented)
          columnBox(
            title: "参考源版本",
            subtitle: dualColumnSource.titleKey,
            content: dualColumnSourceText
          )
        }
        editorBox
      }
    }
  }

  private var dualColumnSourceText: String {
    switch dualColumnSource {
    case .ours: conflict.ours.displayText
    case .theirs: conflict.theirs.displayText
    case .base: conflict.base.displayText
    }
  }

  private var sheetFooter: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Button {
        baseSheetConflict = conflict
      } label: {
        Label("查看共同基线", systemImage: "arrow.triangle.branch")
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      if resolvingPath != nil {
        ProgressView()
          .controlSize(.small)
      }
      Spacer()
      Button("取消") {
        dismiss()
      }
      .disabled(resolvingPath != nil)
      Button {
        onResolve()
      } label: {
        RepositoryMergeApplyActionLabel(isDeletion: semanticDraft.isDeletionSelected)
      }
      .workbenchProminentActionStyle()
      .tint(semanticDraft.isDeletionSelected ? WorkbenchTheme.risk : nil)
      .disabled(!semanticDraft.canApply || resolvingPath != nil)
      .help(resolveHelpText)
    }
    .padding(WorkbenchSpacing.content)
  }

  private var resolveHelpText: String {
    if semanticDraft.canApply {
      return semanticDraft.isDeletionSelected
        ? String(localized: "删除该冲突文件并执行 git rm")
        : String(localized: "写入已审阅的最终版本并执行 git add")
    }
    if semanticDraft.snapshot.conflict.resolutionExpectation == nil {
      return String(localized: "冲突快照不完整，请重新扫描后再处理")
    }
    if let document = semanticDraft.resolvedDocument,
      RepositoryMergeConflictPolicy.containsConflictMarkers(document)
    {
      return String(localized: "请先清除所有 Git 冲突标记")
    }
    return String(localized: "请先完成逐块选择或确认完整源码")
  }

  private func columnBox(
    title: LocalizedStringKey,
    subtitle: LocalizedStringKey,
    content: String
  ) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      Text(title)
        .font(.workbenchBody.weight(.semibold))
      Text(subtitle)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      ScrollView {
        Text(verbatim: content)
          .font(.workbenchBody.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .topLeading)
          .padding(WorkbenchSpacing.control)
      }
      .background(
        WorkbenchBackgroundStyle.control,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
  }

  private var editorBox: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      Text("最终合并版")
        .font(.workbenchBody.weight(.semibold))
      Text("仅此列可编辑")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      TextEditor(text: sourceBinding)
        .font(.workbenchBody.monospaced())
        .scrollContentBackground(.hidden)
        .padding(WorkbenchSpacing.icon)
        .background(
          WorkbenchBackgroundStyle.control,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )
        .disabled(!conflict.canResolve)
        .accessibilityLabel("全屏最终合并版编辑区")
        .accessibilityIdentifier("repository-merge-maximized-final-editor")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
  }

  private var sourceModeSelector: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Button {
          selectMode(.semantic)
        } label: {
          Label("逐块协调", systemImage: "rectangle.split.2x1")
        }
        .buttonStyle(.bordered)
        .disabled(!semanticDraft.canUseSemanticMode || resolvingPath != nil)
        Spacer()
        if semanticDraft.sourceReviewed {
          Label("完整源码已确认", systemImage: "checkmark.circle.fill")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(WorkbenchTheme.success)
        } else {
          Button("确认源码已协调") { confirmSource() }
            .buttonStyle(.bordered)
            .disabled(resolvingPath != nil || !conflict.canResolve)
        }
      }
      if let reason = semanticDraft.semanticUnavailableReason {
        RepositoryMergeConflictSemanticUnavailableBanner(reason: reason)
      }
    }
  }

  private var sourceBinding: Binding<String> {
    Binding(
      get: { semanticDraft.sourceDraft },
      set: { updatedSource in
        semanticDraft.updateSourceDraft(updatedSource)
      }
    )
  }

  private func selectMode(_ mode: RepositoryMergeConflictSemanticMode) {
    semanticDraft.selectMode(mode)
  }

  private func selectFrontMatterChoice(
    _ choice: MarkdownThreeWayMergeFieldChoice,
    conflictID: String
  ) {
    semanticDraft.selectFrontMatterChoice(choice, conflictID: conflictID)
  }

  private func selectBodyChoice(_ choice: MarkdownThreeWayMergeBodyChoice, conflictID: Int) {
    semanticDraft.selectBodyChoice(choice, conflictID: conflictID)
  }

  private func confirmSource() {
    semanticDraft.confirmSourceDraft()
  }

  private func copySemanticResultToSource() {
    semanticDraft.copySemanticResultToSource()
  }
}

struct RepositoryMergeQuickChoiceBar: View {
  let conflict: RepositoryMergeConflict
  let isDeletionSelected: Bool
  let choose: (RepositoryMergeConflictDraftChoice) -> Void
  let chooseDeletion: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) { buttons }
        VStack(spacing: 8) { buttons }
      }
      if isDeletionSelected {
        Label("已选择删除作为最终结果；尚未删除或暂存。", systemImage: "trash.circle.fill")
          .font(.workbenchMetadata.weight(.semibold))
          .foregroundStyle(WorkbenchTheme.risk)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("冲突快捷选择")
  }

  @ViewBuilder
  private var buttons: some View {
    choiceButton(
      title: "保留我的修改",
      systemImage: "person.crop.circle.badge.checkmark",
      choice: .ours
    )
    choiceButton(
      title: "使用远端版本",
      systemImage: "cloud.badge.checkmark",
      choice: .theirs
    )
    if conflict.canResolveByDeleting {
      deletionButton
    }
  }

  private var deletionButton: some View {
    Button {
      chooseDeletion()
    } label: {
      deletionLabel
    }
    .buttonStyle(.bordered)
    .controlSize(.large)
    .tint(isDeletionSelected ? WorkbenchTheme.risk : nil)
    .accessibilityIdentifier("repository-merge-choose-delete")
    .help("只选择删除作为最终结果；点击应用前不会执行 git rm。")
  }

  @ViewBuilder
  private var deletionLabel: some View {
    let stages = Set(conflict.stageEntries.map(\.stage))
    if stages.contains(.ours) {
      Label(
        "接受远端删除",
        systemImage: isDeletionSelected ? "checkmark.circle.fill" : "trash"
      )
      .frame(maxWidth: .infinity, minHeight: 28)
    } else {
      Label(
        "保留我的删除",
        systemImage: isDeletionSelected ? "checkmark.circle.fill" : "trash"
      )
      .frame(maxWidth: .infinity, minHeight: 28)
    }
  }

  private func choiceButton(
    title: LocalizedStringKey,
    systemImage: String,
    choice: RepositoryMergeConflictDraftChoice
  ) -> some View {
    Button {
      choose(choice)
    } label: {
      Label(title, systemImage: systemImage)
        .frame(maxWidth: .infinity, minHeight: 28)
    }
    .buttonStyle(.bordered)
    .controlSize(.large)
    .disabled(
      !conflict.canResolve
        || RepositoryMergeConflictDraftPolicy.preparedText(for: choice, conflict: conflict) == nil
    )
    .accessibilityIdentifier(accessibilityIdentifier(for: choice))
    .help(
      !conflict.canResolve
        || RepositoryMergeConflictDraftPolicy.preparedText(for: choice, conflict: conflict) == nil
        ? String(localized: "该版本不是可安全编辑的文本；不会将删除语义改成空文件。")
        : String(localized: "只准备最终内容，不会写入或暂存。")
    )
  }

  private func accessibilityIdentifier(
    for choice: RepositoryMergeConflictDraftChoice
  ) -> String {
    switch choice {
    case .ours: return "repository-merge-choose-ours"
    case .theirs: return "repository-merge-choose-theirs"
    case .manualMerge: return "repository-merge-choose-both"
    }
  }
}

struct RepositoryMergeBaseSheet: View {
  @Environment(\.dismiss) private var dismiss
  let path: String
  let baseContent: RepositoryMergeConflictContent
  @State private var copyFeedback = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Label("共同基线（stage 1）- \(path)", systemImage: "arrow.triangle.branch")
          .font(.workbenchHeadline)
        Spacer()
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(baseContent.displayText, forType: .string)
          copyFeedback = true
          Task {
            do {
              try await Task.sleep(nanoseconds: 2_000_000_000)
            } catch {
              return
            }
            copyFeedback = false
          }
        } label: {
          Label(
            copyFeedback ? "已复制" : "复制全文",
            systemImage: copyFeedback ? "checkmark" : "doc.on.doc"
          )
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        Button("关闭") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      .padding(WorkbenchSpacing.content)

      Divider()

      ScrollView {
        Text(verbatim: baseContent.displayText)
          .font(.workbenchBody.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .topLeading)
          .padding(WorkbenchSpacing.content)
      }
      .background(WorkbenchBackgroundStyle.control)
    }
    .frame(minWidth: 700, idealWidth: 840, minHeight: 500, idealHeight: 650)
    .onExitCommand { dismiss() }
    .accessibilityLabel("共同基线查看窗口")
  }
}

struct RepositoryMergeApplyActionLabel: View {
  let isDeletion: Bool

  @ViewBuilder
  var body: some View {
    if isDeletion {
      Label("应用删除并暂存", systemImage: "trash")
    } else {
      Label("应用最终版本并暂存", systemImage: "checkmark.circle")
    }
  }
}
