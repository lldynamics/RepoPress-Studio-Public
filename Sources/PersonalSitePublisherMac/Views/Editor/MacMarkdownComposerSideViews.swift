import Combine
import Foundation
import PublishingWorkbenchCore
import SwiftUI

struct MarkdownShortcutHelpPanel: View {
  @WorkspaceModuleVisibilityStorage private var moduleVisibility
  @Environment(\.dismiss) private var dismiss
  @State private var searchText = ""

  private var shortcutGroups: [(String, [(String, String)])] {
    var groups: [(String, [(String, String)])] = [
      (
        String(localized: "工作区与窗口"),
        moduleVisibility.primarySections.map {
          (WorkspaceNavigationRouteDescriptor.title(for: $0), $0.keyboardShortcutLabel)
        } + [
          (String(localized: "命令面板与快速打开"), "⇧⌘K"),
          (String(localized: "任务中心"), "⌥⌘L"),
          (String(localized: "搜索文章"), "⌥⌘F"),
          (String(localized: "专注模式"), "⇧⌘F"),
          (String(localized: "显示或隐藏侧栏"), "⌃⌘S"),
          (String(localized: "显示或隐藏详情栏"), "⌥⌘I"),
          (String(localized: "发布这篇…"), "⌥⌘P"),
          (String(localized: "查看快捷键说明"), "⌥⌘/"),
        ]
      ),
      (
        String(localized: "焦点导航"),
        [
          (String(localized: "移到下一个控件"), "⌃⇥"),
          (String(localized: "移到上一个控件"), "⌃⇧⇥"),
        ]
      ),
      (
        String(localized: "编辑"),
        [
          (String(localized: "查找"), "⌘F"),
          (String(localized: "查找下一个"), "⌘G"),
          (String(localized: "查找上一个"), "⇧⌘G"),
          (String(localized: "查找栏下一个 / 上一个"), "↩ / ⇧↩"),
          (String(localized: "关闭查找栏"), "Esc"),
          (String(localized: "替换当前"), String(localized: "查找栏“替换”")),
          (String(localized: "全部替换"), "⌥⌘E"),
          (String(localized: "插入图片"), "⇧⌘I"),
          (String(localized: "模板与片段"), "⌥⌘S"),
          (String(localized: "文章大纲"), "⌥⌘O"),
          (String(localized: "折叠/展开当前章节"), "⌥⌘["),
          (String(localized: "文章版本历史"), "⌃⌥⌘H"),
          (String(localized: "跳转到行"), "⌘L"),
          (String(localized: "文章后退"), "⌘["),
          (String(localized: "文章前进"), "⌘]"),
          (String(localized: "粘贴 URL 为链接"), String(localized: "选中文字后按 ⌘V")),
          (String(localized: "粘贴 CSV/TSV 转表格"), String(localized: "至少两行两列，按 ⌘V")),
          (String(localized: "粘贴截图"), "⌘V"),
          (String(localized: "双文档同步滚动"), String(localized: "并排对照 → 同步滚动")),
        ]
      ),
      (
        String(localized: "Markdown 智能编辑"),
        [
          (String(localized: "加粗"), "⌘B"),
          (String(localized: "斜体"), "⌘I"),
          (String(localized: "删除线"), "⇧⌘X"),
          (String(localized: "行内代码"), "⌘E"),
          (String(localized: "插入链接"), "⌘K"),
          (String(localized: "清除格式"), "⌘\\"),
          (String(localized: "一级标题"), "⌥⌘1"),
          (String(localized: "二级标题"), "⌥⌘2"),
          (String(localized: "三级标题"), "⌥⌘3"),
          (String(localized: "有序列表"), "⇧⌘7"),
          (String(localized: "无序列表"), "⇧⌘8"),
          (String(localized: "引用块"), "⇧⌘."),
          (String(localized: "上移当前行"), "⌃⇧↑"),
          (String(localized: "下移当前行"), "⌃⇧↓"),
          (String(localized: "向下复制当前行"), "⇧⌥↓"),
          (String(localized: "删除当前行"), "⌃⇧K"),
          (String(localized: "切换注释"), "⌘/"),
          (String(localized: "续写列表或引用"), "Return"),
          (String(localized: "退出空列表项"), String(localized: "空项再按 Return")),
          (String(localized: "增加列表层级"), "⇥"),
          (String(localized: "减少列表层级"), "⇧⇥"),
          (String(localized: "表格、代码、图片、脚注补全"), String(localized: "/表格、/代码、/图片、/脚注")),
          (String(localized: "文章链接补全"), String(localized: "[[文章]]")),
          (String(localized: "代码语言补全"), "```swift"),
        ]
      ),
    ]
    groups.append(
      (
        String(localized: "AI 与工具"),
        [
          (String(localized: "请求 AI 续写"), "⌥\\"),
          (String(localized: "按词采纳 AI 续写"), "⌥→"),
          (String(localized: "按句采纳 AI 续写"), "⌥↓"),
          (String(localized: "采纳 AI 续写"), "⇥"),
          (String(localized: "丢弃 AI 续写"), "Esc"),
          (String(localized: "改写选中文本"), "⌥⌘R"),
          (String(localized: "打开 AI 助手"), "⌥⌘A"),
          (String(localized: "复制上下文 Prompt"), String(localized: "AI > 复制上下文 Prompt")),
        ]
      )
    )
    groups.append(
      (
        String(localized: "AI 修改审阅（聚焦“键盘审阅”时）"),
        [
          (String(localized: "上一个"), "K"),
          (String(localized: "下一个"), "J"),
          (String(localized: "选择应用"), "Y"),
          (String(localized: "取消选择"), "N"),
          (String(localized: "应用所选修改"), "⌘↩"),
          (String(localized: "退出"), "Esc"),
        ]
      )
    )
    groups.append(
      (
        String(localized: "RSS 阅读"),
        [
          (String(localized: "上一条 RSS 文章"), "⌃⌘←"),
          (String(localized: "下一条 RSS 文章"), "⌃⌘→"),
          (String(localized: "收藏/取消收藏 RSS 文章"), "⌃⌘B"),
        ]
      )
    )
    return groups
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(.workbenchSecondary)
          TextField("搜索命令或按键", text: $searchText)
            .textFieldStyle(.plain)
            .accessibilityLabel("搜索命令或按键")
            .accessibilityIdentifier("markdown-shortcut-search")
          if !searchText.isEmpty {
            Button {
              searchText = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.workbenchSecondary)
            .accessibilityLabel("清除快捷键搜索")
          }
        }
        .padding(WorkbenchSpacing.card)

        Divider()

        if filteredShortcutGroups.isEmpty {
          EmptyStateView(
            title: "没有匹配的快捷键",
            message: "请尝试其他命令名称或按键关键词。",
            systemImage: "magnifyingglass",
            density: .compactPane
          )
        } else {
          Form {
            ForEach(filteredShortcutGroups.indices, id: \.self) { groupIndex in
              let group = filteredShortcutGroups[groupIndex]
              Section(group.0) {
                ForEach(group.1.indices, id: \.self) { row in
                  let shortcut = group.1[row]
                  HStack {
                    Text(shortcut.0)
                      .font(.workbenchBody)
                    Spacer()
                    Text(shortcut.1)
                      .font(.workbenchBody.monospacedDigit())
                      .foregroundStyle(.workbenchSecondary)
                  }
                }
              }
            }
          }
          .formStyle(.grouped)
        }
      }
      .navigationTitle("快捷键说明")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭") {
            dismiss()
          }
        }
      }
    }
    .frame(minWidth: 430, idealWidth: 520, minHeight: 360, idealHeight: 560)
  }

  private var filteredShortcutGroups: [(String, [(String, String)])] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return shortcutGroups }
    return shortcutGroups.compactMap { group in
      let rows = group.1.filter {
        group.0.localizedCaseInsensitiveContains(query)
          || $0.0.localizedCaseInsensitiveContains(query)
          || $0.1.localizedCaseInsensitiveContains(query)
      }
      return rows.isEmpty ? nil : (group.0, rows)
    }
  }
}

/// Keeps persistence-state invalidation inside the title area instead of
/// rebuilding and remeasuring the complete adaptive toolbar.
struct MacMarkdownEditorTitleArea: View {
  @Binding var title: String
  let focusRequestID: UUID?
  let draftID: UUID
  let markdownPath: String
  let articleInformationToggle: MacMarkdownArticleInformationToggle?
  @StateObject private var metadata: MarkdownArticleHeaderMetadataState
  @StateObject private var saveStatus: WorkbenchMarkdownEditorSaveStatusFeatureFacade

  @FocusState private var isTitleFocused: Bool

  init(
    title: Binding<String>,
    focusRequestID: UUID?,
    store: WorkbenchStore,
    draftID: UUID,
    markdownPath: String,
    articleInformationToggle: MacMarkdownArticleInformationToggle?
  ) {
    _title = title
    self.focusRequestID = focusRequestID
    self.draftID = draftID
    self.markdownPath = markdownPath
    self.articleInformationToggle = articleInformationToggle
    _metadata = StateObject(
      wrappedValue: MarkdownArticleHeaderMetadataState(store: store, draftID: draftID)
    )
    _saveStatus = StateObject(
      wrappedValue: WorkbenchMarkdownEditorSaveStatusFeatureFacade(
        store: store,
        draftID: draftID
      )
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(alignment: .firstTextBaseline, spacing: WorkbenchSpacing.control) {
        titleField
        Image(systemName: metadata.value.articleState.systemImage)
          .font(.workbenchBody)
          .foregroundStyle(metadata.value.statusColor)
          .help(
            metadata.value.isGeneralDraft ? String(localized: "未绑定站点") : metadata.value.statusTitle
          )
          .accessibilityLabel("文章状态")
          .accessibilityValue(metadata.value.statusTitle)
          .accessibilityIdentifier("markdown-article-status")
        if let path = metadata.value.relativePath {
          InteractiveBreadcrumbView(markdownPath: path, fileURL: metadata.value.fileURL)
            .fixedSize()
        }
        articleInformationToggle
      }

      if let failure = saveStatus.saveFailure {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Label(
            failure.scope == .project ? String(localized: "项目保存失败") : String(localized: "保存到软件失败"),
            systemImage: "exclamationmark.triangle.fill"
          )
          .font(.workbenchMetadata.weight(.semibold))
          .foregroundStyle(WorkbenchTheme.warning)

          Text(failure.message)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(2)
            .help(failure.message)

          if failure.canRetry {
            Button("重试") {
              saveStatus.retrySave()
            }
            .controlSize(.small)
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("markdown-editor-save-failure")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onChange(of: draftID) { _, updatedDraftID in
      metadata.trackDraft(updatedDraftID)
      saveStatus.trackDraft(updatedDraftID)
    }
  }

  private var titleField: some View {
    TextField(
      "文章标题",
      text: Binding(
        get: { title },
        set: { value in
          // The field may wrap visually, while article metadata remains a single title.
          title = value.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        }
      ),
      prompt: Text("未命名文章").italic().foregroundStyle(.workbenchSecondary),
      axis: .vertical
    )
    .textFieldStyle(.plain)
    .labelsHidden()
    .focused($isTitleFocused)
    .onChange(of: focusRequestID) { _, requestID in
      if requestID != nil { isTitleFocused = true }
    }
    .font(.workbenchLargeTitle.weight(.bold))
    // Unsaved state is shown by the save-status control; recoloring the
    // title duplicated it and made the heading flicker while typing.
    .accessibilityLabel("文章标题")
    .accessibilityIdentifier("markdown-article-title")
    // Keep the editable field's native value, including spaces during input.
    .lineLimit(1...3)
    .help(title.nilIfEmpty ?? String(localized: "未命名文章"))
  }
}

/// A value projection keeps body edits and unrelated articles from invalidating
/// the header. Paths are derived from the article's owner, not the active site.
struct MarkdownArticleHeaderMetadata: Equatable {
  let status: DraftStatus
  let articleState: ArticleState
  let isGeneralDraft: Bool
  let relativePath: String?
  let fileURL: URL?

  init(draft: ArticleDraft?, profile: SiteProfile?) {
    status = draft?.status ?? .draft
    articleState = draft?.articleState ?? .localOnly
    isGeneralDraft = draft?.isGeneralDraft ?? true
    if let draft, !draft.isGeneralDraft, let profile, profile.id == draft.siteProfileID {
      relativePath = draft.repositoryPath?.nilIfEmpty ?? profile.markdownPath(for: draft)
      // An unbound article only has a proposed path; Finder must not pretend
      // it is already saved to a file in the repository.
      fileURL = draft.repositoryPath.flatMap {
        Self.fileURL(for: $0, under: profile.localRepositoryRootURL)
      }
    } else {
      relativePath = nil
      fileURL = nil
    }
  }

  var statusTitle: String {
    articleState.workbenchLocalizedDisplayName
  }

  var statusColor: Color {
    switch articleState {
    case .draft: WorkbenchTheme.neutral
    case .ready: WorkbenchTheme.info
    case .published: WorkbenchTheme.success
    case .localOnly: WorkbenchTheme.neutral
    }
  }

  private static func fileURL(for relativePath: String, under folder: URL?) -> URL? {
    guard let folder, !relativePath.isEmpty, !relativePath.hasPrefix("/") else { return nil }
    let root = folder.standardizedFileURL
    let candidate = root.appendingPathComponent(relativePath).standardizedFileURL
    guard candidate.path.hasPrefix(root.path + "/") else { return nil }
    return candidate
  }
}

@MainActor
final class MarkdownArticleHeaderMetadataState: ObservableObject {
  @Published private(set) var value: MarkdownArticleHeaderMetadata
  private unowned let store: WorkbenchStore
  private var draftID: UUID
  private var cancellables = Set<AnyCancellable>()

  init(store: WorkbenchStore, draftID: UUID) {
    self.store = store
    self.draftID = draftID
    value = Self.project(store: store, draftID: draftID)
    // Observe public revision/profile signals, not the broad root store.
    // The editor metadata facade omits external-source-only changes and
    // general drafts can belong to a folder on an inactive site.
    store.$draftMutationRevision.map { _ in () }
      .merge(with: store.publishStatus.objectWillChange.map { _ in () })
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self else { return }
        let updated = Self.project(store: self.store, draftID: self.draftID)
        guard self.value != updated else { return }
        self.value = updated
      }
      .store(in: &cancellables)
  }

  func trackDraft(_ draftID: UUID) {
    guard self.draftID != draftID else { return }
    self.draftID = draftID
    value = Self.project(store: store, draftID: draftID)
  }

  private static func project(store: WorkbenchStore, draftID: UUID) -> MarkdownArticleHeaderMetadata
  {
    project(drafts: store.drafts, profiles: store.profiles, draftID: draftID)
  }

  private static func project(drafts: [ArticleDraft], profiles: [SiteProfile], draftID: UUID?)
    -> MarkdownArticleHeaderMetadata
  {
    let draft = drafts.first { $0.id == draftID }
    let profile = profiles.first { $0.id == draft?.siteProfileID }
    return MarkdownArticleHeaderMetadata(draft: draft, profile: profile)
  }
}

struct MacMarkdownPublishAssetPickerPopover: View {
  @Binding var selectedAssets: Set<AIPublishingAssetKind>
  let isGenerationEnabled: Bool
  let onGenerate: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("选择发布资产")
          .font(.workbenchHeadline)
        Text("勾选后一次生成所选资产。")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      }

      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(AIPublishingAssetKind.allCases) { asset in
            Toggle(asset.localizedDisplayName, isOn: selectionBinding(for: asset))
          }
        }
      }
      .frame(maxHeight: 280)

      HStack {
        Text("已选择 \(selectedAssets.count) 项")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Spacer()
        Button("生成所选资产") {
          onGenerate()
        }
        .workbenchProminentActionStyle()
        .disabled(selectedAssets.isEmpty || !isGenerationEnabled)
        .keyboardShortcut(.defaultAction)
      }
    }
    .padding(WorkbenchSpacing.content)
    .frame(width: 320, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("选择发布资产")
    .accessibilityIdentifier("ai-publish-asset-picker")
  }

  private func selectionBinding(for asset: AIPublishingAssetKind) -> Binding<Bool> {
    Binding(
      get: { selectedAssets.contains(asset) },
      set: { isSelected in
        if isSelected {
          selectedAssets.insert(asset)
        } else {
          selectedAssets.remove(asset)
        }
      }
    )
  }
}

extension MacMarkdownEditorToolbar {
  func selectionAIActionButton(
    _ capability: AIPublishingDefaultCapability,
    kind: AIPublishingActionKind
  ) -> some View {
    let availability = actions.selectionAvailability(for: kind)
    return Button {
      actions.onPerformSelectionAIAction(kind)
    } label: {
      Label(
        capability == .translate ? kind.localizedDisplayName : capability.localizedDisplayName,
        systemImage: capability.systemImage
      )
    }
    .disabled(!availability.isEnabled)
    .help(availability.unavailableReason ?? capability.localizedDisplayName)
  }
}
