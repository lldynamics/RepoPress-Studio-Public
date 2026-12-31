import Combine
import Foundation

private struct WorkbenchEditorLatestAssistantReference: Equatable {
  let draftID: UUID?
  let messageID: UUID?
}

private struct WorkbenchMarkdownEditorSaveDraftContext: Equatable {
  let exists: Bool
  let isGeneralDraft: Bool
  let repositoryPath: String?
}

public enum WorkbenchMarkdownEditorSaveFailureScope: Equatable {
  case application
  case project
}

public struct WorkbenchMarkdownEditorSaveFailurePresentation: Equatable {
  public let scope: WorkbenchMarkdownEditorSaveFailureScope
  public let message: String
  public let canRetry: Bool
}

enum DraftSaveProgress: String {
  case applicationSaving, projectSaving, projectFailed, applicationFailed
  case local, unbound, project

  var pending: Bool {
    switch self {
    case .local, .unbound, .project: return false
    default: return true
    }
  }

  var label: String {
    switch self {
    case .applicationSaving: return CoreL10n.text("正在保存到软件…")
    case .projectSaving: return CoreL10n.text("正在保存到项目…")
    case .projectFailed: return CoreL10n.text("项目保存失败")
    case .applicationFailed: return CoreL10n.text("保存到软件失败")
    case .local: return CoreL10n.text("已保存在软件")
    case .unbound: return CoreL10n.text("已保存在软件，尚未写入项目")
    case .project: return CoreL10n.text("已保存到项目")
    }
  }
}

@MainActor
enum WorkbenchMarkdownEditorSaveStatusProjection {
  static func lastSaveStatus(in store: WorkbenchStore, draftID: UUID) -> String {
    if let error = store.draftRecoveryJournalErrorMessage?.nilIfEmpty { return error }
    return progress(in: store, draftID: draftID)?.label ?? store.lastSaveStatus
  }

  static func hasUnsavedChanges(in store: WorkbenchStore, draftID: UUID) -> Bool {
    progress(in: store, draftID: draftID)?.pending ?? store.hasUnsavedChanges
  }

  static func ownsCheckpoint(_ store: WorkbenchStore, _ draftID: UUID) -> Bool {
    let ids = store.persistenceStore.modifiedDraftIDs
    // A single-document workspace can also receive an unscoped manual save.
    return ids.contains(draftID)
      || (ids.isEmpty && store.drafts.count == 1
        && store.draft(for: draftID)?.isGeneralDraft == true)
  }

  static func progress(in store: WorkbenchStore, draftID: UUID) -> DraftSaveProgress? {
    if store.draftRecoveryJournalErrorMessage?.nilIfEmpty != nil { return .applicationFailed }
    guard let draft = store.draft(for: draftID) else { return nil }
    let file = store.siteDraftFileSaveStates[draftID]
    if !draft.isGeneralDraft, case .failed = file { return .projectFailed }
    if store.persistenceStore.lastSaveError?.nilIfEmpty != nil { return .applicationFailed }
    // The latest completed project write predates any live typing in this buffer.
    if store.publishingStore.draftBodyEditorBuffers[draftID]?.isDirty == true {
      return .applicationSaving
    }
    if !draft.isGeneralDraft, case .pending = file { return .projectSaving }
    if store.hasUnsavedChanges && ownsCheckpoint(store, draftID) { return .applicationSaving }
    if draft.isGeneralDraft { return .local }
    return draft.repositoryPath?.nilIfEmpty == nil ? .unbound : .project
  }
}

/// A per-editor projection that avoids forwarding every change from the broad
/// publishing, persistence, and AI stores. In particular, token-by-token AI
/// chat updates do not invalidate the Markdown editor while the assistant
/// message identity remains unchanged.
@MainActor
public final class WorkbenchMarkdownEditorFeatureFacade: ObservableObject {
  private unowned let store: WorkbenchStore
  private var trackedDraftID: UUID
  private var cancellables = Set<AnyCancellable>()

  public init(store: WorkbenchStore, draftID: UUID) {
    self.store = store
    trackedDraftID = draftID

    // Observe only the tracked draft's metadata projection.  The source array
    // may be shared by the publishing store, but an unrelated draft changing
    // cannot produce an editor facade event after this projection is compared.
    observeValue(
      store.publishingStore.documents.$drafts
        .map { [weak self] drafts in
          self?.trackedDraftMetadataProjection(in: drafts)
        }
    )
    // A profile update matters only when it is the profile used by this
    // editor.  General drafts follow the active profile as their editing
    // context; site drafts retain their owning profile.
    observeValue(
      store.publishingStore.$profiles
        .map { [weak self] profiles in
          self?.trackedProfileProjection(in: profiles)
        }
    )
    observeValue(
      store.publishingStore.$activeProfileID
        .map { [weak self] activeProfileID in
          guard let self,
            let draft = self.store.drafts.first(where: { $0.id == self.trackedDraftID }),
            draft.isGeneralDraft
          else {
            return UUID?.none
          }
          return activeProfileID
        }
    )
    observeValue(store.publishingStore.documents.$customMarkdownSnippets)
    observeValue(
      store.publishingStore.$editorFocusRequest
        .map { [weak self] request -> EditorFocusRequest? in
          guard let self, request?.draftID == self.trackedDraftID else { return nil }
          return request
        }
    )
    observeValue(store.aiWorkspaceStore.publisher(for: \.aiTokenAvailability))
    observeValue(store.aiWorkspaceStore.publisher(for: \.isAIActionRunning))

    store.aiStore.$aiDraftSuggestionStateRevision
      .map { [weak self] _ -> AIPublishingMetadataSuggestion? in
        guard let self else { return nil }
        return self.store.aiMetadataSuggestion(for: self.trackedDraftID)
      }
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)

    store.publishingStore.draftBodyEditorBufferWillChange
      .sink { [weak self] changedDraftID in
        guard let self, self.trackedDraftID == changedDraftID else { return }
        self.objectWillChange.send()
      }
      .store(in: &cancellables)

    Publishers.CombineLatest(
      store.aiWorkspaceStore.publisher(for: \.aiChatDraftID),
      store.aiWorkspaceStore.publisher(for: \.aiChatMessages)
    )
    .map { draftID, messages in
      WorkbenchEditorLatestAssistantReference(
        draftID: draftID,
        messageID: messages.last(where: { $0.role == .assistant })?.id
      )
    }
    .removeDuplicates()
    .dropFirst()
    .sink { [weak self] _ in self?.objectWillChange.send() }
    .store(in: &cancellables)
  }

  public var editorFocusRequest: EditorFocusRequest? {
    store.editorFocusRequest
  }

  public var drafts: [ArticleDraft] {
    store.drafts
  }

  public var customMarkdownSnippets: [MarkdownSnippet] {
    store.customMarkdownSnippets
  }

  public var lastSaveStatus: String {
    WorkbenchMarkdownEditorSaveStatusProjection.lastSaveStatus(
      in: store,
      draftID: trackedDraftID
    )
  }

  public var hasUnsavedChanges: Bool {
    WorkbenchMarkdownEditorSaveStatusProjection.hasUnsavedChanges(
      in: store,
      draftID: trackedDraftID
    )
  }

  public var isAIActionRunning: Bool {
    store.isAIActionRunning
  }

  public var aiTokenAvailability: KeychainTokenAvailability {
    store.aiTokenAvailability
  }

  public var aiMetadataSuggestion: AIPublishingMetadataSuggestion? {
    store.aiMetadataSuggestion(for: trackedDraftID)
  }

  public func trackDraft(_ draftID: UUID) {
    guard trackedDraftID != draftID else { return }
    trackedDraftID = draftID
    objectWillChange.send()
  }

  public func profile(for draft: ArticleDraft) -> SiteProfile {
    store.profile(for: draft)
  }

  public func draftBodyEditorBuffer(for draftID: UUID) -> DraftBodyEditorBuffer {
    store.draftBodyEditorBuffer(for: draftID)
  }

  public func latestAssistantMessage(for draftID: UUID) -> AIPublishingChatMessage? {
    guard store.aiChatDraftID == draftID else { return nil }
    return store.aiChatMessages.last { $0.role == .assistant }
  }

  public func preflightIssues(for draft: ArticleDraft) -> [PreflightIssue] {
    store.preflightIssues(for: draft)
  }

  private func trackedDraftMetadataProjection(in drafts: [ArticleDraft])
    -> ArticleDraftEditorObservationProjection?
  {
    drafts.first(where: { $0.id == trackedDraftID })?.editorObservationProjection
  }

  private func trackedProfileProjection(in profiles: [SiteProfile]) -> SiteProfile? {
    let trackedDraft = store.drafts.first(where: { $0.id == trackedDraftID })
    let profileID =
      trackedDraft?.isGeneralDraft == true
      ? store.activeProfileID
      : trackedDraft?.siteProfileID ?? store.activeProfileID
    return profiles.first(where: { $0.id == profileID })
  }

  private func observeValue<P: Publisher>(_ publisher: P)
  where P.Failure == Never, P.Output: Equatable {
    publisher
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
  }
}

/// A toolbar-scoped save projection. Persistence transitions should repaint
/// the save indicator without invalidating the 100k-character composer root.
@MainActor
public final class WorkbenchMarkdownEditorSaveStatusFeatureFacade: ObservableObject {
  private unowned let store: WorkbenchStore
  private var trackedDraftID: UUID
  private var lastTrackedSiteSaveState: SiteDraftFileSaveState?
  private var lastPersistenceHasUnsavedChanges: Bool
  private var cancellables = Set<AnyCancellable>()
  /// Advances only when a write that belongs to the currently tracked editor
  /// completes successfully. Consumers can use it as an animation trigger
  /// without inferring completion from an unrelated clean state.
  public private(set) var saveCompletionRevision: UInt64 = 0

  public init(store: WorkbenchStore, draftID: UUID) {
    self.store = store
    trackedDraftID = draftID
    lastTrackedSiteSaveState = store.siteDraftFileSaveStates[draftID]
    lastPersistenceHasUnsavedChanges = store.persistenceStore.hasUnsavedChanges

    store.persistenceStore.$hasUnsavedChanges
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] hasUnsavedChanges in
        self?.handlePersistenceChange(hasUnsavedChanges)
      }
      .store(in: &cancellables)
    observeValue(
      store.persistenceStore.$modifiedDraftIDs.map { [weak self] ids in
        self.map { ids.contains($0.trackedDraftID) } ?? false
      })
    // Live typing intentionally suppresses broad editor notifications.
    // Publish only transitions into and out of this draft's dirty state.
    store.publishingStore.draftBodyEditorBufferDidChange
      .filter { [weak self] in $0 == self?.trackedDraftID }
      .map { [weak self] id in
        self?.store.publishingStore.draftBodyEditorBuffers[id]?.isDirty == true
      }
      .removeDuplicates()
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
    observeValue(store.persistenceStore.$status)
    observeValue(store.$draftRecoveryJournalErrorMessage)

    observeValue(
      store.$siteDraftFileSaveFailures.map { [weak self] failures in
        self.flatMap { failures[$0.trackedDraftID] }
      }
    )

    store.$siteDraftFileSaveStates
      .map { [weak self] states in
        self.flatMap { states[$0.trackedDraftID] }
      }
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] state in
        self?.handleTrackedSiteSaveStateChange(state)
      }
      .store(in: &cancellables)

    store.publishingStore.documents.$drafts
      .map { [weak self] drafts -> WorkbenchMarkdownEditorSaveDraftContext? in
        guard let self else { return nil }
        guard let draft = drafts.first(where: { $0.id == self.trackedDraftID }) else {
          return WorkbenchMarkdownEditorSaveDraftContext(
            exists: false,
            isGeneralDraft: false,
            repositoryPath: nil
          )
        }
        return WorkbenchMarkdownEditorSaveDraftContext(
          exists: true,
          isGeneralDraft: draft.isGeneralDraft,
          repositoryPath: draft.repositoryPath
        )
      }
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
  }

  public var lastSaveStatus: String {
    WorkbenchMarkdownEditorSaveStatusProjection.lastSaveStatus(
      in: store,
      draftID: trackedDraftID
    )
  }

  public var hasUnsavedChanges: Bool {
    WorkbenchMarkdownEditorSaveStatusProjection.hasUnsavedChanges(
      in: store,
      draftID: trackedDraftID
    )
  }

  public var saveFailure: WorkbenchMarkdownEditorSaveFailurePresentation? {
    guard store.drafts.contains(where: { $0.id == trackedDraftID }) else {
      if let recoveryError = store.draftRecoveryJournalErrorMessage?.nilIfEmpty {
        return WorkbenchMarkdownEditorSaveFailurePresentation(
          scope: .application,
          message: recoveryError,
          canRetry: false
        )
      }
      return store.persistenceStore.lastSaveError?.nilIfEmpty.map {
        WorkbenchMarkdownEditorSaveFailurePresentation(
          scope: .application,
          message: $0,
          canRetry: false
        )
      }
    }
    if let recoveryError = store.draftRecoveryJournalErrorMessage?.nilIfEmpty {
      return WorkbenchMarkdownEditorSaveFailurePresentation(
        scope: .application,
        message: recoveryError,
        canRetry: !store.isPersistenceRecoveryWriteProtected
      )
    }
    if case .some(.failed(_, let message)) = store.siteDraftFileSaveStates[trackedDraftID] {
      return WorkbenchMarkdownEditorSaveFailurePresentation(
        scope: .project,
        message: message,
        canRetry: true
      )
    }
    // A different article's project write failure is not an application-save
    // failure for this editor. Project errors above are already draft-scoped.
    if let error = store.persistenceStore.lastSaveError?.nilIfEmpty {
      return WorkbenchMarkdownEditorSaveFailurePresentation(
        scope: .application,
        message: error,
        canRetry: !store.isPersistenceRecoveryWriteProtected
      )
    }
    return nil
  }

  public var hasProjectFileConflict: Bool {
    store.siteDraftFileSaveFailures[trackedDraftID]?.reason == .externalChange
  }

  /// A short label for the always-visible toolbar leaf. Detailed errors stay
  /// in the disclosure instead of changing the editor's layout on each save.
  public var shortSaveStatus: String {
    if let failure = saveFailure {
      switch failure.scope {
      case .application: return CoreL10n.text("保存到软件失败")
      case .project:
        return hasProjectFileConflict
          ? CoreL10n.text("项目文件冲突") : CoreL10n.text("项目保存失败")
      }
    }
    return lastSaveStatus
  }

  public func retrySave() {
    guard let failure = saveFailure,
      failure.canRetry,
      let draft = store.drafts.first(where: { $0.id == trackedDraftID })
    else { return }
    switch failure.scope {
    case .application:
      _ = store.saveCurrentStateSynchronously()
    case .project:
      guard case .some(.failed) = store.siteDraftFileSaveStates[trackedDraftID] else { return }
      let draftID = draft.id
      store.flushDraftBodyEditorBuffer(for: draftID)
      // Automatic saves deliberately leave known failures alone. An explicit
      // retry must revalidate the project file, using the article selected when
      // the user clicked rather than whichever article this facade tracks later.
      Task { [weak store] in
        _ = await store?.writeSiteDraftToProject(draftID: draftID)
      }
    }
  }

  public func trackDraft(_ draftID: UUID) {
    guard trackedDraftID != draftID else { return }
    trackedDraftID = draftID
    // Navigation is not a save. Establish a fresh baseline so a draft that is
    // already clean cannot be mistaken for the completion of the prior one.
    lastTrackedSiteSaveState = store.siteDraftFileSaveStates[draftID]
    lastPersistenceHasUnsavedChanges = store.persistenceStore.hasUnsavedChanges
    objectWillChange.send()
  }

  private func handleTrackedSiteSaveStateChange(_ state: SiteDraftFileSaveState?) {
    let previousState = lastTrackedSiteSaveState
    lastTrackedSiteSaveState = state
    if case .pending = previousState, case .saved = state,
      store.publishingStore.draftBodyEditorBuffers[trackedDraftID]?.isDirty != true
    {
      saveCompletionRevision &+= 1
    }
    objectWillChange.send()
  }

  private func handlePersistenceChange(_ hasUnsavedChanges: Bool) {
    let previouslyHadUnsavedChanges = lastPersistenceHasUnsavedChanges
    lastPersistenceHasUnsavedChanges = hasUnsavedChanges

    // Site drafts have their own write lifecycle above. A global persistence
    // success may have been caused by another draft or another feature, so it
    // must never animate this editor as a completed project-file write.
    if trackedDraftIsGeneral,
      WorkbenchMarkdownEditorSaveStatusProjection.ownsCheckpoint(store, trackedDraftID),
      store.publishingStore.draftBodyEditorBuffers[trackedDraftID]?.isDirty != true,
      previouslyHadUnsavedChanges,
      !hasUnsavedChanges
    {
      saveCompletionRevision &+= 1
    }
    objectWillChange.send()
  }

  private var trackedDraftIsGeneral: Bool {
    store.drafts.first(where: { $0.id == trackedDraftID })?.isGeneralDraft == true
  }

  private func observeValue<P: Publisher>(_ publisher: P)
  where P.Failure == Never, P.Output: Equatable {
    publisher
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
  }
}
