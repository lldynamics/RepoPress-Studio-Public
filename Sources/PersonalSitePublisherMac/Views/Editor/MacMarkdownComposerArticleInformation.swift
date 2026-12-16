import PublishingDomainContracts
import PublishingMarkdownCore
import PublishingWorkbenchCore
import SwiftUI

extension MacMarkdownComposerView {
  func resolveDuplicateTitleWarning() async {
    let key = duplicateTitleWarningResolutionKey
    guard !draft.isGeneralDraft else { return }
    let enabled = await key.profile.resolveBodyH1DuplicateWarning(
      repositoryRevision: key.repositoryRevision)
    guard !Task.isCancelled, duplicateTitleWarningResolutionKey == key else { return }
    duplicateTitleWarningResolution = .init(key: key, isEnabled: enabled)
  }

  @ViewBuilder
  var emptyBodyPlaceholder: some View {
    if editorBody.isEmpty, isArticleInformationFolded, frontMatterIssue == nil {
      MarkdownEditorColumnLayout(
        preferredBodyWidth: CGFloat(editorComfortConfiguration.bodyWidth),
        geometry: editorColumnGeometry
      ) {
        Text("从这里开始写作。")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.top, WorkbenchSpacing.content)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }

  var duplicateTitleWarningResolutionKey: MarkdownDuplicateTitleWarningResolution.Key {
    .init(
      draftID: draft.id, profile: activeProfile, repositoryRevision: store.repositoryReportRevision)
  }

  var isArticleInformationFolded: Bool {
    !isArticleInformationExpanded && frontMatterIssue == nil
  }

  /// Shown beside the file path in the title row instead of as a separate
  /// strip above the editor. Front Matter has one explicit disclosure control.
  var articleInformationToggle: MacMarkdownArticleInformationToggle? {
    return MacMarkdownArticleInformationToggle(
      isExpanded: Binding(
        get: { !isArticleInformationFolded },
        set: { isArticleInformationExpanded = $0 }
      ),
      isEnabled: frontMatterIssue == nil
    )
  }

  @ViewBuilder
  var duplicateBodyTitleNotice: some View {
    if MarkdownDuplicateTitleNoticePolicy.shouldShow(
      draft: draft, profile: activeProfile, body: editorBody,
      hasFrontMatterIssue: frontMatterIssue != nil,
      resolvedWarning: duplicateTitleWarningResolution?.key == duplicateTitleWarningResolutionKey
        ? duplicateTitleWarningResolution?.isEnabled : nil)
    {
      let requestedDraftID = draft.id
      let requestedTitle = draft.title
      let noticeLabel = Label("正文首行与文章标题重复。", systemImage: "info.circle")
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      let removeButton = Button("删除正文标题") {
        removeDuplicateBodyTitle(for: requestedDraftID, title: requestedTitle)
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .disabled(editorEditRequest != nil)
      .help("仅删除正文开头重复的标题，可撤销恢复。")
      .accessibilityIdentifier("markdown-remove-duplicate-body-title")
      let keepButton = Button("此站点不再提示") {
        guard draft.id == requestedDraftID,
          draft.belongs(toSiteProfileID: activeProfile.id)
        else { return }
        store.setH1DuplicateWarning(false, forProfileID: activeProfile.id)
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .help("保留正文标题，并关闭此站点的重复标题提示。")
      .accessibilityIdentifier("markdown-keep-duplicate-body-title")
      ViewThatFits(in: .horizontal) {
        HStack(spacing: WorkbenchSpacing.control) {
          noticeLabel
          removeButton
          keepButton
        }
        .fixedSize(horizontal: true, vertical: false)
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          noticeLabel
          HStack(spacing: WorkbenchSpacing.control) {
            removeButton
            keepButton
          }
        }
        .fixedSize(horizontal: true, vertical: false)
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          noticeLabel
          removeButton
          keepButton
        }
      }
      .font(.workbenchMetadata)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, WorkbenchSpacing.content)
      .padding(.vertical, WorkbenchSpacing.icon)
      .background(.quaternary.opacity(0.3))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("markdown-duplicate-body-title-notice")
      Divider()
    }
  }

  func removeDuplicateBodyTitle(for expectedDraftID: UUID, title expectedTitle: String) {
    guard draft.id == expectedDraftID, draft.title == expectedTitle, editorEditRequest == nil else {
      return
    }
    guard editorSessionState.commandTarget.flushPendingWrites(for: expectedDraftID) else {
      reportDuplicateTitleRemoval(String(localized: "请先完成当前输入，再删除正文标题。"))
      return
    }
    let buffer = store.draftBodyEditorBuffer(for: expectedDraftID)
    guard draft.id == expectedDraftID, draft.title == expectedTitle,
      frontMatterIssue == nil, editorSessionState.invalidFrontMatterBaseBodyMarkdown == nil,
      store.draft(for: expectedDraftID)?.editorMetadataRevision == draft.editorMetadataRevision,
      buffer.bodyMarkdown == editorBody,
      editorSessionState.liveBodyMarkdown == editorBody,
      editorSessionState.liveBodyRevision == buffer.revision,
      let edit = MarkdownDuplicateTitleService.removalEdit(
        in: editorBody, title: expectedTitle, selectedRange: selectedRange
      )
    else {
      reportDuplicateTitleRemoval(String(localized: "文章已变化，正文标题未删除，请检查后重试。"))
      return
    }
    let request = MarkdownTextEditRequest(expectedText: editorBody, edit: edit)
    pendingDuplicateTitleRemoval = MarkdownDuplicateTitleRemovalSnapshot(
      requestID: request.id, draftID: expectedDraftID,
      metadataRevision: draft.editorMetadataRevision, bodyRevision: buffer.revision
    )
    editorEditRequest = request
  }

  var articleInformationEditAdmission: ((MarkdownTextEditRequest) -> Bool)? {
    guard
      pendingDuplicateTitleRemoval != nil || attachmentInsertionAdmission != nil
        || pendingOutlineEdit != nil
    else {
      return nil
    }
    let duplicateTitleRemoval = pendingDuplicateTitleRemoval
    return { request in
      if let pending = pendingOutlineEdit, pending.requestID == request.id {
        return draft.id == pending.draftID && frontMatterIssue == nil
          && editorSessionState.commandTarget.flushPendingWrites(for: pending.draftID)
          && store.draftBodyEditorBuffer(for: pending.draftID).revision == pending.bodyRevision
          && editorSessionState.liveBodyMarkdown == request.expectedText
      }
      guard let pending = duplicateTitleRemoval, pending.requestID == request.id else {
        return attachmentInsertionAdmission?(request) ?? true
      }
      // A queued native edit can outlive another window's update or a new
      // unflushed Front Matter edit. Drain and validate again on admission.
      guard pendingDuplicateTitleRemoval?.requestID == request.id,
        editorEditRequest?.id == request.id,
        editorSessionState.commandTarget.flushPendingWrites(for: pending.draftID)
      else { return false }
      return pending.admits(
        draftID: draft.id, metadataRevision: draft.editorMetadataRevision,
        storedMetadataRevision: store.draft(for: pending.draftID)?.editorMetadataRevision,
        buffer: store.draftBodyEditorBuffer(for: pending.draftID),
        expectedBody: request.expectedText,
        hasFrontMatterConflict: frontMatterIssue != nil
          || editorSessionState.invalidFrontMatterBaseBodyMarkdown != nil
      )
    }
  }

  func handleDuplicateTitleRemovalOutcome(_ outcome: MarkdownTextEditRequestOutcome) {
    guard let pending = pendingDuplicateTitleRemoval, pending.requestID == outcome.id else {
      return
    }
    pendingDuplicateTitleRemoval = nil
    guard pending.draftID == draft.id else { return }
    reportDuplicateTitleRemoval(
      outcome.wasApplied
        ? String(localized: "已删除正文开头的重复标题，可撤销恢复。")
        : String(localized: "文章已变化，正文标题未删除，请检查后重试。")
    )
  }

  private func reportDuplicateTitleRemoval(_ message: String) {
    selectionActionMessage = message
    EditorAccessibilityAnnouncementCenter.announce(message)
  }
}

struct MarkdownDuplicateTitleWarningResolution: Equatable {
  struct Key: Hashable {
    let draftID: UUID
    let profile: SiteProfile
    let repositoryRevision: UUID
  }
  let key: Key
  let isEnabled: Bool
}

enum MarkdownDuplicateTitleNoticePolicy {
  static func shouldShow(
    draft: ArticleDraft, profile: SiteProfile, body: String,
    hasFrontMatterIssue: Bool, resolvedWarning: Bool?
  ) -> Bool {
    guard !hasFrontMatterIssue, draft.belongs(toSiteProfileID: profile.id),
      profile.warnsWhenBodyH1DuplicatesTitle != false, resolvedWarning == true
    else { return false }
    return MarkdownDuplicateTitleService.duplicateTitleRange(in: body, title: draft.title) != nil
  }
}

struct MacMarkdownArticleInformationToggle: View {
  @Binding var isExpanded: Bool
  let isEnabled: Bool

  var body: some View {
    Button {
      isExpanded.toggle()
    } label: {
      Label("文章信息", systemImage: isExpanded ? "chevron.up" : "doc.text")
        .labelStyle(.iconOnly)
        .frame(width: 28, height: 28)
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
    .font(.workbenchMetadata)
    .foregroundStyle(.workbenchSecondary)
    .disabled(!isEnabled)
    .help(
      isExpanded
        ? String(localized: "编辑文章标题、日期、标签和其他字段。")
        : String(localized: "标题、日期、标签等信息已收起，展开可编辑源码。")
    )
    .accessibilityValue(isExpanded ? String(localized: "已展开") : String(localized: "已收起"))
    .accessibilityIdentifier("markdown-article-information-toggle")
  }
}

/// A compact, horizontally scrolling editor surface for the metadata most often
/// changed while writing. Each popover edits one field from its own snapshot;
/// the parent remains responsible for conflict checking and persistence.
struct MarkdownMetadataPills: View {
  fileprivate enum PresentedField: String, Identifiable {
    case date
    case tags
    case categories
    case draft

    var id: String { rawValue }
  }

  let draft: ArticleDraft
  let isEnabled: Bool
  let onApplyDate: (ArticleDraft, Date) -> Bool
  let onApplyTags: (ArticleDraft, [String]) -> Bool
  let onApplyCategories: (ArticleDraft, [String]) -> Bool
  let onApplyDraft: (ArticleDraft, Bool, ArticleVisibility) -> Bool

  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @State private var presentedField: PresentedField?
  @State private var openingSnapshot: ArticleDraft
  @State private var dateValue: Date
  @State private var tagsValue: String
  @State private var categoriesValue: String
  @State private var draftValue: Bool
  @State private var visibilityValue: ArticleVisibility
  @State private var errorMessage: String?

  init(
    draft: ArticleDraft,
    isEnabled: Bool = true,
    onApplyDate: @escaping (ArticleDraft, Date) -> Bool,
    onApplyTags: @escaping (ArticleDraft, [String]) -> Bool,
    onApplyCategories: @escaping (ArticleDraft, [String]) -> Bool,
    onApplyDraft: @escaping (ArticleDraft, Bool, ArticleVisibility) -> Bool
  ) {
    self.draft = draft
    self.isEnabled = isEnabled
    self.onApplyDate = onApplyDate
    self.onApplyTags = onApplyTags
    self.onApplyCategories = onApplyCategories
    self.onApplyDraft = onApplyDraft
    _openingSnapshot = State(initialValue: draft)
    _dateValue = State(initialValue: draft.date)
    _tagsValue = State(initialValue: draft.tags.joined(separator: ", "))
    _categoriesValue = State(initialValue: draft.categories.joined(separator: ", "))
    _draftValue = State(initialValue: draft.draft)
    _visibilityValue = State(initialValue: draft.visibility)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: WorkbenchSpacing.icon) {
          pill(.date, systemImage: "calendar", value: dateValueText)
          pill(
            .tags, systemImage: "number",
            value: taxonomyValue(draft.tags, title: String(localized: "标签")))
          pill(
            .categories, systemImage: "folder",
            value: taxonomyValue(draft.categories, title: String(localized: "分类"))
          )
          pill(
            .draft,
            systemImage: draft.draft ? "pencil.and.outline" : "checkmark.circle",
            value: draft.draft
              ? String(localized: "草稿")
              : (draft.visibility == .private ? String(localized: "私密") : String(localized: "公开"))
          )
        }
        .padding(.vertical, WorkbenchSpacing.tight)
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(String(localized: "文章元数据"))

    }
    .onChange(of: draft.id) { _, _ in
      presentedField = nil
      errorMessage = nil
    }
    .onChange(of: isEnabled) { _, enabled in
      if !enabled { presentedField = nil }
    }
    .accessibilityIdentifier("markdown-metadata-pills")
  }

  private func pill(_ field: PresentedField, systemImage: String, value: String) -> some View {
    let isActive = presentedField == field
    return Button {
      guard isEnabled else { return }
      errorMessage = nil
      openingSnapshot = draft
      switch field {
      case .date: dateValue = openingSnapshot.date
      case .tags: tagsValue = openingSnapshot.tags.joined(separator: ", ")
      case .categories: categoriesValue = openingSnapshot.categories.joined(separator: ", ")
      case .draft:
        draftValue = openingSnapshot.draft
        visibilityValue = openingSnapshot.visibility
      }
      presentedField = field
    } label: {
      Label {
        Text(value)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: 160, alignment: .leading)
      } icon: {
        Image(systemName: systemImage)
      }
      .font(.workbenchMetadata)
      .foregroundStyle(isActive ? workbenchAccentColor : Color.primary)
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.tight)
      .background(
        (isActive ? workbenchAccentColor : Color.primary)
          .opacity(isActive ? WorkbenchOpacity.selectionBackground : 0.05),
        in: Capsule()
      )
      .overlay(
        Capsule().strokeBorder(
          (isActive ? workbenchAccentColor : Color.primary).opacity(isActive ? 0.5 : 0.12),
          lineWidth: 1)
      )
      .contentShape(Capsule())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
    .disabled(!isEnabled)
    .popover(
      isPresented: Binding(
        get: { presentedField == field },
        set: { if !$0 && presentedField == field { presentedField = nil } }
      )
    ) { editor(for: field) }
    .accessibilityLabel(String(localized: "编辑\(field.title)"))
    .accessibilityValue(value)
    .help(String(localized: "编辑\(field.title)"))
  }

  @ViewBuilder
  private func editor(for field: PresentedField) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Text(field.title).font(.workbenchHeadline)
      switch field {
      case .date:
        DatePicker(
          String(localized: "发布时间"), selection: $dateValue,
          displayedComponents: [.date, .hourAndMinute]
        ).labelsHidden()
      case .tags:
        taxonomyEditor(title: "标签", text: $tagsValue) { apply(field) }
      case .categories:
        taxonomyEditor(title: "分类", text: $categoriesValue) { apply(field) }
      case .draft:
        Toggle(String(localized: "标记为草稿"), isOn: $draftValue)
        Picker("可见性", selection: $visibilityValue) {
          Text("公开").tag(ArticleVisibility.public)
          Text("私密").tag(ArticleVisibility.private)
        }
        Text("仅修改文章信息，不会发布文章。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      if let errorMessage {
        Text(errorMessage)
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.risk)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Button(String(localized: "取消"), role: .cancel) { presentedField = nil }
        Spacer()
        Button(String(localized: "应用")) { apply(field) }
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(minWidth: 280)
    .onAppear { errorMessage = nil }
  }

  private func taxonomyEditor(
    title: LocalizedStringKey, text: Binding<String>, onCommit: @escaping () -> Void
  ) -> some View {
    TextField(title, text: text)
      .textFieldStyle(.roundedBorder)
      .onSubmit(onCommit)
      .accessibilityLabel(title)
      .accessibilityHint(String(localized: "用逗号分隔多个值"))
  }

  private func apply(_ field: PresentedField) {
    let succeeded: Bool
    switch field {
    case .date:
      succeeded = onApplyDate(openingSnapshot, dateValue)
    case .tags:
      succeeded = onApplyTags(openingSnapshot, parse(tagsValue))
    case .categories:
      succeeded = onApplyCategories(openingSnapshot, parse(categoriesValue))
    case .draft:
      succeeded = onApplyDraft(openingSnapshot, draftValue, visibilityValue)
    }

    if succeeded {
      presentedField = nil
      errorMessage = nil
    } else {
      errorMessage = String(localized: "元数据已变化，未应用此修改。请重新打开后再试。")
    }
  }

  private var dateValueText: String {
    draft.date.formatted(date: .abbreviated, time: .shortened)
  }

  private func taxonomyValue(_ values: [String], title: String) -> String {
    values.isEmpty
      ? "\(title) · \(String(localized: "未填写"))"
      : values.joined(separator: ", ")
  }

  private func parse(_ text: String) -> [String] {
    var values: [String] = []
    for value in text.split(whereSeparator: { $0 == "," || $0 == "，" }) {
      let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty,
        !values.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame })
      else {
        continue
      }
      values.append(trimmed)
    }
    return values
  }
}

extension MarkdownMetadataPills.PresentedField {
  fileprivate var title: String {
    switch self {
    case .date: return String(localized: "发布时间")
    case .tags: return String(localized: "标签")
    case .categories: return String(localized: "分类")
    case .draft: return String(localized: "草稿")
    }
  }
}

enum MarkdownMetadataEdit {
  case date(Date)
  case tags([String])
  case categories([String])
  case draft(Bool)
  case status(Bool, ArticleVisibility)

  func applying(to current: ArticleDraft, openingSnapshot: ArticleDraft) -> ArticleDraft? {
    guard current.id == openingSnapshot.id,
      current.editorMetadataRevision == openingSnapshot.editorMetadataRevision,
      current.metadataProjection == openingSnapshot.metadataProjection
    else { return nil }
    var updated = current
    switch self {
    case .date(let value): updated.date = value
    case .tags(let value): updated.tags = value
    case .categories(let value): updated.categories = value
    case .draft(let value): updated.draft = value
    case .status(let isDraft, let visibility):
      updated.draft = isDraft
      updated.visibility = visibility
    }
    return updated
  }
}

extension MacMarkdownComposerView {
  var editorTitleArea: some View {
    MarkdownEditorColumnLayout(
      preferredBodyWidth: CGFloat(editorComfortConfiguration.bodyWidth),
      geometry: editorColumnGeometry
    ) {
      MacMarkdownEditorTitleArea(
        title: $draft.title,
        focusRequestID: titleFocusRequestID,
        store: store,
        draftID: draft.id,
        markdownPath: editorState.profile(for: draft).markdownPath(for: draft),
        articleInformationToggle: articleInformationToggle
      )
    }
    .padding(.top, WorkbenchSpacing.content)
    .padding(.bottom, WorkbenchSpacing.tight)
    .background(WorkbenchWritingSurface.color(usesWarmPaper: isWarmPaperBackgroundEnabled))
    .environmentObject(zenModeController)
    .onKeyPress(.tab) {
      zenModeController.beginKeyboardNavigation()
      return .ignored
    }
    .onKeyPress(.leftArrow) {
      zenModeController.beginKeyboardNavigation()
      return .ignored
    }
    .onKeyPress(.rightArrow) {
      zenModeController.beginKeyboardNavigation()
      return .ignored
    }
    .onKeyPress(.upArrow) {
      zenModeController.beginKeyboardNavigation()
      return .ignored
    }
    .onKeyPress(.downArrow) {
      zenModeController.beginKeyboardNavigation()
      return .ignored
    }
    .onExitCommand { zenModeController.endKeyboardNavigation() }
    .onDisappear { zenModeController.endKeyboardNavigation() }
  }

  var metadataPills: some View {
    MarkdownEditorColumnLayout(
      preferredBodyWidth: CGFloat(editorComfortConfiguration.bodyWidth),
      geometry: editorColumnGeometry
    ) {
      HStack(spacing: WorkbenchSpacing.control) {
        MarkdownMetadataPills(
          draft: draft, isEnabled: frontMatterIssue == nil,
          onApplyDate: { applyMetadataEdit(.date($1), openingSnapshot: $0) },
          onApplyTags: { applyMetadataEdit(.tags($1), openingSnapshot: $0) },
          onApplyCategories: { applyMetadataEdit(.categories($1), openingSnapshot: $0) },
          onApplyDraft: { applyMetadataEdit(.status($1, $2), openingSnapshot: $0) }
        )
        galleryArrangementEntry.fixedSize()
      }
    }
    .padding(.bottom, WorkbenchSpacing.control)
  }

  func applyMetadataEdit(_ edit: MarkdownMetadataEdit, openingSnapshot: ArticleDraft) -> Bool {
    guard draft.id == openingSnapshot.id,
      editorSessionState.commandTarget.flushPendingWrites(for: openingSnapshot.id),
      frontMatterIssue == nil,
      editorSessionState.invalidFrontMatterBaseBodyMarkdown == nil,
      let current = store.draft(for: openingSnapshot.id),
      let updated = edit.applying(to: current, openingSnapshot: openingSnapshot)
    else { return false }
    draft = updated
    return true
  }
}
