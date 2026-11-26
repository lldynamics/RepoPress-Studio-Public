import Foundation
import PublishingMarkdownCore

/// A reviewable snapshot of the records removed with a site configuration.
/// The captured values also keep a confirmation from applying after its contents change.
public struct SiteProfileDeletionImpact: Equatable, Sendable {
  public let profileID: UUID
  public let profileName: String
  let profileSnapshot: SiteProfile
  let draftSnapshots: [ArticleDraft]
  let recycledDraftSnapshots: [RecycledDraft]
  let versionSnapshots: [DraftVersionSnapshot]
  let snippetSnapshots: [MarkdownSnippet]
  let cleanupRequestSnapshots: [DraftRepositoryCleanupRequest]

  public var draftCount: Int { draftSnapshots.count }
  public var recycledDraftCount: Int { recycledDraftSnapshots.count }
  public var versionCount: Int { versionSnapshots.count }
  public var snippetCount: Int { snippetSnapshots.count }
  public var cleanupRequestCount: Int { cleanupRequestSnapshots.count }

}

struct SiteProfileDeletionSelection {
  let profile: SiteProfile
  let drafts: [ArticleDraft]
  let recycledDrafts: [RecycledDraft]
  let versions: [DraftVersionSnapshot]
  let snippets: [MarkdownSnippet]
  let cleanupRequests: [DraftRepositoryCleanupRequest]
  let editorSessionStates: [UUID: MarkdownEditorSessionState]

  var impact: SiteProfileDeletionImpact {
    SiteProfileDeletionImpact(
      profileID: profile.id,
      profileName: profile.name,
      profileSnapshot: profile,
      draftSnapshots: drafts,
      recycledDraftSnapshots: recycledDrafts,
      versionSnapshots: versions,
      snippetSnapshots: snippets,
      cleanupRequestSnapshots: cleanupRequests
    )
  }
}

extension PublishingStore {
  func profileDeletionSelection(for profile: SiteProfile) -> SiteProfileDeletionSelection {
    let profileID = profile.id
    let removedDrafts = drafts.filter { $0.belongs(toSiteProfileID: profileID) }
    let removedRecycledDrafts = recycledDrafts.filter {
      $0.draft.belongs(toSiteProfileID: profileID)
    }
    let removedDraftIDs = Set(removedDrafts.map(\.id) + removedRecycledDrafts.map(\.id))
    let survivingDraftsByID = Dictionary(
      (drafts + recycledDrafts.map(\.draft))
        .filter { !removedDraftIDs.contains($0.id) }
        .map { ($0.id, $0) },
      uniquingKeysWith: { active, _ in active }
    )
    let removedVersions = draftVersions.filter { version in
      removedDraftIDs.contains(version.draftID)
        || ((version.draft.siteProfileID == profileID
          || version.draft.belongs(toSiteProfileID: profileID))
          && survivingDraftsByID[version.draftID] == nil)
    }

    return SiteProfileDeletionSelection(
      profile: profile,
      drafts: removedDrafts,
      recycledDrafts: removedRecycledDrafts,
      versions: removedVersions,
      snippets: customMarkdownSnippets.filter { $0.siteProfileID == profileID },
      cleanupRequests: draftRepositoryCleanupRequests.filter { $0.siteProfileID == profileID },
      editorSessionStates: markdownEditorSessionStates.filter { removedDraftIDs.contains($0.key) }
    )
  }

  func activeProfileDeletionImpact() -> SiteProfileDeletionImpact? {
    guard profiles.count > 1,
      let profile = profiles.first(where: { $0.id == activeProfileID })
    else { return nil }
    return profileDeletionSelection(for: profile).impact
  }
}
