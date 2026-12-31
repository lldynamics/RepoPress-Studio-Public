import Combine
import Foundation
import PublishingWorkbenchCore
import SwiftUI

/// The editor facade observes metadata and external buffer changes. Keep the
/// store-backed binding available to controls without making its closure a
/// dynamic property of the whole composer on every SwiftUI transaction.
@MainActor
@propertyWrapper
struct MarkdownComposerDraftAccess {
  let store: WorkbenchStore
  let projectedValue: Binding<ArticleDraft>

  var wrappedValue: ArticleDraft {
    get {
      let fallback = projectedValue.wrappedValue
      return store.draft(for: fallback.id) ?? fallback
    }
    nonmutating set { projectedValue.wrappedValue = newValue }
  }
}

@MainActor
final class MarkdownComposerEditorSessionState: ObservableObject {
  // Only the formatting toolbar observes whole-document statistics.
  let statistics = MarkdownComposerStatisticsState()
  var completionInsertionState = MarkdownCompletionInsertionState()
  let commandTarget = MarkdownEditorCommandTarget()
  let liveEditingController = MacLiveEditingController()
  let splitPreviewController = MarkdownSplitPreviewController()
  var isSplitPreviewPresentedFlag = false
  var isSplitPreviewScrollSyncEnabledFlag = true
  var jumpToMarkdownLineHandler: ((Int) -> Void)?
  let findReplacePlanningCoordinator = MarkdownFindReplacePlanningCoordinator()
  /// The cursor service lives for the lifetime of the editor session so
  /// selection changes can reuse the index for the current body revision.
  /// Body replacement explicitly invalidates it because revisions are local
  /// to a draft and can repeat when switching drafts.
  let markdownCursorContextService = MarkdownCursorContextService()
  let markdownCursorCompletionService = MarkdownCursorCompletionService()
  let markdownCompletionArticleCatalog = MarkdownCompletionArticleCatalog()
  private(set) var markdownCompletionBodyVersion: UInt64 = 0

  @Published var editorBody: String {
    didSet {
      markdownCursorContextService.prepareForBodyChange()
      markdownCompletionBodyVersion &+= 1
    }
  }
  @Published var editorDocument: String
  @Published var bodyUTF16Offset: Int
  /// The latest rejected body for quick inspection. Independent recovery
  /// drafts live in the workbench and survive this editor session.
  @Published var rejectedBodyEdit: MarkdownRejectedBodyEdit?
  @Published var isFrontMatterSelection = false
  @Published var frontMatterIssue: MarkdownFrontMatterEditingIssue?
  @Published var ignoredCanonicalFrontMatter: String?
  @Published var selectedRange: NSRange
  @Published var isFindReplacePresented: Bool
  @Published var findQuery: String
  @Published var replacementText: String
  @Published var isFindCaseSensitive: Bool
  @Published var isFindWholeWord: Bool
  @Published var isFindRegularExpression: Bool
  @Published var findScope: MarkdownFindScope
  @Published var findReplaceMessage = ""
  @Published var findMatchSnapshot: MarkdownFindMatchSnapshot
  var findScopeSnapshot: MarkdownFindScopeSnapshot?
  @Published var pendingFindReplacePreview: MarkdownFindReplacePreview?
  @Published var collapsedOutlineItemIDs: Set<String>
  @Published var foldedBodyHeadingLocations: Set<Int>
  @Published var editorEditRequest: MarkdownTextEditRequest?
  @Published var markdownTextFocusRequest: MarkdownTextFocusRequest?
  @Published var editorScrollRestorationUpdate: MarkdownScrollSyncUpdate?
  /// Scroll persistence is consumed by AppKit and the debounced session save;
  /// it does not affect the composer's SwiftUI layout. Keeping it outside the
  /// published editor session avoids rebuilding the complete composer during
  /// a scroll while preserving the latest value for restoration.
  var editorScrollProgress: Double
  @Published var editorBodyRevision: UInt64
  /// The body and revision most recently staged from the live NSTextView.
  /// These stay out of SwiftUI publication so keyboard input can reach the
  /// Store before the coalesced editor Binding is committed.
  var liveBodyMarkdown: String
  var liveBodyRevision: UInt64
  let analysisClock: any Clock<Duration>
  var invalidFrontMatterBaseBodyMarkdown: String?
  var invalidFrontMatterBaseBodyRevision: UInt64?
  var invalidFrontMatterBaseMetadataRevision: UInt64?
  @Published var markdownCursorContextSnapshot: MarkdownCursorContextSnapshot?
  @Published var markdownCursorCompletionSnapshot: MarkdownCompletionContext?

  init(
    editorBody: String,
    editorDocument: String,
    selectedRange: NSRange,
    isFindReplacePresented: Bool,
    findQuery: String,
    replacementText: String,
    isFindCaseSensitive: Bool,
    isFindWholeWord: Bool,
    isFindRegularExpression: Bool,
    findScope: MarkdownFindScope = .body,
    findMatchSnapshot: MarkdownFindMatchSnapshot,
    editorScrollRestorationUpdate: MarkdownScrollSyncUpdate?,
    editorScrollProgress: Double,
    editorBodyRevision: UInt64,
    analysisClock: any Clock<Duration> = ContinuousClock(),
    liveBodyMarkdown: String? = nil,
    liveBodyRevision: UInt64? = nil,
    invalidFrontMatterBaseBodyMarkdown: String? = nil,
    invalidFrontMatterBaseBodyRevision: UInt64? = nil,
    invalidFrontMatterBaseMetadataRevision: UInt64? = nil,
    markdownCursorContextSnapshot: MarkdownCursorContextSnapshot? = nil,
    markdownCursorCompletionSnapshot: MarkdownCompletionContext? = nil,
    findScopeSnapshot: MarkdownFindScopeSnapshot? = nil,
    pendingFindReplacePreview: MarkdownFindReplacePreview? = nil,
    collapsedOutlineItemIDs: Set<String> = [],
    foldedBodyHeadingLocations: Set<Int> = []
  ) {
    self.editorBody = editorBody
    self.editorDocument = editorDocument
    // Derive this once from the session's actual document. SwiftUI can
    // construct the composer repeatedly without installing a new session.
    self.bodyUTF16Offset = max(
      0, (editorDocument as NSString).length - (editorBody as NSString).length)
    self.selectedRange = selectedRange
    self.isFindReplacePresented = isFindReplacePresented
    self.findQuery = findQuery
    self.replacementText = replacementText
    self.isFindCaseSensitive = isFindCaseSensitive
    self.isFindWholeWord = isFindWholeWord
    self.isFindRegularExpression = isFindRegularExpression
    self.findScope = findScope
    self.findMatchSnapshot = findMatchSnapshot
    self.findScopeSnapshot = findScopeSnapshot
    self.pendingFindReplacePreview = pendingFindReplacePreview
    self.collapsedOutlineItemIDs = collapsedOutlineItemIDs
    self.foldedBodyHeadingLocations = foldedBodyHeadingLocations
    self.editorScrollRestorationUpdate = editorScrollRestorationUpdate
    self.editorScrollProgress = editorScrollProgress
    self.editorBodyRevision = editorBodyRevision
    self.analysisClock = analysisClock
    self.liveBodyMarkdown = liveBodyMarkdown ?? editorBody
    self.liveBodyRevision = liveBodyRevision ?? editorBodyRevision
    self.invalidFrontMatterBaseBodyMarkdown = invalidFrontMatterBaseBodyMarkdown
    self.invalidFrontMatterBaseBodyRevision = invalidFrontMatterBaseBodyRevision
    self.invalidFrontMatterBaseMetadataRevision = invalidFrontMatterBaseMetadataRevision
    self.markdownCursorContextSnapshot = markdownCursorContextSnapshot
    self.markdownCursorCompletionSnapshot = markdownCursorCompletionSnapshot
  }

  /// A live edit can return to the published text before the binding flush.
  /// Advance revision-based guards without discarding the unchanged body index.
  func acknowledgeLiveBuffer(_ buffer: DraftBodyEditorBuffer) -> Bool {
    guard buffer.revision == liveBodyRevision, buffer.hasSameSource(as: liveBodyMarkdown)
    else { return false }
    if editorBodyRevision != buffer.revision, buffer.hasSameSource(as: editorBody) {
      editorBodyRevision = buffer.revision
    }
    return true
  }
}

struct MarkdownComposerAttachmentState {
  var isImageDropTargeted = false
  var insertedImageMetadataDrafts: [InsertedImageMetadataDraft] = []
  var activeInsertedImageMetadataID: UUID?
  var importTask: Task<Void, Never>?
  var importRequestID: UUID?
  var automaticImageImportToast: MarkdownAutomaticImageImportToast?
  var automaticImageImportToastTask: Task<Void, Never>?
}

struct MarkdownAutomaticImageImportToast: Equatable, Identifiable {
  let id: UUID
  let message: String

  init(id: UUID = UUID(), message: String) {
    self.id = id
    self.message = message
  }
}

struct MarkdownComposerSelectionActionState {
  var activeSelectionAIAction: AIPublishingActionKind?
  var selectionAIActionTask: Task<Void, Never>?
  var selectionAIActionRequestID: UUID?
  var isInlineSelectionAIAction = false
  var inlineGhostSuggestion: MarkdownGhostSuggestion?
  var inlineGhostTask: Task<Void, Never>?
  var inlineGhostRequestID: UUID?
  var aiPromptClipboardTask: Task<Void, Never>?
  var aiPromptClipboardRequestID: UUID?
  var selectionActionMessage = ""
  var selectionEditPreview: AIPublishingSelectionEditPreview?
  var pendingCitationBacklinkRetry: MarkdownComposerCitationBacklinkRetry?
}

/// Keeps retry data tied to the exact article whose body was already applied.
/// A later editor switch must not let an old asynchronous backlink result
/// update the newly selected article's UI.
struct MarkdownComposerCitationBacklinkRetry: Identifiable {
  let id = UUID()
  let draftID: UUID
  let citations: [KnowledgeCitation]
  let target: KnowledgeBacklinkTarget
}

enum MarkdownWritingContextPanel: String, CaseIterable, Identifiable {
  case selectionTools
  case aiReview
  case imageInfo
  case outline

  var id: String { rawValue }

  var title: String {
    switch self {
    case .selectionTools:
      return String(localized: "选区工具")
    case .aiReview:
      return String(localized: "AI 审阅")
    case .imageInfo:
      return String(localized: "图片信息")
    case .outline:
      return String(localized: "文章大纲")
    }
  }

  var systemImage: String {
    switch self {
    case .selectionTools:
      return "text.cursor"
    case .aiReview:
      return "sparkles.rectangle.stack"
    case .imageInfo:
      return "photo.badge.checkmark"
    case .outline:
      return "list.bullet.indent"
    }
  }
}

struct MarkdownComposerPresentationState {
  var showsDuplicateTitleActions = true
  var isShortcutHelpPresented = false
  var activeWritingContextPanel: MarkdownWritingContextPanel?
  var isInternalLinkPickerPresented = false
  var isDiagnosticsPresented = false
  var isSnippetLibraryPresented = false
  var isAITemplateLibraryPresented = false
  var pendingArticleInfoTemplate: AIPublishingActionKind?
}

struct MarkdownComposerAnalysisState {
  var markdownAnalysis = MarkdownEditorAnalysisSnapshot.empty
  /// Identity of the draft owning the currently displayed analysis. A draft
  /// switch clears this before the replacement analysis arrives.
  var markdownAnalysisDraftID: UUID?
  var markdownAnalysisGeneration: UInt64 = 0
  var appliedMarkdownAnalysisGeneration: UInt64 = 0
  var markdownAnalysisTask: Task<Void, Never>?

  func displayedOutlineItems(for draftID: UUID) -> [MarkdownOutlineItem] {
    guard markdownAnalysisDraftID == draftID else { return [] }
    return markdownAnalysis.outlineItems
  }

  func isOutlineSnapshotCurrent(for draftID: UUID) -> Bool {
    markdownAnalysisDraftID == draftID
      && appliedMarkdownAnalysisGeneration == markdownAnalysisGeneration
  }
}

extension MacMarkdownComposerView {
  var editorBody: String {
    get { editorSessionState.editorBody }
    nonmutating set { editorSessionState.editorBody = newValue }
  }

  var editorDocument: String {
    get { editorSessionState.editorDocument }
    nonmutating set { editorSessionState.editorDocument = newValue }
  }

  var editorDocumentBodyOffsetCache: Int {
    get { editorSessionState.bodyUTF16Offset }
    nonmutating set {
      if editorSessionState.bodyUTF16Offset != newValue {
        editorSessionState.bodyUTF16Offset = newValue
      }
    }
  }

  var isFrontMatterSelection: Bool {
    get { editorSessionState.isFrontMatterSelection }
    nonmutating set { editorSessionState.isFrontMatterSelection = newValue }
  }

  var frontMatterIssue: MarkdownFrontMatterEditingIssue? {
    get { editorSessionState.frontMatterIssue }
    nonmutating set { editorSessionState.frontMatterIssue = newValue }
  }

  var ignoredCanonicalFrontMatter: String? {
    get { editorSessionState.ignoredCanonicalFrontMatter }
    nonmutating set { editorSessionState.ignoredCanonicalFrontMatter = newValue }
  }

  var selectedRange: NSRange {
    get { editorSessionState.selectedRange }
    nonmutating set { editorSessionState.selectedRange = newValue }
  }

  var isFindReplacePresented: Bool {
    get { editorSessionState.isFindReplacePresented }
    nonmutating set { editorSessionState.isFindReplacePresented = newValue }
  }

  var findQuery: String {
    get { editorSessionState.findQuery }
    nonmutating set { editorSessionState.findQuery = newValue }
  }

  var replacementText: String {
    get { editorSessionState.replacementText }
    nonmutating set { editorSessionState.replacementText = newValue }
  }

  var isFindCaseSensitive: Bool {
    get { editorSessionState.isFindCaseSensitive }
    nonmutating set { editorSessionState.isFindCaseSensitive = newValue }
  }

  var isFindWholeWord: Bool {
    get { editorSessionState.isFindWholeWord }
    nonmutating set { editorSessionState.isFindWholeWord = newValue }
  }

  var isFindRegularExpression: Bool {
    get { editorSessionState.isFindRegularExpression }
    nonmutating set { editorSessionState.isFindRegularExpression = newValue }
  }

  var findScope: MarkdownFindScope {
    get { editorSessionState.findScope }
    nonmutating set { editorSessionState.findScope = newValue }
  }

  var findScopeSnapshot: MarkdownFindScopeSnapshot? {
    get { editorSessionState.findScopeSnapshot }
    nonmutating set { editorSessionState.findScopeSnapshot = newValue }
  }

  var pendingFindReplacePreview: MarkdownFindReplacePreview? {
    get { editorSessionState.pendingFindReplacePreview }
    nonmutating set { editorSessionState.pendingFindReplacePreview = newValue }
  }

  var collapsedOutlineItemIDs: Set<String> {
    get { editorSessionState.collapsedOutlineItemIDs }
    nonmutating set { editorSessionState.collapsedOutlineItemIDs = newValue }
  }

  var foldedBodyHeadingLocations: Set<Int> {
    get { editorSessionState.foldedBodyHeadingLocations }
    nonmutating set { editorSessionState.foldedBodyHeadingLocations = newValue }
  }

  var findReplaceMessage: String {
    get { editorSessionState.findReplaceMessage }
    nonmutating set { editorSessionState.findReplaceMessage = newValue }
  }

  var findMatchSnapshot: MarkdownFindMatchSnapshot {
    get { editorSessionState.findMatchSnapshot }
    nonmutating set { editorSessionState.findMatchSnapshot = newValue }
  }

  var editorEditRequest: MarkdownTextEditRequest? {
    get { editorSessionState.editorEditRequest }
    nonmutating set { editorSessionState.editorEditRequest = newValue }
  }

  var markdownTextFocusRequest: MarkdownTextFocusRequest? {
    get { editorSessionState.markdownTextFocusRequest }
    nonmutating set { editorSessionState.markdownTextFocusRequest = newValue }
  }

  var editorScrollRestorationUpdate: MarkdownScrollSyncUpdate? {
    get { editorSessionState.editorScrollRestorationUpdate }
    nonmutating set { editorSessionState.editorScrollRestorationUpdate = newValue }
  }

  var editorScrollProgress: Double {
    get { editorSessionState.editorScrollProgress }
    nonmutating set { editorSessionState.editorScrollProgress = newValue }
  }

  var editorBodyRevision: UInt64 {
    get { editorSessionState.editorBodyRevision }
    nonmutating set { editorSessionState.editorBodyRevision = newValue }
  }

  var markdownCursorContextSnapshot: MarkdownCursorContextSnapshot? {
    get { editorSessionState.markdownCursorContextSnapshot }
    nonmutating set { editorSessionState.markdownCursorContextSnapshot = newValue }
  }

  var markdownCursorCompletionSnapshot: MarkdownCompletionContext? {
    get { editorSessionState.markdownCursorCompletionSnapshot }
    nonmutating set { editorSessionState.markdownCursorCompletionSnapshot = newValue }
  }

  var isImageDropTargeted: Bool {
    get { attachmentState.isImageDropTargeted }
    nonmutating set { attachmentState.isImageDropTargeted = newValue }
  }

  var insertedImageMetadataDrafts: [InsertedImageMetadataDraft] {
    get { attachmentState.insertedImageMetadataDrafts }
    nonmutating set { attachmentState.insertedImageMetadataDrafts = newValue }
  }

  var activeInsertedImageMetadataID: UUID? {
    get { attachmentState.activeInsertedImageMetadataID }
    nonmutating set { attachmentState.activeInsertedImageMetadataID = newValue }
  }

  var attachmentImportTask: Task<Void, Never>? {
    get { attachmentState.importTask }
    nonmutating set { attachmentState.importTask = newValue }
  }

  var attachmentImportRequestID: UUID? {
    get { attachmentState.importRequestID }
    nonmutating set { attachmentState.importRequestID = newValue }
  }

  var automaticImageImportToast: MarkdownAutomaticImageImportToast? {
    get { attachmentState.automaticImageImportToast }
    nonmutating set { attachmentState.automaticImageImportToast = newValue }
  }

  var automaticImageImportToastTask: Task<Void, Never>? {
    get { attachmentState.automaticImageImportToastTask }
    nonmutating set { attachmentState.automaticImageImportToastTask = newValue }
  }

  var activeSelectionAIAction: AIPublishingActionKind? {
    get { selectionActionState.activeSelectionAIAction }
    nonmutating set { selectionActionState.activeSelectionAIAction = newValue }
  }

  var selectionAIActionTask: Task<Void, Never>? {
    get { selectionActionState.selectionAIActionTask }
    nonmutating set { selectionActionState.selectionAIActionTask = newValue }
  }

  var selectionAIActionRequestID: UUID? {
    get { selectionActionState.selectionAIActionRequestID }
    nonmutating set { selectionActionState.selectionAIActionRequestID = newValue }
  }

  var isInlineSelectionAIAction: Bool {
    get { selectionActionState.isInlineSelectionAIAction }
    nonmutating set { selectionActionState.isInlineSelectionAIAction = newValue }
  }

  var inlineGhostText: String { selectionActionState.inlineGhostSuggestion?.text ?? "" }

  var inlineGhostTask: Task<Void, Never>? {
    get { selectionActionState.inlineGhostTask }
    nonmutating set { selectionActionState.inlineGhostTask = newValue }
  }

  var inlineGhostRequestID: UUID? {
    get { selectionActionState.inlineGhostRequestID }
    nonmutating set { selectionActionState.inlineGhostRequestID = newValue }
  }

  var aiPromptClipboardTask: Task<Void, Never>? {
    get { selectionActionState.aiPromptClipboardTask }
    nonmutating set { selectionActionState.aiPromptClipboardTask = newValue }
  }

  var aiPromptClipboardRequestID: UUID? {
    get { selectionActionState.aiPromptClipboardRequestID }
    nonmutating set { selectionActionState.aiPromptClipboardRequestID = newValue }
  }

  var selectionActionMessage: String {
    get { selectionActionState.selectionActionMessage }
    nonmutating set { selectionActionState.selectionActionMessage = newValue }
  }

  var selectionEditPreview: AIPublishingSelectionEditPreview? {
    get { selectionActionState.selectionEditPreview }
    nonmutating set { selectionActionState.selectionEditPreview = newValue }
  }

  var isShortcutHelpPresented: Bool {
    get { presentationState.isShortcutHelpPresented }
    nonmutating set { presentationState.isShortcutHelpPresented = newValue }
  }

  var activeWritingContextPanel: MarkdownWritingContextPanel? {
    get { presentationState.activeWritingContextPanel }
    nonmutating set { presentationState.activeWritingContextPanel = newValue }
  }

  var isInternalLinkPickerPresented: Bool {
    get { presentationState.isInternalLinkPickerPresented }
    nonmutating set { presentationState.isInternalLinkPickerPresented = newValue }
  }

  var isDiagnosticsPresented: Bool {
    get { presentationState.isDiagnosticsPresented }
    nonmutating set { presentationState.isDiagnosticsPresented = newValue }
  }

  var isSnippetLibraryPresented: Bool {
    get { presentationState.isSnippetLibraryPresented }
    nonmutating set { presentationState.isSnippetLibraryPresented = newValue }
  }

  var isAITemplateLibraryPresented: Bool {
    get { presentationState.isAITemplateLibraryPresented }
    nonmutating set { presentationState.isAITemplateLibraryPresented = newValue }
  }

  var markdownAnalysis: MarkdownEditorAnalysisSnapshot {
    get { analysisState.markdownAnalysis }
    nonmutating set { analysisState.markdownAnalysis = newValue }
  }

  var markdownAnalysisDraftID: UUID? {
    get { analysisState.markdownAnalysisDraftID }
    nonmutating set { analysisState.markdownAnalysisDraftID = newValue }
  }

  var markdownAnalysisGeneration: UInt64 {
    get { analysisState.markdownAnalysisGeneration }
    nonmutating set { analysisState.markdownAnalysisGeneration = newValue }
  }

  var appliedMarkdownAnalysisGeneration: UInt64 {
    get { analysisState.appliedMarkdownAnalysisGeneration }
    nonmutating set { analysisState.appliedMarkdownAnalysisGeneration = newValue }
  }

  var markdownAnalysisTask: Task<Void, Never>? {
    get { analysisState.markdownAnalysisTask }
    nonmutating set { analysisState.markdownAnalysisTask = newValue }
  }
}

struct MarkdownDuplicateTitleRemovalSnapshot {
  let requestID: UUID
  let draftID: UUID
  let metadataRevision: UInt64
  let bodyRevision: UInt64

  func admits(
    draftID: UUID, metadataRevision: UInt64, storedMetadataRevision: UInt64?,
    buffer: DraftBodyEditorBuffer, expectedBody: String, hasFrontMatterConflict: Bool
  ) -> Bool {
    self.draftID == draftID && buffer.draftID == draftID
      && self.metadataRevision == metadataRevision && storedMetadataRevision == metadataRevision
      && buffer.revision == bodyRevision && buffer.bodyMarkdown == expectedBody
      && !hasFrontMatterConflict
  }
}

struct MarkdownCompletionInsertionState {
  var pending: (requestID: UUID, draftID: UUID, candidate: MarkdownCompletionCandidate)?

  mutating func consume(
    _ outcome: MarkdownTextEditRequestOutcome, currentDraftID: UUID
  ) -> MarkdownCompletionCandidate? {
    guard let pending, pending.requestID == outcome.id else { return nil }
    self.pending = nil
    guard outcome.wasApplied, pending.draftID == currentDraftID else { return nil }
    return pending.candidate
  }
}
