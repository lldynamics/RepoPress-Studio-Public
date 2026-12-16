import Combine
import Foundation

/// Lives only while the inspector disclosure is open. Invalidate immediately
/// on edits, even those staged without notifying broad editor observers.
@MainActor
public final class ArticleLinkRecommendationController: ObservableObject {
  @Published public private(set) var revision: UInt64 = 0
  @Published public private(set) var suggestions: [ArticleLinkRecommendation]?

  private let store: WorkbenchStore
  private let sourceID: UUID
  private var observers = Set<AnyCancellable>()

  public init(store: WorkbenchStore, sourceID: UUID) {
    self.store = store
    self.sourceID = sourceID
    store.$draftMutationRevision.dropFirst()
      .sink { [weak self] _ in self?.invalidate() }
      .store(in: &observers)
    store.publishingStore.$activeProfileID.dropFirst()
      .sink { [weak self] _ in self?.invalidate() }
      .store(in: &observers)
    store.publishingStore.$profiles.dropFirst()
      .sink { [weak self] _ in self?.invalidate() }
      .store(in: &observers)
    store.publishingStore.draftBodyEditorBufferDidChange
      .filter { $0 == sourceID }
      .sink { [weak self] _ in self?.invalidate() }
      .store(in: &observers)
  }

  private func invalidate() {
    suggestions = nil
    revision &+= 1
  }

  public func refresh() async {
    guard !Task.isCancelled else { return }
    let baseline = revision
    let profile = store.activeProfile
    let drafts = store.drafts
    let body = store.draftBodyEditorBuffer(for: sourceID).bodyMarkdown
    let task = Task.detached(priority: .utility) { [sourceID] in
      try SiteMaintenanceService().articleLinkRecommendations(
        sourceID: sourceID, body: body, drafts: drafts, profile: profile)
    }
    let result = await withTaskCancellationHandler {
      await task.result
    } onCancel: {
      task.cancel()
    }
    guard !Task.isCancelled, baseline == revision else { return }
    // The local matcher only throws on cancellation. Never publish stale matches.
    guard case .success(let matches) = result else { return }
    suggestions = matches
  }

  /// Validate and act within the same main-actor turn. The snapshot has been
  /// cleared synchronously if the source, target, route index or profile changed.
  public func validatedSuggestion(
    _ item: ArticleLinkRecommendation, selectedDraftID: UUID?
  ) -> ArticleLinkRecommendation? {
    let profile = store.activeProfile
    guard selectedDraftID == sourceID, suggestions?.contains(item) == true,
      let source = store.draft(for: sourceID),
      ArticleLinkRecommendation.supports(source, in: profile),
      let target = store.draft(for: item.id),
      let current = ArticleLinkRecommendation(target: target, profile: profile),
      current.destination == item.destination, current.title == item.title
    else { return nil }
    return item
  }
}
