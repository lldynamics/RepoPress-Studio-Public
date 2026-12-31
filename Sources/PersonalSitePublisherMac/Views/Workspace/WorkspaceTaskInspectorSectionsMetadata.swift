import AppKit
import PublishingDomainContracts
import PublishingWorkbenchCore
import SwiftUI

struct WorkspaceTaskMetadataSection: View {
  @Binding var draft: ArticleDraft
  @Binding private var isAdvancedExpanded: Bool
  @ObservedObject private var summaryAI: WorkbenchMetadataSummaryFeatureFacade
  private let store: WorkbenchStore
  let tagSuggestions: [String]
  let categorySuggestions: [String]
  @StateObject private var articleInfoAssist = ArticleInfoAssistController()
  @State private var isAddingDraftToProject = false
  @State private var provenancePresentationCache = ArticleProvenancePresentationCache()
  @State private var slugText: String
  @State private var slugDraftID: UUID
  @State private var isSummaryAIUnavailablePresented = false
  @State private var isArticleInfoUnavailablePresented = false
  @State private var isWritingResourcesExpanded = false
  @FocusState private var isSlugFocused: Bool
  @Environment(\.openSettings) private var openSettings
  @Environment(\.settingsWorkspaceCommandAction) private var settingsWorkspaceCommandAction
  @Environment(\.workspaceWindowSession) private var workspaceWindowSession

  init(
    draft: Binding<ArticleDraft>,
    store: WorkbenchStore,
    tagSuggestions: [String],
    categorySuggestions: [String],
    isAdvancedExpanded: Binding<Bool>
  ) {
    _draft = draft
    _isAdvancedExpanded = isAdvancedExpanded
    self.store = store
    _summaryAI = ObservedObject(
      wrappedValue: WorkbenchMetadataSummaryFeatureFacade(store: store)
    )
    _slugText = State(initialValue: draft.wrappedValue.slug)
    _slugDraftID = State(initialValue: draft.wrappedValue.id)
    self.tagSuggestions = tagSuggestions
    self.categorySuggestions = categorySuggestions
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      ArticleStatePicker(draft: $draft, store: store)
        .id(PublishMetadataFieldAnchor.id(for: "draft"))
      TaxonomySuggestionField(
        title: "分类",
        addPrompt: "添加分类…",
        values: $draft.categories,
        suggestions: categorySuggestions
      )
      .id(draft.id)
      TaxonomySuggestionField(
        title: "标签",
        addPrompt: "添加标签…",
        values: $draft.tags,
        suggestions: tagSuggestions
      )
      .id(draft.id)
      .id(PublishMetadataFieldAnchor.id(for: "tags"))

      Divider()
      summaryField
        .id(PublishMetadataFieldAnchor.id(for: "summary"))
        .id(PublishMetadataFieldAnchor.id(for: "title"))
      if !store.privateContentDisplay(for: draft).isMasked {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          ArticleCoverPicker(draft: $draft) {
            store.scheduleImageWorkbenchCachesRefresh(for: draft, force: true)
          }
          ArticleShareCoverButton(draft: $draft, store: store)
        }
        .id(draft.id)
      }

      Divider()
      if remoteSyncState.hasSyncProblem {
        InspectorStatRow(
          title: "远端同步",
          value: remoteSyncState.localizedDisplayName,
          systemImage: remoteSyncState.systemImage
        )
      }
      InspectorDisclosureSection(
        String(localized: "发布与高级设置"), isExpanded: advancedExpansionBinding
      ) {
        if isAdvancedExpanded {
          advancedFields
        }
      }
      .accessibilityIdentifier("article-metadata-advanced")
      if !store.privateContentDisplay(for: draft).isMasked {
        InspectorDisclosureSection(
          String(localized: "写作与关联"), isExpanded: $isWritingResourcesExpanded
        ) {
          if isWritingResourcesExpanded { writingResources.id(draft.id) }
        }
        .accessibilityIdentifier("article-metadata-writing-resources")
      }
    }
    .background {
      ArticleInfoAssistSheetHost(
        controller: articleInfoAssist, store: store, isCurrentDraft: { draft.id == $0 })
    }
    .onChange(of: draft.id) { _, _ in
      articleInfoAssist.cancel()
      isWritingResourcesExpanded = false
      slugText = draft.slug
      slugDraftID = draft.id
    }
    .onChange(of: draft.slug) { _, currentSlug in
      if !isSlugFocused || !isAdvancedExpanded { slugText = currentSlug }
    }
    .onDisappear {
      // Folding the group must commit a focused Slug before its field is removed.
      commitSlugEdit()
      articleInfoAssist.cancel()
    }
  }

  private var writingResources: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      EditorialPlanningSection(draft: $draft, store: store)
      if ArticleLinkRecommendation.supports(draft, in: store.activeProfile) {
        Button("选择写作范例与提炼风格") {
          SettingsNavigation.present(
            destination: .ai(.writingStyle),
            workspaceAction: settingsWorkspaceCommandAction
          ) { openSettings() }
        }.buttonStyle(.link)
      }
      LocalArticleRecommendationSection(draft: draft, store: store)
      ArticleBacklinksSection(draft: draft, store: store)
    }
  }

  private var advancedExpansionBinding: Binding<Bool> {
    Binding(
      get: { isAdvancedExpanded },
      set: { expanded in
        if expanded {
          slugText = draft.slug
          slugDraftID = draft.id
        } else {
          commitSlugEdit()
        }
        isAdvancedExpanded = expanded
      }
    )
  }

  private var advancedFields: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      metadataField("发布时间") {
        DatePicker("发布时间", selection: $draft.date, displayedComponents: [.date, .hourAndMinute])
          .labelsHidden()
          .accessibilityLabel("文章发布时间")
          .accessibilityValue(draft.date.formatted(date: .abbreviated, time: .shortened))
      }
      .id(PublishMetadataFieldAnchor.id(for: "date"))
      if !draft.isGeneralDraft, draft.repositoryPath?.nilIfEmpty == nil {
        addDraftToProjectButton
      }
      if !draft.isGeneralDraft {
        metadataField("可见性") {
          Picker("可见性", selection: $draft.visibility) {
            ForEach(ArticleVisibility.allCases) { visibility in
              Label(visibility.localizedDisplayName, systemImage: visibility.systemImage)
                .tag(visibility)
            }
          }
          .labelsHidden()
          .accessibilityLabel("文章可见性")
          .accessibilityValue(draft.visibility.localizedDisplayName)
          .accessibilityIdentifier("article-visibility-picker")
          Text("私密文章仍可同步到仓库的私密目录；更改状态不会改变可见性。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      metadataField("固定链接（Slug）") {
        TextField("例如 my-article", text: $slugText)
          .textFieldStyle(.roundedBorder)
          .focused($isSlugFocused)
          .onSubmit(commitSlugEdit)
          .onChange(of: isSlugFocused) { wasFocused, isFocused in
            if wasFocused && !isFocused {
              commitSlugEdit()
            }
          }
          .accessibilityLabel("文章固定链接")
          .accessibilityValue(slugText.isEmpty ? String(localized: "未填写") : slugText)
        if !draft.pendingSlugRedirectPaths.isEmpty {
          Button {
            if let workspaceWindowSession {
              workspaceWindowSession.selectSection(.contentHealth) { store.selectSection($0) }
            } else {
              store.selectSection(.contentHealth)
            }
          } label: {
            Label(
              "已检测到旧地址，前往内容健康处理",
              systemImage: "arrow.triangle.branch"
            )
          }
          .buttonStyle(.link)
          .font(.workbenchMetadata)
          .accessibilityIdentifier("open-slug-change-resolution")
        }
      }
      .id(PublishMetadataFieldAnchor.id(for: "slug"))
      if SlugService.isFallbackSlug(draft.slug) {
        timestampSlugNotice
      }
      metadataField("作者") {
        TextField("多位作者用逗号分隔", text: authorsBinding)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel("文章作者")
          .accessibilityValue(
            draft.authors.isEmpty
              ? String(localized: "未填写") : draft.authors.joined(separator: "，"))
      }
      InspectorSection("创作信息") {
        metadataField("创作来源") {
          Label(
            selectedProvenance.localizedDisplayName, systemImage: selectedProvenance.systemImage
          )
          .font(.workbenchMetadata)
          .accessibilityLabel("文章创作来源")
          .accessibilityValue(selectedProvenance.localizedDisplayName)
        }
      }

      TranslationCreationSection(draft: draft, store: store)
      if let link = draft.translationLink {
        InspectorSection("状态与归属") {
          TranslationRelationshipSection(draft: $draft, store: store, link: link)
        }
      }
      ArticlePublishReminderSection(reminderAt: $draft.publishReminderAt, draftID: $draft.id)
    }
  }

  private var timestampSlugNotice: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
      Label("Slug 使用时间戳", systemImage: "link")
        .font(.workbenchMetadata.weight(.medium))
      Text(verbatim: draft.slug)
        .font(.workbenchMetadata.monospaced())
        .textSelection(.enabled)
      Text("可用标题生成更易读的网址，也可以保留此网址发布。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      Button("用标题生成") {
        commitSlugEdit()
        guard SlugService.isFallbackSlug(draft.slug), let slug = suggestedTitleSlug else { return }
        slugText = slug
        draft.slug = slug
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .disabled(suggestedTitleSlug == nil)
      .accessibilityIdentifier("article-generate-slug-from-title")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("article-timestamp-slug-notice")
  }

  private var suggestedTitleSlug: String? {
    guard !draft.title.trimmedForPublishing.isEmpty else { return nil }
    let slug = SlugService.slug(from: draft.title)
    return SlugService.isFallbackSlug(slug) || slug == draft.slug ? nil : slug
  }

  private var selectedProvenance: ArticleProvenance {
    provenancePresentationCache.provenance(
      draftID: draft.id,
      tags: draft.tags,
      bodyMarkdown: draft.bodyMarkdown
    ) {
      ArticleProvenanceService().provenance(for: draft)
    }
  }

  private func commitSlugEdit() {
    guard slugDraftID == draft.id, slugText != draft.slug else { return }
    draft.slug = slugText
  }

  private var addDraftToProjectButton: some View {
    Button {
      addDraftToProject()
    } label: {
      if isAddingDraftToProject {
        HStack(spacing: 6) {
          ProgressView()
            .controlSize(.small)
          Text("正在加入项目")
        }
      } else {
        Label("加入站点项目", systemImage: "folder.badge.plus")
      }
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
    .disabled(isAddingDraftToProject)
    .help("确认后才创建项目 Markdown；以后编辑会自动保存到该文件。")
    .accessibilityIdentifier("metadata-add-draft-to-project")
  }

  private var remoteSyncState: DraftRepositorySyncState {
    draft.repositorySyncState(for: store.profile(for: draft))
  }
  private func addDraftToProject() {
    guard !isAddingDraftToProject else { return }
    let draftID = draft.id
    isAddingDraftToProject = true
    Task { @MainActor in
      _ = await store.writeSiteDraftToProject(draftID: draftID)
      if let latest = store.drafts.first(where: { $0.id == draftID }) {
        draft = latest
      }
      isAddingDraftToProject = false
    }
  }

  private var summaryField: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .center, spacing: 8) {
        Text("摘要")
          .font(.workbenchBody.weight(.semibold))
        Spacer(minLength: 0)
        articleInfoPickerButton
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)

        Button(action: summaryAIButtonAction) {
          if articleInfoAssist.isGenerating {
            HStack(spacing: 5) {
              ProgressView()
                .controlSize(.small)
              Text("生成中")
            }
          } else {
            Label(summaryAIButtonTitle, systemImage: "sparkles")
          }
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .disabled(articleInfoAssist.isGenerating)
        .help(summaryAIUnavailableReason ?? summaryAIButtonHelp)
        .accessibilityIdentifier("metadata-summary-ai-button")
        .accessibilityLabel(summaryAIButtonTitle)
        .accessibilityValue(
          articleInfoAssist.isGenerating
            ? String(localized: "生成中")
            : (summaryAIUnavailableReason ?? summaryAIButtonTitle)
        )
        // Explain on demand instead of showing a permanent warning under
        // every article when AI is not set up.
        .popover(isPresented: $isSummaryAIUnavailablePresented, arrowEdge: .bottom) {
          summaryAIUnavailablePopover
        }
      }

      TextField("输入用于列表和搜索的文章摘要", text: $draft.summary, axis: .vertical)
        .textFieldStyle(.plain)
        .lineLimit(3...5)
        .fixedSize(horizontal: false, vertical: true)
        .padding(WorkbenchSpacing.control)
        .background(
          Color(nsColor: .textBackgroundColor),
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )
        .overlay {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        }
        .accessibilityLabel("文章摘要")
        .accessibilityValue(draft.summary.isEmpty ? String(localized: "未填写") : draft.summary)
        .accessibilityIdentifier("article-summary-field")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func summaryAIButtonAction() {
    if summaryAIAvailability.isEnabled {
      presentAISummaryPicker()
    } else {
      isSummaryAIUnavailablePresented = true
    }
  }

  private var summaryAIUnavailablePopover: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(
        summaryAIUnavailableReason ?? String(localized: "AI 暂不可用"),
        systemImage: "info.circle"
      )
      .font(.workbenchBody)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier("metadata-summary-ai-unavailable-reason")
      if store.ai.appleFoundationModelAvailability.isAvailable,
        !draft.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        Button("使用 Apple 本机模型生成摘要") {
          isSummaryAIUnavailablePresented = false
          isArticleInfoUnavailablePresented = false
          commitSlugEdit()
          articleInfoAssist.generateOnDevice(
            for: draft,
            fields: [.summary],
            store: store,
            isCurrentDraft: { draft.id == $0 }
          )
        }
        .accessibilityIdentifier("metadata-summary-apple-foundation-button")
      }
      Button("前往 AI 设置") {
        isSummaryAIUnavailablePresented = false
        isArticleInfoUnavailablePresented = false
        SettingsNavigation.present(
          destination: .tab(.ai),
          workspaceAction: settingsWorkspaceCommandAction
        ) {
          openSettings()
        }
      }
      .accessibilityIdentifier("metadata-summary-ai-open-settings")
    }
    .padding(WorkbenchSpacing.content)
    .frame(minWidth: 280, maxWidth: 340, alignment: .leading)
  }

  private var summaryAIButtonTitle: String {
    draft.summary.trimmedForPublishing.isEmpty
      ? String(localized: "AI 生成")
      : String(localized: "AI 改写")
  }

  private var summaryAIButtonHelp: String {
    draft.summary.trimmedForPublishing.isEmpty
      ? String(localized: "根据文章标题和正文生成摘要建议，确认后才会填写")
      : String(localized: "根据当前文章生成新的摘要建议，确认后才会替换")
  }

  private var summaryAIAvailability: AIPublishingActionAvailabilityPresentation {
    let profile = store.profile(for: draft)
    let config = summaryAI.providerConfig(for: profile)
    let isAIEnabled = !config.requiresAPIKey || summaryAI.tokenAvailability.hasToken
    return AIPublishingActionAvailabilityService.presentation(
      for: .suggestSummary,
      draft: draft,
      isAIEnabled: isAIEnabled,
      activeAction: articleInfoAssist.isGenerating || summaryAI.isActionRunning
        ? .suggestSummary : nil
    )
  }

  private var summaryAIUnavailableReason: String? {
    let profile = store.profile(for: draft)
    let config = summaryAI.providerConfig(for: profile)
    return WorkspaceTaskInspectorPresentation.summaryAIUnavailableReason(
      availability: summaryAIAvailability,
      requiresAPIKey: config.requiresAPIKey,
      hasAPIKey: summaryAI.tokenAvailability.hasToken
    )
  }

  private var articleInfoPickerButton: some View {
    HStack(spacing: WorkbenchSpacing.tight) {
      Button {
        if summaryAIAvailability.isEnabled {
          commitSlugEdit()
          articleInfoAssist.presentPicker(for: draft, store: store)
        } else {
          isArticleInfoUnavailablePresented = true
        }
      } label: {
        Label("补全文章信息…", systemImage: "list.bullet.rectangle")
      }
      .controlSize(.small)
      .disabled(articleInfoAssist.isGenerating)
      .help(summaryAIUnavailableReason ?? String(localized: "根据文章正文生成标题、摘要和标签建议"))
      .accessibilityIdentifier("metadata-article-info")
      .popover(isPresented: $isArticleInfoUnavailablePresented, arrowEdge: .bottom) {
        summaryAIUnavailablePopover
      }

      if store.ai.appleFoundationModelAvailability.isAvailable {
        Menu {
          Button("生成标题建议") {
            commitSlugEdit()
            articleInfoAssist.generateOnDevice(
              for: draft,
              fields: [.title],
              store: store,
              isCurrentDraft: { draft.id == $0 }
            )
          }
          Button("生成摘要与标签") {
            commitSlugEdit()
            articleInfoAssist.generateOnDevice(
              for: draft,
              fields: [.summary, .tags],
              store: store,
              isCurrentDraft: { draft.id == $0 }
            )
          }
          Button("生成标题、摘要与标签") {
            commitSlugEdit()
            articleInfoAssist.generateOnDevice(
              for: draft,
              fields: [.title, .summary, .tags],
              store: store,
              isCurrentDraft: { draft.id == $0 }
            )
          }
        } label: {
          Label("Apple 本机模型", systemImage: "apple.intelligence")
        }
        .controlSize(.small)
        .disabled(
          articleInfoAssist.isGenerating
            || draft.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
        .help("使用 Apple 本机基础模型离线生成标题、摘要与标签（支持私密文章，零 API 费用）")
        .accessibilityIdentifier("metadata-article-info-apple-foundation")
      }
    }
  }

  private func presentAISummaryPicker() {
    guard summaryAIAvailability.isEnabled else { return }
    commitSlugEdit()
    articleInfoAssist.presentPicker(
      for: draft, store: store, fields: [.summary], explicitSingleField: true)
  }

  private func metadataField<Content: View>(
    _ title: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(LocalizedStringKey(title))
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      content()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var authorsBinding: Binding<String> {
    Binding(
      get: { draft.authors.commaSeparated },
      set: { draft.authors = parseList($0) }
    )
  }

  private func parseList(_ text: String) -> [String] {
    text.split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }
}
