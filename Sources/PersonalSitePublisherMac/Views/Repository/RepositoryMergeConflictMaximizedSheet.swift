import PublishingGitCore
import PublishingMarkdownCore
import SwiftUI

struct RepositoryMergeMaximizedSheet: View {
  @Environment(\.dismiss) private var dismiss
  let conflict: RepositoryMergeConflict
  @Binding var layoutMode: ConflictViewLayoutMode
  @Binding var dualColumnSource: DualColumnSource
  @Binding var semanticDraft: RepositoryMergeConflictSemanticDraft
  let resolvingPath: String?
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
      Divider()
      sheetFooter
    }
    .frame(minWidth: 960, idealWidth: 1100, minHeight: 640, idealHeight: 780)
    .accessibilityLabel("最大化冲突合并窗口")
    .sheet(item: $baseSheetConflict) { item in
      RepositoryMergeBaseSheet(path: item.repositoryPath, baseContent: item.base)
    }
  }

  private var sheetHeader: some View {
    HStack {
      VStack(alignment: .leading, spacing: 3) {
        Label("冲突合并 - \(conflict.repositoryPath)", systemImage: "arrow.left.arrow.right.square")
          .font(.workbenchHeadline)
        Text("在此独立大窗口中比对并编辑最终合并内容。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      Spacer()
      Picker("视图模式", selection: $layoutMode) {
        ForEach(ConflictViewLayoutMode.allCases) { mode in
          Text(mode.titleKey).tag(mode)
        }
      }
      .pickerStyle(.segmented)
      .frame(maxWidth: 180)
      Button("关闭") { dismiss() }
        .keyboardShortcut(.cancelAction)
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
    HStack {
      Button {
        baseSheetConflict = conflict
      } label: {
        Label("查看共同基线", systemImage: "arrow.triangle.branch")
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      Spacer()
      Button {
        onResolve()
        dismiss()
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
