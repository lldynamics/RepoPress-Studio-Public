import Combine
import PublishingCoreSupport
import PublishingWorkbenchCore
import SwiftUI

/// No journal text, file paths or provider error messages belong on the home
/// screen. Resolve actions against the live store again when they are opened.
@MainActor
enum WritingHomeAttention {
  static func includes(_ record: DraftRecoveryRecord, in store: WorkbenchStore) -> Bool {
    let profile = store.activeProfile
    let expected: ArticleDraftScope =
      store.draftListContentScope == .general ? .general : .site(profile.id)
    guard record.scope == expected, record.visibility != .private,
      !profile.isPrivateContentPath((record.repositoryPath ?? "").lowercased()),
      !profile.isPrivateContentPath(profile.markdownPath(for: record.makeDraft()).lowercased())
    else { return false }
    if let draft = store.draft(for: record.draftID) {
      return draft.scope == expected && draft.softwareGuideID == nil
        && store.allowsLocalSearchHistory(for: draft.id)
    }
    return !store.draftVersions.contains { $0.draftID == record.draftID }
  }

  static func failedPublications(_ records: [ReleaseRecord], site: UUID) -> Set<UUID> {
    var results: [UUID: (date: Date, failed: Bool)] = [:]
    for record in records where record.siteProfileID == site {
      switch record.kind {
      case .remotePublishFailure, .directCommit, .reviewBranch, .remoteDirectCommit,
        .remotePreviewBranch, .remoteReviewRequest:
        let ids = record.batchItems.map(\.draftID) + [record.draftID].compactMap { $0 }
        for id in ids where results[id].map({ $0.date < record.createdAt }) ?? true {
          results[id] = (record.createdAt, record.kind == .remotePublishFailure)
        }
      default: continue
      }
    }
    return Set(results.compactMap { $0.value.failed ? $0.key : nil })
  }

  static func articles(in store: WorkbenchStore) -> [WritingHomeView.Article] {
    let failures = failedPublications(store.releaseRecords, site: store.activeProfileID)
    return store.writingHomeDrafts().map { item in
      let draft = item.draft
      var row = WritingHomeView.Article(
        id: draft.id,
        title: draft.title.nilIfEmpty ?? String(localized: "未命名文章"),
        updated: draft.updatedAt, isLocal: draft.isGeneralDraft,
        isReady: draft.articleState == .ready,
        needsReview: item.review, due: draft.reviewDueAt)
      if !row.isLocal {
        if case .failed = store.siteDraftFileSaveStates[draft.id] {
          row.issue = .save
        } else if failures.contains(draft.id) || draft.status == .failed {
          row.issue = .publish
        }
      }
      return row
    }
  }
}

/// Keep changing persistence and recovery signals out of the live editor.
struct WritingHomeWorkspace: View {
  @Environment(\.settingsWorkspaceCommandAction) private var settings
  @ObservedObject var persistence: WorkbenchPersistenceFeatureFacade
  @ObservedObject var publishing: WorkbenchPublishingFeatureFacade
  @ObservedObject var maintenance: WorkbenchSiteMaintenanceFeatureFacade
  let store: WorkbenchStore
  let activeID: UUID?
  let resume: () -> Void
  let open: (UUID) -> Void
  let create: () -> Void
  let importSite: () -> Void
  @State private var recoverySheet = false
  @State private var revision = 0

  var body: some View {
    let _ = revision
    let local = store.draftListContentScope == .general
    let articles = WritingHomeAttention.articles(in: store)
    let recovery = store.pendingDraftRecoveries.count {
      WritingHomeAttention.includes($0, in: store)
    }
    let protected = persistence.isRecoveryWriteProtected
    return WritingHomeView(
      articles: articles, scope: local ? String(localized: "仅本地草稿") : publishing.activeProfile.name,
      isLocal: local, hasRepository: publishing.activeProfile.localRepositoryRootURL != nil,
      canResume: articles.contains { $0.id == activeID },
      resume: resume, open: open, create: create, importSite: importSite,
      recoveryCount: recovery, showRecovery: { recoverySheet = true },
      saveFailed: persistence.lastSaveError != nil || store.draftRecoveryJournalErrorMessage != nil,
      writeProtected: protected,
      resolveSave: {
        if store.isPersistenceRecoveryWriteProtected {
          settings?.open(.data(.backup))
        } else {
          store.save()
        }
      }
    )
    .id(local ? "local" : publishing.activeProfileID.uuidString)
    .sheet(isPresented: $recoverySheet) {
      DraftRecoveryPanel(
        store: store, includesRecord: { WritingHomeAttention.includes($0, in: store) })
    }
    .onReceive(store.$pendingDraftRecoveries.dropFirst()) { _ in revision &+= 1 }
    .onReceive(store.$draftRecoveryJournalErrorMessage.dropFirst()) { _ in revision &+= 1 }
    .onReceive(publishing.draftVersionChanges.dropFirst()) { _ in revision &+= 1 }
  }
}
