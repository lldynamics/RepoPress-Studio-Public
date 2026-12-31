import Combine
import Foundation
import PublishingCoreSupport

@MainActor
public final class KnowledgeStore: ObservableObject {
  public var notePreferences: KnowledgeNoteSnapshotPreferences { service.notePreferences }
  public var allowsCloudTransfers: Bool { service.allowsCloudTransfers }
  let service: KnowledgeLibraryService

  public func applyLocalEmbeddingConfiguration(
    _ configuration: KnowledgeLocalEmbeddingConfiguration
  ) async {
    let service = service
    await Task.detached(priority: .utility) {
      service.applyLocalEmbeddingConfiguration(configuration)
    }.value
  }

  public func setCacheRetentionEnabled(_ isEnabled: Bool, generation: UInt64) async {
    // Opening a database may hold its initialization lock; never wait for it on AppKit's thread.
    let service = service
    await Task.detached(priority: .utility) {
      service.setCacheRetentionEnabled(isEnabled, generation: generation)
    }.value
  }

  let noteCloudSyncAdapter: KnowledgeNoteCloudSyncAdapter
  let noteCloudSyncEngine: RPNoteCloudSyncEngine
  private let operationEventRecorder: (@MainActor @Sendable (KnowledgeImportEvent) -> Void)?
  let smartCollectionService = KnowledgeSmartCollectionService()
  var searchTask: Task<Void, Never>?
  var selectedTextTask: Task<Void, Never>?
  var selectedCapturedTextTask: Task<Void, Never>?
  var relatedChaptersTask: Task<Void, Never>?
  var backlinksProjectionGeneration: UInt64 = 0
  var beforeBacklinksProjectionPublication: (@MainActor () async -> Void)?
  var documentInsightsTask: Task<Void, Never>?
  var articleBacklinksTask: Task<Void, Never>?
  var articleBacklinksTargetID: String?
  var startupReloadTask: Task<Void, Never>?
  /// Test-only synchronization point for proving that an accepted write still
  /// refreshes its projection when the initiating UI task is cancelled.
  var afterAcceptedMutationBeforeProjection: (@MainActor () async -> Void)?
  private var knowledgeMutationTail: Task<Void, Never>?
  private var knowledgeMutationTailGeneration: UInt64 = 0
  private var acceptedKnowledgeMutationGeneration: UInt64 = 0
  private var busyOperationIDs = Set<UUID>()
  var lastImportRetryAction: (@MainActor () async -> Void)?
  var visibleDocumentsCacheRevision: UInt64?
  var visibleDocumentsCache: [KnowledgeDocument] = []
  var visibleSearchResultsCacheRevision: UInt64?
  var visibleSearchResultsCache: [KnowledgeSearchResult] = []
  var navigationSnapshotRevision: UInt64?
  var navigationSnapshotDay: Date?
  var navigationSnapshot = KnowledgeNavigationSnapshot.empty
  var navigationSavedCollectionsCache: [KnowledgeSavedCollection] = []
  var navigationSavedCollectionCounts: [KnowledgeSavedCollection: Int] = [:]
  #if DEBUG
    private(set) var visibleDocumentsSnapshotBuildCount = 0
    private(set) var visibleSearchResultsSnapshotBuildCount = 0
    var navigationSnapshotBuildCount = 0
    var navigationSavedCollectionCountBuildCount = 0
  #endif

  @Published public internal(set) var listPresentationRevision: UInt64 = 0
  @Published public internal(set) var navigationRevision: UInt64 = 0
  @Published public internal(set) var documents: [KnowledgeDocument] = [] {
    didSet {
      invalidateListPresentation()
      invalidateNavigationSnapshot()
      refreshSearchAfterKnowledgeMutation()
    }
  }
  @Published public internal(set) var recycledDocuments: [KnowledgeRecycledDocument] = []
  @Published public internal(set) var folders: [KnowledgeFolder] = [] {
    didSet {
      let oldHierarchy = oldValue.map { ($0.id, $0.parentID) }
      let newHierarchy = folders.map { ($0.id, $0.parentID) }
      guard !oldHierarchy.elementsEqual(newHierarchy, by: ==) else { return }
      invalidateListPresentation()
      invalidateNavigationSnapshot()
    }
  }
  @Published public internal(set) var searchResults: [KnowledgeSearchResult] = [] {
    didSet { invalidateListPresentation() }
  }
  @Published public internal(set) var selectedSearchResult: KnowledgeSearchResult?
  @Published public internal(set) var selectedResultQuery = ""
  @Published public var selectedDocumentID: UUID?
  @Published public internal(set) var folderScope: KnowledgeFolderScope = .all {
    didSet { invalidateListPresentation() }
  }
  @Published public internal(set) var kindFilter: KnowledgeDocumentKindFilter = .all {
    didSet { invalidateListPresentation() }
  }
  @Published public internal(set) var documentSort = KnowledgeDocumentSort() {
    didSet { invalidateListPresentation() }
  }
  @Published public internal(set) var searchFilter = KnowledgeSearchFilter() {
    didSet { invalidateListPresentation() }
  }
  @Published public internal(set) var selectedDocumentText = ""
  /// The revision for which the reading projection was requested. A document
  /// ID is stable across source refreshes, so it alone cannot safely identify
  /// the text currently shown by the inspector.
  @Published public internal(set) var selectedDocumentTextRevisionID: UUID?
  @Published public internal(set) var isLoadingSelectedDocumentText = false
  @Published public internal(set) var selectedDocumentTextError: String?
  @Published public internal(set) var selectedDocumentCapturedText: String?
  @Published public internal(set) var selectedDocumentCapturedTextRevisionID: UUID?
  @Published public internal(set) var isLoadingSelectedDocumentCapturedText = false
  @Published public internal(set) var selectedDocumentCapturedTextError: String?
  @Published public internal(set) var searchText = "" {
    didSet { invalidateListPresentation() }
  }
  @Published public internal(set) var isSearching = false
  @Published public internal(set) var isBusy = false
  @Published public internal(set) var isImporting = false
  @Published public internal(set) var importProgress: Double?
  @Published public internal(set) var importOperationTitle: String?
  @Published public internal(set) var lastImportFailure: String?
  @Published public internal(set) var lastImportRecoveryMessage: String?
  @Published public internal(set) var statusMessage: String?
  @Published public internal(set) var lastError: String?
  @Published public internal(set) var pinnedDocumentIDs: Set<UUID> = [] {
    didSet {
      invalidateListPresentation()
      invalidateNavigationSnapshot()
      if pinnedDocumentIDs != oldValue { refreshSearchAfterKnowledgeMutation() }
    }
  }
  @Published public internal(set) var relatedChapters: [KnowledgeRelatedChapter] = []
  @Published public internal(set) var isLoadingRelatedChapters = false
  @Published public internal(set) var annotations: [KnowledgeAnnotation] = []
  @Published public internal(set) var backlinks: [KnowledgeBacklink] = []
  @Published public internal(set) var articleBacklinks: [KnowledgeBacklink] = []
  @Published public internal(set) var isLoadingArticleBacklinks = false
  @Published public internal(set) var revisions: [KnowledgeDocumentRevision] = []
  @Published public internal(set) var healthSnapshot: KnowledgeLibraryHealthSnapshot?
  @Published public internal(set) var isLoadingHealth = false
  @Published public internal(set) var noteCloudSyncStatus: RPNoteCloudSyncStatus = .disabled
  @Published public internal(set) var noteCloudSyncErrors: [UUID: String] = [:]

  public init(
    service: KnowledgeLibraryService = KnowledgeLibraryService(),
    startsAutomaticServices: Bool = true,
    operationEventRecorder:
      (@MainActor @Sendable (KnowledgeImportEvent) -> Void)? = nil
  ) {
    self.service = service
    let cloudAdapter = KnowledgeNoteCloudSyncAdapter(service: service)
    noteCloudSyncAdapter = cloudAdapter
    let entitlementCheck: (@Sendable () -> Bool)?
    if service.allowsCloudTransfers {
      entitlementCheck = nil
    } else {
      entitlementCheck = { false }
    }
    noteCloudSyncEngine = RPNoteCloudSyncEngine(
      adapter: cloudAdapter, isEnabled: false, entitlementCheck: entitlementCheck)
    self.operationEventRecorder = operationEventRecorder
    guard startsAutomaticServices else { return }
    startupReloadTask = Task { [weak self] in
      guard let self else { return }
      await noteCloudSyncAdapter.setRemoteApplyHandler { [weak self] in
        await self?.reloadAfterRemoteNoteCloudApply()
      }
      await performReload()
      if service.allowsCloudTransfers,
        service.notePreferences.bool(forKey: "knowledgeNoteICloudAutoBackupEnabled")
      {
        _ = try? await createAutomaticNoteSnapshotIfDue()
      }
      startupReloadTask = nil
    }
    if service.allowsCloudTransfers,
      service.notePreferences.bool(forKey: "knowledgeNoteICloudSyncEnabled")
    {
      Task { [weak self] in await self?.startNoteCloudSync() }
    }
  }

  public func createICloudNoteSnapshot(_ package: RPNotePackage) async throws
    -> KnowledgeNoteSnapshotCreation
  {
    let service = service
    return try await Task.detached(priority: .userInitiated) {
      try KnowledgeNoteSnapshotBackupService.createICloudSnapshot(package, service: service)
    }.value
  }

  public func startNoteCloudSync() async {
    guard service.allowsCloudTransfers else { return }
    do {
      try await noteCloudSyncEngine.setEnabled(true)
      noteCloudSyncStatus = await noteCloudSyncEngine.currentStatus()
      noteCloudSyncErrors = await noteCloudSyncEngine.noteErrors()
    } catch {
      noteCloudSyncStatus = .failed(error.localizedDescription)
    }
  }

  public func confirmNoteCloudAccountChangeAndStart() async {
    guard service.allowsCloudTransfers else { return }
    do {
      try await noteCloudSyncEngine.setEnabled(true)
      try await noteCloudSyncEngine.confirmAccountChangeAndStart()
      noteCloudSyncStatus = await noteCloudSyncEngine.currentStatus()
      noteCloudSyncErrors = await noteCloudSyncEngine.noteErrors()
    } catch {
      noteCloudSyncStatus = .failed(error.localizedDescription)
    }
  }

  public func confirmNoteCloudZoneRecoveryAndStart() async {
    guard service.allowsCloudTransfers else { return }
    do {
      try await noteCloudSyncEngine.setEnabled(true)
      try await noteCloudSyncEngine.confirmZoneRecoveryAndStart()
      noteCloudSyncStatus = await noteCloudSyncEngine.currentStatus()
      noteCloudSyncErrors = await noteCloudSyncEngine.noteErrors()
    } catch {
      noteCloudSyncStatus = .failed(error.localizedDescription)
    }
  }

  public func stopNoteCloudSync() async {
    do {
      try await noteCloudSyncEngine.setEnabled(false)
      noteCloudSyncStatus = await noteCloudSyncEngine.currentStatus()
    } catch {
      noteCloudSyncStatus = .failed(error.localizedDescription)
    }
  }

  public func refreshNoteCloudSync() async {
    guard service.allowsCloudTransfers else { return }
    do {
      try await noteCloudSyncEngine.syncNow()
      noteCloudSyncStatus = await noteCloudSyncEngine.currentStatus()
      noteCloudSyncErrors = await noteCloudSyncEngine.noteErrors()
    } catch {
      noteCloudSyncStatus = .failed(error.localizedDescription)
    }
  }

  public func refreshNoteCloudSyncStatus() async {
    noteCloudSyncStatus = await noteCloudSyncEngine.currentStatus()
    noteCloudSyncErrors = await noteCloudSyncEngine.noteErrors()
  }

  private func reloadAfterRemoteNoteCloudApply() async {
    await performQueuedKnowledgeMutation {}
    await reloadAfterAcceptedMutation()
    await refreshNoteCloudSyncStatus()
    if service.allowsCloudTransfers,
      service.notePreferences.bool(forKey: "knowledgeNoteICloudAutoBackupEnabled")
    {
      _ = try? await createAutomaticNoteSnapshotIfDue()
    }
  }

  func recordKnowledgeImportEvent(
    outcome: KnowledgeImportEvent.Outcome,
    result: KnowledgeImportResult? = nil
  ) {
    operationEventRecorder?(
      KnowledgeImportEvent(
        outcome: outcome,
        createdItemCount: result?.insertedCount,
        updatedItemCount: result?.updatedCount,
        skippedItemCount: result?.skippedCount
      )
    )
  }

  func knowledgeImportOutcome(for result: KnowledgeImportResult) -> KnowledgeImportEvent.Outcome {
    let changedCount = result.insertedCount + result.updatedCount
    if changedCount > 0, result.skippedCount > 0 { return .partial }
    if changedCount > 0 { return .succeeded }
    return .recorded
  }

  public var rootURL: URL {
    service.rootURL
  }

  deinit {
    searchTask?.cancel()
    selectedTextTask?.cancel()
    selectedCapturedTextTask?.cancel()
    relatedChaptersTask?.cancel()
    documentInsightsTask?.cancel()
    articleBacklinksTask?.cancel()
    startupReloadTask?.cancel()
    knowledgeMutationTail?.cancel()
  }

  public var selectedDocument: KnowledgeDocument? {
    guard let selectedDocumentID else { return nil }
    return documents.first { $0.id == selectedDocumentID }
  }

  public var smartCollections: [KnowledgeSmartCollection] {
    navigationDocumentSnapshot().smartCollections
  }

  public var backlinkGroups: [KnowledgeBacklinkGroup] {
    Dictionary(grouping: backlinks) { backlink in
      "\(backlink.targetKind.rawValue):\(backlink.targetID)"
    }
    .values
    .compactMap(KnowledgeBacklinkGroup.init(backlinks:))
    .sorted {
      if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
      return $0.id < $1.id
    }
  }

  public func smartCollections(
    kind: KnowledgeSmartCollectionKind
  ) -> [KnowledgeSmartCollection] {
    smartCollections.filter { $0.rule.kind == kind }
  }

  public func smartCollection(
    rule: KnowledgeSmartCollectionRule
  ) -> KnowledgeSmartCollection? {
    smartCollections.first { $0.rule == rule }
  }

  public var visibleDocuments: [KnowledgeDocument] {
    if visibleDocumentsCacheRevision == listPresentationRevision {
      return visibleDocumentsCache
    }
    let candidates: [KnowledgeDocument]
    if searchText.trimmedForPublishing.isEmpty {
      candidates = documents
    } else {
      var seen = Set<UUID>()
      candidates = visibleSearchResults.compactMap { result in
        seen.insert(result.document.id).inserted ? result.document : nil
      }
    }
    let filtered =
      searchText.trimmedForPublishing.isEmpty
      ? candidates.filter(currentScopeMatcher())
      : candidates
    let result = documentSort.sorted(filtered)
    #if DEBUG
      visibleDocumentsSnapshotBuildCount += 1
    #endif
    visibleDocumentsCache = result
    visibleDocumentsCacheRevision = listPresentationRevision
    return result
  }

  public var visibleSearchResults: [KnowledgeSearchResult] {
    if visibleSearchResultsCacheRevision == listPresentationRevision {
      return visibleSearchResultsCache
    }
    let result = searchFilter.filtered(
      searchResults,
      isInCurrentCollection: searchFilter.scope == .allLibrary
        ? { _ in true } : currentScopeMatcher()
    )
    #if DEBUG
      visibleSearchResultsSnapshotBuildCount += 1
    #endif
    visibleSearchResultsCache = result
    visibleSearchResultsCacheRevision = listPresentationRevision
    return result
  }

  private func invalidateListPresentation() {
    listPresentationRevision &+= 1
    visibleDocumentsCacheRevision = nil
    visibleSearchResultsCacheRevision = nil
  }

  func invalidateNavigationSnapshot() {
    navigationRevision &+= 1
    navigationSnapshotRevision = nil
    navigationSnapshotDay = nil
    navigationSavedCollectionsCache = []
    navigationSavedCollectionCounts = [:]
  }

  /// Keeps the presentation busy state truthful when several asynchronous
  /// knowledge operations overlap. Every operation receives its own lease, so
  /// one completion cannot mark the store idle while another is still running.
  func beginBusyOperation() -> UUID {
    let operationID = UUID()
    busyOperationIDs.insert(operationID)
    isBusy = true
    return operationID
  }

  func finishBusyOperation(_ operationID: UUID) {
    busyOperationIDs.remove(operationID)
    isBusy = !busyOperationIDs.isEmpty
  }

  /// Serializes all Store-originated knowledge writes in FIFO order. The tail
  /// is intentionally never cancelled by a waiting caller: once accepted, a
  /// persistence request either reaches the service or reports its real error.
  func performQueuedKnowledgeMutation(
    _ operation: @escaping @MainActor () async -> Void
  ) async {
    acceptedKnowledgeMutationGeneration &+= 1
    let generation = acceptedKnowledgeMutationGeneration
    let predecessor = knowledgeMutationTail
    let task = Task { @MainActor in
      if let predecessor { await predecessor.value }
      await operation()
      refreshSearchAfterKnowledgeMutation()
    }
    knowledgeMutationTail = task
    knowledgeMutationTailGeneration = generation
    await task.value
  }

  func performQueuedKnowledgeMutation<T: Sendable>(
    _ operation: @escaping @MainActor () async throws -> T
  ) async throws -> T {
    acceptedKnowledgeMutationGeneration &+= 1
    let generation = acceptedKnowledgeMutationGeneration
    let predecessor = knowledgeMutationTail
    let resultTask = Task<T, Error> { @MainActor in
      if let predecessor { await predecessor.value }
      do {
        let result = try await operation()
        refreshSearchAfterKnowledgeMutation()
        return result
      } catch {
        refreshSearchAfterKnowledgeMutation()
        throw error
      }
    }
    let tail = Task<Void, Never> {
      do {
        _ = try await resultTask.value
      } catch {
        // The result task's caller observes the error; the FIFO tail only waits
        // for completion so a failed mutation cannot block later requests.
      }
    }
    knowledgeMutationTail = tail
    knowledgeMutationTailGeneration = generation
    return try await resultTask.value
  }

  func flushKnowledgeMutations() async {
    while let tail = knowledgeMutationTail {
      let generation = knowledgeMutationTailGeneration
      await tail.value
      guard knowledgeMutationTailGeneration == generation else { continue }
      return
    }
  }

  func currentKnowledgeMutationGeneration() -> UInt64 {
    acceptedKnowledgeMutationGeneration
  }

  func waitAfterAcceptedMutationBeforeProjection() async {
    await afterAcceptedMutationBeforeProjection?()
  }

  /// Every accepted persistence mutation advances the generation immediately,
  /// so an in-flight search may finish before the mutation's projection work
  /// has returned to its caller. Re-run the active query after the mutation
  /// completes (including failure) to avoid leaving `isSearching` stuck or
  /// retaining a result snapshot from before the mutation.
  func refreshSearchAfterKnowledgeMutation() {
    guard !searchText.trimmedForPublishing.isEmpty else {
      searchTask?.cancel()
      isSearching = false
      return
    }
    // The documents/pins observers repeat this after the authoritative
    // projection is installed. Never infer that ordering from Task.yield().
    updateSearchText(searchText)
  }
}
