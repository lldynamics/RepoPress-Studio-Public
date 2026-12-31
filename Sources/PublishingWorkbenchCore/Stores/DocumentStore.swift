import Combine
import Foundation

/// Durable article-domain state.
///
/// Site navigation and publishing progress deliberately remain outside this
/// store.  This object is the sole mutable home for article collections and
/// their durable lifecycle records.
@MainActor
public final class DocumentStore: ObservableObject {
  @Published public internal(set) var drafts: [ArticleDraft] {
    didSet {
      // Body, metadata and count updates keep the same positions, including
      // the first position of any duplicate ID in a recovered workspace.
      let current = drafts
      if oldValue.count != current.count
        || current.indices.contains(where: { oldValue[$0].id != current[$0].id })
      {
        rebuildDraftIndex()
      }
    }
  }
  @Published public internal(set) var customMarkdownSnippets: [MarkdownSnippet]
  @Published public internal(set) var draftVersions: [DraftVersionSnapshot]
  @Published public internal(set) var recycledDrafts: [RecycledDraft]
  @Published public internal(set) var draftRepositoryCleanupRequests:
    [DraftRepositoryCleanupRequest]
  private var draftIndexByID: [UUID: Int] = [:]

  init(
    drafts: [ArticleDraft],
    customMarkdownSnippets: [MarkdownSnippet],
    draftVersions: [DraftVersionSnapshot],
    recycledDrafts: [RecycledDraft],
    draftRepositoryCleanupRequests: [DraftRepositoryCleanupRequest]
  ) {
    self.drafts = drafts
    self.customMarkdownSnippets = customMarkdownSnippets
    self.draftVersions = draftVersions
    self.recycledDrafts = recycledDrafts
    self.draftRepositoryCleanupRequests = draftRepositoryCleanupRequests
    rebuildDraftIndex()
  }

  public func draft(for draftID: UUID) -> ArticleDraft? {
    guard let index = draftIndex(for: draftID) else { return nil }
    return drafts[index]
  }

  func draftIndex(for draftID: UUID) -> Int? {
    guard let index = draftIndexByID[draftID],
      drafts.indices.contains(index),
      drafts[index].id == draftID
    else { return nil }
    return index
  }

  private func rebuildDraftIndex() {
    var index: [UUID: Int] = [:]
    index.reserveCapacity(drafts.count)
    for (offset, draft) in drafts.enumerated() where index[draft.id] == nil {
      index[draft.id] = offset
    }
    draftIndexByID = index
  }
}
