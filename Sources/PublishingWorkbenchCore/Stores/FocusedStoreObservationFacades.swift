import Combine
import Foundation
import PublishingPreviewCore

/// A draft-scoped live projection for the Markdown editor and its Inspector
/// consumers. It observes only the tracked draft's buffer and selection;
/// unrelated drafts and broad PublishingStore mutations stay outside the
/// observation boundary.
@MainActor
public final class WorkbenchMarkdownEditorLiveContextFeatureFacade: ObservableObject {
  private struct Projection: Equatable {
    let bodyMarkdown: String
    let bodyRevision: UInt64
    let activeEditorSelection: ActiveEditorSelection?
    let validatedSelectionRange: NSRange?
  }

  private unowned let store: WorkbenchStore
  private var trackedDraftID: UUID
  private var lastProjection: Projection
  private var cancellables = Set<AnyCancellable>()

  public init(store: WorkbenchStore, draftID: UUID) {
    self.store = store
    trackedDraftID = draftID
    lastProjection = Self.projection(
      for: draftID,
      documents: store.publishingStore.documents,
      session: store.publishingStore.documentSession
    )

    store.publishingStore.documentSession.draftBodyEditorBufferDidChange
      .sink { [weak self] changedDraftID in
        guard let self, self.trackedDraftID == changedDraftID else { return }
        self.publishProjectionIfChanged()
      }
      .store(in: &cancellables)

    store.publishingStore.documentSession.activeEditorSelectionDidChange
      .sink { [weak self] changedDraftID in
        guard let self, self.trackedDraftID == changedDraftID else { return }
        self.publishProjectionIfChanged()
      }
      .store(in: &cancellables)
  }

  public var bodyMarkdown: String {
    currentProjection.bodyMarkdown
  }

  public var bodyRevision: UInt64 {
    currentProjection.bodyRevision
  }

  /// The raw active selection for the tracked draft. Consumers that need a
  /// text range should use `validatedSelectionRange` instead.
  public var activeEditorSelection: ActiveEditorSelection? {
    currentProjection.activeEditorSelection
  }

  /// A range is exposed only when its UTF-16 count and selected text still
  /// match the live editor buffer. A zero-length caret remains valid.
  public var validatedSelectionRange: NSRange? {
    currentProjection.validatedSelectionRange
  }

  public func trackDraft(_ draftID: UUID) {
    guard trackedDraftID != draftID else { return }
    trackedDraftID = draftID
    lastProjection = Self.projection(
      for: draftID,
      documents: store.publishingStore.documents,
      session: store.publishingStore.documentSession
    )
    objectWillChange.send()
  }

  private var currentProjection: Projection {
    Self.projection(
      for: trackedDraftID,
      documents: store.publishingStore.documents,
      session: store.publishingStore.documentSession
    )
  }

  private func publishProjectionIfChanged() {
    let projection = currentProjection
    guard projection != lastProjection else { return }
    lastProjection = projection
    objectWillChange.send()
  }

  private static func projection(
    for draftID: UUID,
    documents: DocumentStore,
    session documentSession: DocumentSessionStore
  ) -> Projection {
    let buffer =
      documentSession.draftBodyEditorBuffers[draftID]
      ?? DraftBodyEditorBuffer(
        draftID: draftID,
        bodyMarkdown: documents.draft(for: draftID)?.bodyMarkdown ?? "",
        revision: 0,
        isDirty: false
      )
    let selection =
      documentSession.activeEditorSelection?.draftID == draftID
      ? documentSession.activeEditorSelection
      : nil
    let validatedRange: NSRange?
    if let selection {
      validatedRange = Self.validatedRange(for: selection, in: buffer.bodyMarkdown)
    } else {
      validatedRange = nil
    }
    return Projection(
      bodyMarkdown: buffer.bodyMarkdown,
      bodyRevision: buffer.revision,
      activeEditorSelection: selection,
      validatedSelectionRange: validatedRange
    )
  }

  private static func validatedRange(
    for selection: ActiveEditorSelection,
    in bodyMarkdown: String
  ) -> NSRange? {
    let source = bodyMarkdown as NSString
    let range = selection.range
    guard selection.bodyUTF16Count == source.length,
      range.location >= 0,
      range.length >= 0,
      range.location <= source.length,
      range.length <= source.length - range.location
    else {
      return nil
    }
    guard range.length == 0 || source.substring(with: range) == selection.selectedText else {
      return nil
    }
    return range
  }
}

/// Observation boundary for related-content recommendations. Import progress,
/// search updates and unrelated document details do not invalidate this section.
@MainActor
public final class KnowledgeRelatedChaptersFeatureFacade: ObservableObject {
  private unowned let store: KnowledgeStore
  private var cancellables = Set<AnyCancellable>()

  public init(store: KnowledgeStore) {
    self.store = store
    observe(store.$relatedChapters)
    observe(store.$isLoadingRelatedChapters)
    observe(store.$selectedDocumentID)
    observe(store.$documents)
  }

  public var recommendations: [KnowledgeRelatedChapter] {
    store.relatedChapters
  }

  public var isLoading: Bool {
    store.isLoadingRelatedChapters
  }

  public var usesChapterTerminology: Bool {
    store.selectedDocument?.kind == .book
  }

  public func select(_ recommendation: KnowledgeRelatedChapter) {
    store.selectRelatedChapter(recommendation)
  }

  private func observe<P: Publisher>(_ publisher: P) where P.Failure == Never {
    publisher
      .dropFirst()
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
  }
}

/// Observation boundary for the library-health sheet. Selection, search,
/// annotations and recommendation changes stay outside this view.
@MainActor
public final class KnowledgeLibraryHealthFeatureFacade: ObservableObject {
  private unowned let store: KnowledgeStore
  private var cancellables = Set<AnyCancellable>()

  public init(store: KnowledgeStore) {
    self.store = store
    observe(store.$healthSnapshot)
    observe(store.$isLoadingHealth)
    observe(store.$isBusy)
    observe(store.$lastError)
    observe(store.$documents)
  }

  public var healthSnapshot: KnowledgeLibraryHealthSnapshot? {
    store.healthSnapshot
  }

  public var isLoading: Bool {
    store.isLoadingHealth
  }

  public var isBusy: Bool {
    store.isBusy
  }

  public var lastError: String? {
    store.lastError
  }

  public var hasDocuments: Bool {
    !store.documents.isEmpty
  }

  public func documentTitle(for id: UUID) -> String? {
    store.documents.first { $0.id == id }?.title
  }

  public func refreshLibraryHealth() async {
    _ = await store.refreshLibraryHealth()
  }

  public func localContentRepairPreviews() async -> [KnowledgeSourceRefreshPreview]? {
    await store.localContentRepairPreviews()
  }

  public func applyLocalContentRepairs(
    _ previews: [KnowledgeSourceRefreshPreview]
  ) async -> Bool {
    await store.applyLocalContentRepairs(previews)
  }

  public func rebuildAllSemanticIndex() async {
    await store.rebuildAllSemanticIndex()
  }

  private func observe<P: Publisher>(_ publisher: P) where P.Failure == Never {
    publisher
      .dropFirst()
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
  }
}

/// Observation boundary for preview controls and the shared preview window. Draft edits,
/// repository scans, AI streaming and deployment polling do not redraw it.
@MainActor
public final class WorkbenchLocalSitePreviewFeatureFacade: ObservableObject {
  private unowned let store: WorkbenchStore
  private var cancellables = Set<AnyCancellable>()

  public init(store: WorkbenchStore) {
    self.store = store
    observe(store.publishingStore.$activeProfileID)
    observe(store.publishingStore.$selectedDraftID.removeDuplicates())
    observe(store.publishingStore.publishSession.$localSitePreviewPlan)
    observe(store.publishingStore.publishSession.$localSitePreviewRuntimeStatus)
    observe(store.publishingStore.publishSession.$localSitePreviewRefreshToken)
  }

  public var activeProfileID: UUID {
    store.activeProfileID
  }

  public var plan: LocalSitePreviewPlan? {
    store.localSitePreviewPlan
  }

  public var selectedDraftID: UUID? {
    store.selectedDraftID
  }

  public var runtimeStatus: LocalSitePreviewRuntimeStatus {
    store.localSitePreviewRuntimeStatus
  }

  public var refreshToken: UInt64 {
    store.publishingStore.localSitePreviewRefreshToken
  }

  public func start() -> LocalSitePreviewStartDisposition {
    store.publishingStore.refreshLocalSitePreviewPlan(
      for: store.activeProfile,
      repositoryReport: store.repositoryReport(for: store.activeProfile)
    )
    return store.publishingStore.startLocalSitePreview()
  }

  /// A page editor belongs to the repository it opened, even if another window changes sites.
  public func startSitePagePreview(profileID: UUID, root: URL, includeDrafts: Bool)
    -> LocalSitePreviewStartDisposition
  {
    let profile = store.activeProfile
    let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
    guard profile.id == profileID,
      profile.localRepositoryRootURL?.standardizedFileURL.resolvingSymlinksInPath().path == rootPath
    else { return .failed(CoreL10n.text("本地预览计划不属于当前站点，请重新检查后再启动。")) }
    store.publishingStore.refreshLocalSitePreviewPlan(
      for: profile, repositoryReport: store.repositoryReport(for: profile)
    )
    guard let plan, plan.siteKind == .jinfang, plan.executionIdentity?.profileID == profileID,
      plan.executionIdentity?.canonicalRootPath == rootPath
    else { return .failed(CoreL10n.text("本地预览依赖检查未通过。")) }
    if includeDrafts && !plan.includesDrafts,
      let disposition = setJinfangPreviewIncludesDrafts(true)
    {
      return disposition
    }
    if runtimeStatus.isRunning { return .started }
    return store.publishingStore.startLocalSitePreview()
  }

  public func authorizeAndStart(
    _ request: LocalSitePreviewAuthorizationRequest
  ) -> LocalSitePreviewStartDisposition {
    store.publishingStore.authorizeAndStartLocalSitePreview(request)
  }

  public func stop() {
    store.stopLocalSitePreview()
  }

  public func refreshStatus() {
    store.refreshLocalSitePreviewRuntimeStatus()
  }

  @discardableResult
  public func reload() -> LocalSitePreviewStartDisposition? {
    store.publishingStore.reloadLocalSitePreview()
  }

  @discardableResult
  public func setJinfangPreviewIncludesDrafts(_ includeDrafts: Bool)
    -> LocalSitePreviewStartDisposition?
  {
    store.publishingStore.setJinfangPreviewIncludesDrafts(
      includeDrafts, profile: store.activeProfile,
      repositoryReport: store.repositoryReport(for: store.activeProfile)
    )
  }

  public func verifyReachability() async {
    await store.verifyLocalSitePreviewReachability()
  }

  public func openSettings() {
    store.selectSection(.sync)
  }

  private func observe<P: Publisher>(_ publisher: P) where P.Failure == Never {
    publisher
      .dropFirst()
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
  }
}

/// Observation boundary for the repository workspace. Repository operations
/// are intentionally observed as one cohesive feature store, while publishing
/// updates are limited to the active profile, selected draft metadata and the
/// preview/release state rendered by this workspace. AI streams, editor body
/// buffers, knowledge imports and maintenance progress remain outside it.
@MainActor
public final class WorkbenchRepositoryWorkspaceObservationFacade: ObservableObject {
  private var cancellables = Set<AnyCancellable>()

  init(store: WorkbenchStore) {
    store.repositoryStore.objectWillChange
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)

    observe(
      Publishers.CombineLatest(
        store.publishingStore.$profiles,
        store.publishingStore.$activeProfileID
      )
      .compactMap { profiles, activeProfileID in
        profiles.first(where: { $0.id == activeProfileID })
      }
      .removeDuplicates()
    )
    observe(
      Publishers.CombineLatest(
        store.publishingStore.documents.$drafts,
        store.publishingStore.$selectedDraftID
      )
      .map { drafts, selectedDraftID in
        selectedDraftID.flatMap { selectedDraftID in
          drafts.first(where: { $0.id == selectedDraftID })?.metadataProjection
        }
      }
      .removeDuplicates()
    )
    observe(store.publishingStore.publishSession.$localPublishReadiness)
    observe(store.publishingStore.publishSession.$remotePublishPreviewSnapshot)
    observe(store.publishingStore.publishSession.$localSitePreviewPlan)
    observe(store.publishingStore.publishSession.$localSitePreviewRuntimeStatus)
    observe(store.publishingStore.publishSession.$publishActionFeedback)
    observe(store.publishingStore.publishSession.$releaseRecords)
    observe(store.deploymentStore.$deploymentStatusSnapshots)
  }

  private func observe<P: Publisher>(_ publisher: P) where P.Failure == Never {
    publisher
      .dropFirst()
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
  }
}

/// Observation boundary for release history. It follows only the release
/// ledger, remote-publish busy state and deployment status/polling inputs used
/// by that page, avoiding redraws from unrelated workbench features.
@MainActor
public final class WorkbenchReleaseHistoryObservationFacade: ObservableObject {
  private var cancellables = Set<AnyCancellable>()

  init(store: WorkbenchStore) {
    observe(
      Publishers.CombineLatest(
        store.publishingStore.$profiles,
        store.publishingStore.$activeProfileID
      )
      .compactMap { profiles, activeProfileID in
        profiles.first(where: { $0.id == activeProfileID })
      }
      .removeDuplicates()
    )
    observe(
      store.publishingStore.documents.$drafts.map { drafts in
        Dictionary(uniqueKeysWithValues: drafts.map { ($0.id, $0.scope) })
      }.removeDuplicates()
    )
    observe(store.publishingStore.publishSession.$batchPublishPlan)
    observe(store.publishingStore.publishSession.$releaseRecords)
    observe(store.publishingStore.publishSession.$executionRecords)
    observe(store.publishingStore.publishSession.$publishActionFeedback)
    observe(store.repositoryStore.$isRemoteRepositoryPublishing)
    observe(store.repositoryStore.$localRepositoryReleaseHistory)
    observe(store.repositoryStore.$remotePublicationEvidence)
    observe(store.deploymentStore.$deploymentStatusSnapshots)
    observe(store.deploymentStore.$articleTrackingClock)
    observe(store.deploymentStore.$deploymentStatusHistory)
    observe(store.deploymentStore.$isDeploymentStatusChecking)
    observe(store.deploymentStore.$deploymentStatusMessage)
    observe(store.deploymentStore.$deploymentPollingSettings)
    observe(store.deploymentStore.$deploymentPollingState)
    observe(store.deploymentStore.$deploymentTokenAvailability)
  }

  private func observe<P: Publisher>(_ publisher: P) where P.Failure == Never {
    publisher
      .dropFirst()
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
  }
}

/// Observation boundary for the one-click publishing inspector. It follows
/// only the plan, remote transport, checks and feedback rendered by that
/// inspector, so editor typing and unrelated workspaces remain isolated.
@MainActor
public final class WorkbenchPublishDrawerObservationFacade: ObservableObject {
  private var cancellables = Set<AnyCancellable>()

  init(store: WorkbenchStore) {
    store.configureDraftPreflightInputObservationIfNeeded()
    store.publishingStore.publishSession.draftPublishStatusDidChange
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
    observe(store.publishingStore.publishSession.$batchPublishPlan)
    observe(store.publishingStore.publishSession.$batchRemotePublishPreviewSnapshot)
    observe(store.publishingStore.publishSession.$remoteRepositoryConflictSession)
    observe(store.publishingStore.publishSession.$isBatchPublishPlanRefreshing)
    observe(store.publishingStore.publishSession.$localPublishReadiness)
    observe(store.publishingStore.$imageWorkbenchReport)
    observe(store.publishingStore.publishSession.$isLocalRepositoryMutationRunning)
    observe(store.publishingStore.publishSession.$publishActionFeedback)
    observe(store.repositoryStore.$repositoryTokenAvailability)
    observe(store.repositoryStore.$isRemoteRepositoryChecking)
    observe(store.repositoryStore.$isRemoteRepositoryPublishing)
    observe(store.repositoryStore.$remoteRepositoryPublishProgress)
    observe(store.aiWorkspaceStore.publisher(for: \.seoSocialPreviewSnapshots))

    store.imageStore.objectWillChange
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
  }

  private func observe<P: Publisher>(_ publisher: P) where P.Failure == Never {
    publisher
      .dropFirst()
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
  }
}
