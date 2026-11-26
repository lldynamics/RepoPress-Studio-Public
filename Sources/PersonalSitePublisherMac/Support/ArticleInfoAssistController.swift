import Combine
import Foundation
import PublishingWorkbenchCore
import SwiftUI

struct ArticleInfoFieldOption: Identifiable {
  let field: AIPublishingMetadataField
  let value: [String]
  let isSelected: Bool

  var id: String { field.rawValue }
  var title: String { ArticleInfoReviewProjection.title(for: field) }
}

struct ArticleInfoPicker: Identifiable {
  let id = UUID()
  let draftID: UUID
  let profileID: UUID
  let fields: [ArticleInfoFieldOption]
  let explicitlyRequestedField: AIPublishingMetadataField?
}

struct ArticleInfoReviewField: Identifiable {
  let field: AIPublishingMetadataField
  let originalValue: [String]
  let candidates: [[String]]
  var isSelected: Bool
  var candidateIndex = 0

  var id: String { field.rawValue }
  var title: String { ArticleInfoReviewProjection.title(for: field) }
  var selectedValue: [String] { candidates[candidateIndex] }
}

struct ArticleInfoResultDetails: Identifiable {
  let id = UUID()
  let title: String
  let draftTitle: String
  let modelLabel: String
  let response: String
  let isTruncated: Bool

  init(title: String, draftTitle: String, result: AIPublishingActionResult) {
    self.title = title
    self.draftTitle = draftTitle
    self.modelLabel = [result.providerName, result.model]
      .filter { !$0.isEmpty }
      .joined(separator: " · ")
    self.response = result.content
    self.isTruncated = result.isTruncated
  }

  var truncationMessage: String {
    AIPublishingTruncationNotice.blockedEdit
  }
}

struct ArticleInfoReview: Identifiable {
  let id = UUID()
  let baseline: ArticleDraft
  let profileID: UUID
  let reviewID: UUID
  let details: ArticleInfoResultDetails
  let fields: [ArticleInfoReviewField]
}

enum ArticleInfoReviewProjection {
  static func requestedFields(
    for kind: AIPublishingActionKind,
    convergence: AIPublishingActionConvergence?
  ) -> Set<AIPublishingMetadataField>? {
    if case .articleInfo(let configuration) = convergence { return configuration.fields }
    return convergence == nil ? kind.articleInfoFields : nil
  }

  static func options(
    for draft: ArticleDraft,
    fields: Set<AIPublishingMetadataField>,
    explicitlyRequestedField: AIPublishingMetadataField?
  ) -> [ArticleInfoFieldOption] {
    AIPublishingMetadataField.allCases.filter { fields.contains($0) }.map { field in
      ArticleInfoFieldOption(
        field: field,
        value: value(for: field, in: draft),
        isSelected: AIPublishingArticleInfoConfiguration.isEmpty(field, in: draft)
          || field == explicitlyRequestedField
      )
    }
  }

  static func fields(
    for result: AIPublishingActionResult,
    retainedSuggestion: AIPublishingMetadataSuggestion?,
    baseline: ArticleDraft,
    requestedFields: Set<AIPublishingMetadataField>,
    explicitlyRequestedField: AIPublishingMetadataField?
  ) -> [ArticleInfoReviewField] {
    guard !result.isTruncated, let retainedSuggestion else { return [] }

    return AIPublishingMetadataField.allCases.compactMap { field in
      guard requestedFields.contains(field) else { return nil }
      let candidates: [[String]]
      switch field {
      case .title: candidates = retainedSuggestion.titles.map { [$0] }
      case .slug: candidates = retainedSuggestion.slugs.map { [$0] }
      case .summary: candidates = retainedSuggestion.summary.map { [[$0]] } ?? []
      case .tags: candidates = retainedSuggestion.tags.isEmpty ? [] : [retainedSuggestion.tags]
      }
      guard !candidates.isEmpty else { return nil }
      return ArticleInfoReviewField(
        field: field,
        originalValue: value(for: field, in: baseline),
        candidates: candidates,
        isSelected: AIPublishingArticleInfoConfiguration.isEmpty(field, in: baseline)
          || field == explicitlyRequestedField
      )
    }
  }

  static func selectedSuggestion(
    from fields: [ArticleInfoReviewField]
  ) -> AIPublishingMetadataSuggestion {
    var suggestion = AIPublishingMetadataSuggestion()
    for field in fields where field.isSelected {
      switch field.field {
      case .title: suggestion.titles = field.selectedValue
      case .slug: suggestion.slugs = field.selectedValue
      case .summary: suggestion.summary = field.selectedValue.first
      case .tags: suggestion.tags = field.selectedValue
      }
    }
    return suggestion
  }

  static func title(for field: AIPublishingMetadataField) -> String {
    switch field {
    case .title: String(localized: "标题")
    case .slug: "Slug"
    case .summary: String(localized: "摘要")
    case .tags: String(localized: "标签")
    }
  }

  private static func value(
    for field: AIPublishingMetadataField,
    in draft: ArticleDraft
  ) -> [String] {
    switch field {
    case .title: [draft.title]
    case .slug: [draft.slug]
    case .summary: [draft.summary]
    case .tags: draft.tags
    }
  }
}

struct ArticleInfoFeedback {
  let message: String
  let severity: AccessibleStatusSeverity
  let undoRecordID: UUID?
}

@MainActor
final class ArticleInfoAssistController: ObservableObject {
  enum Presentation {
    case picker(ArticleInfoPicker)
    case generating(UUID)
    case readOnly(ArticleInfoResultDetails, notice: String?)
    case review(ArticleInfoReview)
    case failed(String)
  }

  @Published private(set) var presentation: Presentation?
  @Published private(set) var projectFileMessage: ArticleInfoFeedback?
  private var task: Task<Void, Never>?
  private var fileStateObservation: AnyCancellable?
  private var siteObservation: AnyCancellable?
  private var draftObservation: AnyCancellable?
  private var draftID: UUID?

  var isGenerating: Bool {
    if case .generating = presentation { return true }
    return false
  }

  func presentPicker(
    for draft: ArticleDraft,
    store: WorkbenchStore,
    fields: Set<AIPublishingMetadataField> = Set(AIPublishingMetadataField.allCases),
    explicitSingleField: Bool = false,
    draftChanges: AnyPublisher<UUID?, Never>? = nil
  ) {
    guard !fields.isEmpty else { return }
    cancel()
    draftID = draft.id
    siteObservation = store.publishing.activeProfileChanges
      .removeDuplicates().dropFirst().sink { [weak self] _ in
        self?.cancel()
      }
    draftObservation = draftChanges?.dropFirst().sink { [weak self] id in
      self?.cancel(ifTargetDiffersFrom: id)
    }
    let explicitField = explicitSingleField && fields.count == 1 ? fields.first : nil
    presentation = .picker(
      ArticleInfoPicker(
        draftID: draft.id,
        profileID: store.profile(for: draft).id,
        fields: ArticleInfoReviewProjection.options(
          for: draft, fields: fields, explicitlyRequestedField: explicitField),
        explicitlyRequestedField: explicitField
      ))
  }

  func generate(
    _ picker: ArticleInfoPicker,
    selectedIDs: Set<String>,
    store: WorkbenchStore,
    isCurrentDraft: @escaping (UUID) -> Bool
  ) {
    guard case .picker(let current) = presentation, current.id == picker.id else { return }
    guard isCurrentDraft(picker.draftID),
      let draft = store.draft(for: picker.draftID), store.profile(for: draft).id == picker.profileID
    else {
      cancel()
      return
    }

    let requestedFields = Set(picker.fields.filter { selectedIDs.contains($0.id) }.map(\.field))
    guard !requestedFields.isEmpty else { return }

    let requestID = UUID()
    presentation = .generating(requestID)
    let configuration = AIPublishingArticleInfoConfiguration(fields: requestedFields)
    task = Task { @MainActor [weak self] in
      let result = await store.ai.performAction(.articleInfo(configuration), draft: draft)
      guard let self, !Task.isCancelled,
        case .generating(let currentRequestID) = self.presentation, currentRequestID == requestID
      else { return }
      guard isCurrentDraft(draft.id),
        let latest = store.draft(for: draft.id), store.profile(for: latest).id == picker.profileID
      else {
        self.cancel()
        return
      }
      self.task = nil
      self.presentResult(
        result, draft: draft, picker: picker, requestedFields: requestedFields, store: store)
    }
  }

  func generateOnDevice(
    for draft: ArticleDraft,
    fields: Set<AIPublishingMetadataField> = [.summary, .tags],
    store: WorkbenchStore,
    isCurrentDraft: @escaping (UUID) -> Bool
  ) {
    let effectiveFields = fields.intersection(
      WorkbenchAIStore.appleFoundationSupportedMetadataFields)
    guard !effectiveFields.isEmpty else { return }
    cancel()
    draftID = draft.id
    let profileID = store.profile(for: draft).id
    let explicitField = effectiveFields.count == 1 ? effectiveFields.first : nil
    let picker = ArticleInfoPicker(
      draftID: draft.id,
      profileID: profileID,
      fields: ArticleInfoReviewProjection.options(
        for: draft, fields: effectiveFields, explicitlyRequestedField: explicitField),
      explicitlyRequestedField: explicitField
    )
    siteObservation = store.publishing.activeProfileChanges
      .removeDuplicates().dropFirst().sink { [weak self] _ in
        self?.cancel()
      }
    let requestID = UUID()
    presentation = .generating(requestID)
    task = Task { @MainActor [weak self] in
      let result = await store.ai.generateArticleInfoWithAppleFoundationModel(
        draft: draft,
        fields: effectiveFields
      )
      guard let self, !Task.isCancelled,
        case .generating(let currentRequestID) = self.presentation, currentRequestID == requestID
      else { return }
      guard isCurrentDraft(draft.id),
        let latest = store.draft(for: draft.id), store.profile(for: latest).id == profileID
      else {
        self.cancel()
        return
      }
      self.task = nil
      self.presentResult(
        result, draft: draft, picker: picker, requestedFields: effectiveFields, store: store)
    }
  }

  func cancel(ifTargetDiffersFrom currentDraftID: UUID?) {
    if draftID != currentDraftID { cancel() }
  }

  func cancel() {
    task?.cancel()
    task = nil
    fileStateObservation = nil
    siteObservation = nil
    draftObservation = nil
    projectFileMessage = nil
    draftID = nil
    presentation = nil
  }

  func apply(
    _ fields: [ArticleInfoReviewField],
    review: ArticleInfoReview,
    store: WorkbenchStore,
    onApplied: (UUID) -> Void = { _ in },
    isCurrentDraft: (UUID) -> Bool
  ) -> ArticleInfoFeedback {
    guard canUse(review, store: store, isCurrentDraft: isCurrentDraft) else {
      return .init(
        message: String(localized: "未能找到原文章，未应用任何字段。"),
        severity: .warning, undoRecordID: nil
      )
    }

    let suggestion = ArticleInfoReviewProjection.selectedSuggestion(from: fields)
    guard
      let result = store.applyReviewedAIMetadataSuggestion(
        suggestion, draft: review.baseline, reviewID: review.reviewID
      )
    else {
      return .init(
        message: store.aiActionMessage
          ?? String(localized: "所选字段当前不能应用，文章未更改。"),
        severity: .warning, undoRecordID: nil
      )
    }

    watchProjectFile(
      result.projectFileSaveState, draftID: result.draft.id, store: store)
    let message = String(
      format: String(localized: "已应用 %d 个字段。"), result.appliedFields.count)
    onApplied(result.draft.id)
    return .init(message: message, severity: .success, undoRecordID: result.recordID)
  }

  func undo(
    _ recordID: UUID,
    review: ArticleInfoReview,
    store: WorkbenchStore,
    isCurrentDraft: (UUID) -> Bool,
    onRestored: (UUID) -> Void
  ) -> ArticleInfoFeedback {
    guard canUse(review, store: store, isCurrentDraft: isCurrentDraft) else {
      return .init(
        message: String(localized: "未能找到原文章，无法撤销修改。"),
        severity: .warning, undoRecordID: nil
      )
    }

    let result = store.restoreAIMetadataApplication(
      recordID, draftID: review.baseline.id, siteProfileID: review.baseline.siteProfileID)
    if result.didRestore {
      watchProjectFile(
        result.projectFileSaveState, draftID: review.baseline.id, store: store)
      onRestored(review.baseline.id)
    }
    return .init(
      message: result.message,
      severity: result.didRestore && result.keptFields.isEmpty ? .success : .warning,
      undoRecordID: result.isCompleted ? nil : recordID
    )
  }

  private func presentResult(
    _ result: AIPublishingActionResult?,
    draft: ArticleDraft,
    picker: ArticleInfoPicker,
    requestedFields: Set<AIPublishingMetadataField>,
    store: WorkbenchStore
  ) {
    guard let result else {
      presentation = .failed(String(localized: "文章信息建议未生成。"))
      return
    }

    let details = ArticleInfoResultDetails(
      title: String(localized: "文章信息建议"),
      draftTitle: draft.title.nilIfEmpty ?? String(localized: "未命名文章"),
      result: result
    )
    if result.isTruncated {
      presentation = .readOnly(details, notice: nil)
      return
    }

    let noSuggestions = String(localized: "AI 没有返回可审阅的所选字段建议。")
    guard let reviewID = result.metadataSuggestionReviewID,
      let retained = store.metadataSuggestionForReview(draftID: draft.id, reviewID: reviewID)
    else {
      presentation = .readOnly(details, notice: noSuggestions)
      return
    }

    let fields = ArticleInfoReviewProjection.fields(
      for: result,
      retainedSuggestion: retained.suggestion,
      baseline: retained.draft,
      requestedFields: requestedFields,
      explicitlyRequestedField: picker.explicitlyRequestedField
    )
    guard !fields.isEmpty else {
      presentation = .readOnly(details, notice: noSuggestions)
      return
    }
    presentation = .review(
      ArticleInfoReview(
        baseline: retained.draft, profileID: picker.profileID, reviewID: reviewID,
        details: details, fields: fields))
  }

  private func canUse(
    _ review: ArticleInfoReview,
    store: WorkbenchStore,
    isCurrentDraft: (UUID) -> Bool
  ) -> Bool {
    guard case .review(let current) = presentation, current.id == review.id,
      isCurrentDraft(review.baseline.id),
      let draft = store.draft(for: review.baseline.id)
    else { return false }
    return store.profile(for: draft).id == review.profileID
  }

  private func watchProjectFile(
    _ state: SiteDraftFileSaveState?,
    draftID: UUID,
    store: WorkbenchStore
  ) {
    fileStateObservation = nil
    updateProjectFileMessage(state)
    guard state != nil else { return }
    fileStateObservation = store.$siteDraftFileSaveStates
      .map { $0[draftID] }
      .removeDuplicates()
      .sink { [weak self] in self?.updateProjectFileMessage($0) }
  }

  private func updateProjectFileMessage(_ state: SiteDraftFileSaveState?) {
    switch state {
    case .pending:
      projectFileMessage = .init(
        message: String(localized: "本地项目文件等待写入。"), severity: .info, undoRecordID: nil)
    case .saved:
      projectFileMessage = .init(
        message: String(localized: "本地项目文件已保存。"), severity: .success, undoRecordID: nil)
    case .failed(_, let message):
      projectFileMessage = .init(
        message: String(format: String(localized: "本地项目文件保存失败：%@"), message),
        severity: .warning, undoRecordID: nil
      )
    case nil:
      projectFileMessage = nil
    }
  }
}

struct ArticleInfoAssistSheetHost: View {
  @ObservedObject var controller: ArticleInfoAssistController
  let store: WorkbenchStore
  let isCurrentDraft: (UUID) -> Bool
  var onChanged: (UUID) -> Void = { _ in }

  var body: some View {
    Color.clear
      .frame(width: 0, height: 0)
      .accessibilityHidden(true)
      .sheet(
        isPresented: Binding(
          get: { controller.presentation != nil },
          set: { if !$0 { controller.cancel() } }
        )
      ) {
        ArticleInfoAssistSheetContent(
          controller: controller, store: store, isCurrentDraft: isCurrentDraft,
          onChanged: onChanged)
      }
  }
}

private struct ArticleInfoAssistSheetContent: View {
  @ObservedObject var controller: ArticleInfoAssistController
  let store: WorkbenchStore
  let isCurrentDraft: (UUID) -> Bool
  let onChanged: (UUID) -> Void

  var body: some View {
    switch controller.presentation {
    case .picker(let picker):
      ArticleInfoFieldPickerSheet(
        picker: picker,
        onGenerate: { selectedIDs in
          controller.generate(
            picker, selectedIDs: selectedIDs, store: store, isCurrentDraft: isCurrentDraft)
        },
        onGenerateOnDevice: store.ai.appleFoundationModelAvailability.isAvailable
          ? { selectedIDs in
            guard let draft = store.draft(for: picker.draftID) else { return }
            let selectedFields = Set(
              picker.fields.filter { selectedIDs.contains($0.id) }.map(\.field))
            controller.generateOnDevice(
              for: draft, fields: selectedFields, store: store, isCurrentDraft: isCurrentDraft)
          }
          : nil
      )
      .id(picker.id)
    case .generating:
      ArticleInfoRequestStatusSheet(message: String(localized: "正在生成文章信息建议…")) {
        ProgressView().controlSize(.small)
      }
    case .failed(let message):
      ArticleInfoRequestStatusSheet(message: message) {
        Image(systemName: "exclamationmark.triangle").foregroundStyle(WorkbenchTheme.warning)
      }
    case .readOnly(let details, let notice):
      ArticleInfoResultSheet(details: details, notice: notice)
    case .review(let review):
      ArticleInfoResultSheet(
        details: review.details,
        fields: review.fields,
        projectFileMessage: controller.projectFileMessage,
        onApply: { fields in
          controller.apply(
            fields, review: review, store: store, onApplied: onChanged,
            isCurrentDraft: isCurrentDraft)
        },
        onUndo: { recordID in
          controller.undo(
            recordID, review: review, store: store, isCurrentDraft: isCurrentDraft,
            onRestored: onChanged)
        }
      )
      .id(review.id)
    case nil:
      EmptyView()
    }
  }
}

extension MacMarkdownComposerView {
  var articleInfoAssistHost: some View {
    ArticleInfoAssistSheetHost(
      controller: articleInfoAssist, store: store, isCurrentDraft: { draft.id == $0 })
  }

  func presentArticleInfoPicker(fields: Set<AIPublishingMetadataField>) {
    guard editorSessionState.commandTarget.flushPendingWrites(for: draft.id) else {
      selectionActionMessage = String(localized: "请先完成当前输入，再补全文章信息。")
      EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
      return
    }
    selectionActionMessage = ""
    articleInfoAssist.presentPicker(
      for: previewDraft, store: store, fields: fields, explicitSingleField: true,
      draftChanges: workspaceWindowSession?.$selectedDraftID.eraseToAnyPublisher())
  }
}
