import Combine
import Foundation
import Observation

/// A narrow observation boundary for the Writing list.
///
/// Draft body text, derived word counts and content-write timestamps are
/// intentionally absent from the draft projection.  A body autosave therefore
/// updates the publishing store without rebuilding the sidebar's projection
/// tree.  List-visible metadata still invalidates this store, while task
/// badges and repository/privacy context have explicit, independent inputs.
@MainActor
@Observable
public final class DraftListStore {
  private let documents: DocumentStore
  private let navigation: any DraftListNavigationReadModel
  private let auxiliary: any DraftListAuxiliaryReadModel
  @ObservationIgnored private var cancellables = Set<AnyCancellable>()
  let presentationDidChange = CurrentValueSubject<UInt64, Never>(0)

  public private(set) var presentationRevision: UInt64 = 0
  public private(set) var taskQueueStateVersion = 0
  public private(set) var articleStatusRevision: UInt64 = 0
  @ObservationIgnored private(set) var searchIndexBuildCount = 0
  @ObservationIgnored private var searchIndexCache: [SearchIndexCacheKey: DraftSearchIndex] = [:]
  @ObservationIgnored private var lastPresentationInput: PresentationInput?
  // @Published emits from willSet. A structural publisher can therefore send
  // the list its one required notification before the store exposes the new
  // value to a fingerprint read. The next explicit boundary synchronizes the
  // fingerprint without issuing a duplicate notification.
  @ObservationIgnored private var presentationInputNeedsSynchronization = false
  @ObservationIgnored private var presentationInputSynchronizationGeneration: UInt64 = 0

  public init(
    documents: DocumentStore,
    navigation: any DraftListNavigationReadModel,
    auxiliary: any DraftListAuxiliaryReadModel
  ) {
    self.documents = documents
    self.navigation = navigation
    self.auxiliary = auxiliary
    // Structural changes are an O(1) fallback. Ordinary metadata mutations
    // enter through WorkbenchStore's explicit invalidation boundary, so a
    // body flush never walks the draft collection merely to suppress a UI
    // notification afterward.
    documents.$drafts
      .map(\.count)
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] _ in
        self?.invalidatePresentation()
      }
      .store(in: &cancellables)

    observe(
      Publishers.CombineLatest(
        navigation.profilesDidChange,
        navigation.activeProfileIDDidChange
      )
      .map { profiles, activeProfileID in
        SearchProfileProjection(
          activeProfileID: activeProfileID,
          profiles: profiles.map(ProfileProjection.init).sorted {
            $0.id.uuidString < $1.id.uuidString
          }
        )
      }
    )
    observe(navigation.contentScopeDidChange)
    observeTaskQueueValue(auxiliary.repositoryReportDidChange)
    observe(auxiliary.masksPrivateContentDidChange)
    auxiliary.articleStatusDidChange
      .sink { [weak self] _ in self?.articleStatusRevision &+= 1 }
      .store(in: &cancellables)
    _ = recordCurrentPresentationInputIfChanged()
  }

  /// Compatibility read only. Selection observation belongs to each window's
  /// navigation boundary; selecting a draft does not invalidate list metadata.
  public var selectedDraftID: UUID? {
    navigation.selectedDraftID
  }

  public var contentScope: DraftListContentScope {
    _ = presentationRevision
    return navigation.contentScope
  }

  public var repositoryReport: RepositoryScanReport? {
    _ = taskQueueStateVersion
    return auxiliary.repositoryReport
  }

  /// Returns a long-lived index for the requested corpus.  Metadata, privacy,
  /// profile and site-scope changes all advance presentationRevision, while
  /// body-only autosaves intentionally leave this cache untouched.
  public func searchIndex(for corpus: DraftSearchCorpus) -> DraftSearchIndex {
    let key = SearchIndexCacheKey(
      revision: presentationRevision,
      corpus: corpus,
      masksPrivateContent: auxiliary.masksPrivateContent
    )
    if let cached = searchIndexCache[key] {
      return cached
    }

    let drafts: [ArticleDraft]
    switch corpus {
    case .activeSite:
      drafts = navigation.visibleDrafts
    case .allDrafts:
      drafts = documents.drafts
    }
    let index = DraftSearchIndex(
      drafts: drafts,
      profile: { [navigation] draft in navigation.profile(for: draft) },
      masksPrivateContent: key.masksPrivateContent,
      revision: presentationRevision
    )
    searchIndexBuildCount += 1
    searchIndexCache[key] = index
    if searchIndexCache.count > 4 {
      searchIndexCache = searchIndexCache.filter { $0.key.revision == presentationRevision }
    }
    return index
  }

  /// Kept as a read-only compatibility projection for list views that still
  /// use the image workbench's independent refresh token.  It is deliberately
  /// not observed by this store because image refresh is not list topology.
  public var imageInputRevision: UInt64 {
    auxiliary.imageInputRevision
  }

  /// Invalidates task badges without changing the folder/search projection.
  func invalidateTaskQueueState() {
    taskQueueStateVersion += 1
  }

  func invalidatePresentation() {
    presentationInputNeedsSynchronization = true
    presentationInputSynchronizationGeneration &+= 1
    let synchronizationGeneration = presentationInputSynchronizationGeneration
    presentationRevision &+= 1
    presentationDidChange.send(presentationRevision)
    searchIndexCache.removeAll(keepingCapacity: true)
    // If no explicit Workbench boundary follows this publisher event (privacy
    // settings and navigation can take that path), synchronize after willSet
    // has committed. The generation prevents an older deferred read from
    // overwriting a newer input.
    Task { @MainActor [weak self] in
      guard let self,
        self.presentationInputNeedsSynchronization,
        self.presentationInputSynchronizationGeneration == synchronizationGeneration
      else { return }
      self.lastPresentationInput = self.currentPresentationInput()
      self.presentationInputNeedsSynchronization = false
    }
  }

  func invalidatePresentationAndTaskQueueState(
    suppressDuplicatePresentation _: Bool = false
  ) {
    // The compatibility flag is redundant with property-level observation:
    // unchanged presentation inputs always leave presentation consumers warm.
    // Metadata edits schedule both an immediate cache refresh and a delayed
    // preflight refresh.  The latter must not rebuild the same list a second
    // time when no list input has changed in between. Repository/task-only
    // publishers use `invalidateTaskQueueState()` independently.
    let input = currentPresentationInput()
    if presentationInputNeedsSynchronization {
      presentationInputNeedsSynchronization = false
      lastPresentationInput = input
      taskQueueStateVersion += 1
      return
    }
    if lastPresentationInput != input {
      lastPresentationInput = input
      presentationRevision &+= 1
      presentationDidChange.send(presentationRevision)
      taskQueueStateVersion += 1
      searchIndexCache.removeAll(keepingCapacity: true)
      return
    }

    // A delayed metadata preflight carries the same list input as the
    // immediate edit. Advance the semantic task token; Observation updates
    // task consumers without invalidating presentation or search consumers.
    taskQueueStateVersion += 1
  }

  private struct SearchIndexCacheKey: Hashable {
    let revision: UInt64
    let corpus: DraftSearchCorpus
    let masksPrivateContent: Bool
  }

  private struct PresentationInput: Equatable {
    let drafts: [ArticleDraftListMetadataProjection]
    let activeProfileID: UUID
    let contentScope: DraftListContentScope
    let profiles: [ProfileProjection]
    let masksPrivateContent: Bool
  }

  private func currentPresentationInput() -> PresentationInput {
    PresentationInput(
      drafts: documents.drafts.map(\.listMetadataProjection),
      activeProfileID: navigation.activeProfileID,
      contentScope: navigation.contentScope,
      profiles: navigation.profiles.map(ProfileProjection.init).sorted {
        $0.id.uuidString < $1.id.uuidString
      },
      masksPrivateContent: auxiliary.masksPrivateContent
    )
  }

  @discardableResult
  private func recordCurrentPresentationInputIfChanged() -> Bool {
    let input = currentPresentationInput()
    guard input != lastPresentationInput else { return false }
    lastPresentationInput = input
    return true
  }

  private func observe<P: Publisher>(_ publisher: P)
  where P.Failure == Never, P.Output: Equatable {
    publisher
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] _ in
        self?.invalidatePresentation()
      }
      .store(in: &cancellables)
  }

  private func observeTaskQueueValue<P: Publisher>(_ publisher: P)
  where P.Failure == Never, P.Output: Equatable {
    publisher
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] _ in
        self?.invalidateTaskQueueState()
      }
      .store(in: &cancellables)
  }

  private struct ProfileProjection: Equatable {
    let id: UUID
    let contentRoot: String
    let markdownPathPattern: String

    init(_ profile: SiteProfile) {
      id = profile.id
      contentRoot = profile.contentRoot
      markdownPathPattern = profile.markdownPathPattern
    }
  }

  private struct SearchProfileProjection: Equatable {
    let activeProfileID: UUID
    let profiles: [ProfileProjection]
  }
}
