import Combine
import Foundation

/// Window-local shortcuts to the release ledger. Only an in-flight push and its
/// final receipt are held here, never a second copy of the patch or a poller.
@MainActor
final class WorkspaceArticleUpdateTracker: ObservableObject {
  struct Item: Identifiable {
    let id: UUID
    let profileID: UUID
    let draftID: UUID
    let title: String
    var outcome: WorkspacePublishSession.Outcome?
  }

  @Published private(set) var items: [Item] = []

  var isPushing: Bool { items.first.map { $0.outcome == nil } ?? false }

  func begin(_ id: UUID, update: CompactArticleUpdate) {
    let item = Item(
      id: id, profileID: update.profileID, draftID: update.draftID, title: update.title)
    items.insert(item, at: 0)
  }

  func finish(_ id: UUID, outcome: WorkspacePublishSession.Outcome) -> Bool {
    guard let index = items.firstIndex(where: { $0.id == id && $0.outcome == nil }) else {
      return false
    }
    items[index].outcome = outcome
    return true
  }

  func cancelPendingAuthorization() {
    items.removeAll { $0.outcome == nil }
  }

  func dismiss(_ id: UUID) {
    items.removeAll { $0.id == id && $0.outcome != nil }
  }
}

extension WorkspacePublishSession {
  enum Phase: Equatable {
    case idle
    case preparing(Target)
    case publishing(Target)
    case preparingPushRetry
    case pushingRetry
  }

  var isBusy: Bool { phase != .idle }
  var isBackgroundPublishing: Bool { isPublishing && articleUpdates.isPushing }

  var floatingProgressTitle: String? {
    presentsSheet || isBackgroundPublishing ? nil : progressTitle
  }

  var isPublishing: Bool {
    switch phase {
    case .publishing, .pushingRetry: true
    case .idle, .preparing, .preparingPushRetry: false
    }
  }

  var progressTitle: String? {
    switch phase {
    case .idle: nil
    case .preparing(.article): String(localized: "正在准备发布这篇文章…")
    case .preparing(.all): String(localized: "正在准备发布全部变更…")
    case .publishing: String(localized: "正在提交并推送…")
    case .preparingPushRetry: String(localized: "正在核对未完成的推送…")
    case .pushingRetry: String(localized: "正在重新推送…")
    }
  }
}
