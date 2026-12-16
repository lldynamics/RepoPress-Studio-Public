import Foundation
import PublishingBackupCore
import PublishingDomainContracts

/// Checks the destination publish paths after the user has mapped source sites.
/// General drafts have no publish path until they are assigned to a site.
public enum WorkspaceExchangePathConflictService {
  public static func previewConflicts(
    package: WorkspaceExchangePackage,
    profileMappings: [UUID: WorkspaceExchangeProfileMapping],
    slugOverrides: [UUID: String],
    skippedDraftIDs: Set<UUID>,
    existingProfiles: [SiteProfile],
    existingDrafts: [ArticleDraft]
  ) async throws -> [WorkspaceExchangePublishPathConflict] {
    try await WorkspaceExchangeTransferService.perform {
      var selected = package
      if !skippedDraftIDs.isEmpty {
        selected.payload.drafts.removeAll { skippedDraftIDs.contains($0.id) }
      }
      return try conflicts(
        package: selected, profileMappings: profileMappings,
        slugOverrides: slugOverrides.filter { !skippedDraftIDs.contains($0.key) },
        existingProfiles: existingProfiles, existingDrafts: existingDrafts)
    }
  }

  public static func conflicts(
    package: WorkspaceExchangePackage,
    profileMappings: [UUID: WorkspaceExchangeProfileMapping],
    slugOverrides: [UUID: String] = [:],
    existingProfiles: [SiteProfile],
    existingDrafts: [ArticleDraft]
  ) throws -> [WorkspaceExchangePublishPathConflict] {
    try Task.checkCancellation()
    if !slugOverrides.isEmpty {
      let siteIDs = Set(package.payload.drafts.lazy.filter { $0.scope == "site" }.map(\.id))
      guard slugOverrides.keys.allSatisfy(siteIDs.contains) else {
        throw WorkspaceExchangeError.invalidReference("Slug 调整只能应用于包内站点草稿")
      }
    }

    let sourceProfilesByID = Dictionary(
      uniqueKeysWithValues: package.payload.profiles.map { ($0.id, $0) })
    let existingProfilesByID = Dictionary(
      uniqueKeysWithValues: existingProfiles.map { ($0.id, $0) })
    var destinations = Set<UUID>()
    var incomingCounts: [Key: Int] = [:]
    var candidates: [Candidate] = []
    candidates.reserveCapacity(package.payload.drafts.count)
    for sourceDraft in package.payload.drafts where sourceDraft.scope == "site" {
      try Task.checkCancellation()
      guard let sourceProfileID = sourceDraft.sourceProfileID,
        let mapping = profileMappings[sourceProfileID]
      else {
        throw WorkspaceExchangeError.invalidReference("站点草稿缺少目标配置映射")
      }

      let destination: Destination
      let profile: SiteProfile
      switch mapping {
      case .existing(let destinationID):
        guard let existing = existingProfilesByID[destinationID] else {
          throw WorkspaceExchangeError.invalidReference("目标站点配置已不存在")
        }
        destinations.insert(destinationID)
        destination = .existing(destinationID)
        profile = existing
      case .importAsNewProfile:
        guard let source = sourceProfilesByID[sourceProfileID],
          let siteKind = SiteKind(rawValue: source.siteKind)
        else {
          throw WorkspaceExchangeError.invalidReference("来源站点配置无法重建")
        }
        destination = .new(sourceProfileID)
        profile = SiteProfile(
          id: sourceProfileID,
          name: source.name,
          siteKind: siteKind,
          repoOwner: source.repoOwner,
          repoName: source.repoName,
          branch: source.branch
        )
      }

      let slug = slugOverrides[sourceDraft.id] ?? sourceDraft.slug
      if slugOverrides[sourceDraft.id] != nil {
        guard slug == slug.trimmingCharacters(in: .whitespacesAndNewlines),
          !slug.contains("/"), !slug.contains("\\"),
          SlugService.isValid(slug, rule: profile.slugValidationRule)
        else { throw WorkspaceExchangeError.invalidSlug(slug) }
      }
      let draft = try WorkspaceExchangeFrontMatterAdapter.draft(
        from: sourceDraft, profile: profile, scope: .site(profile.id),
        slugOverride: slugOverrides[sourceDraft.id])
      let path = profile.markdownPath(for: draft)
      let key = Key(destination: destination, path: path.lowercased())
      incomingCounts[key, default: 0] += 1
      candidates.append(
        Candidate(
          sourceDraftID: sourceDraft.id,
          title: sourceDraft.title,
          slug: slug,
          key: key,
          profileName: profile.name,
          path: path
        ))
    }

    // An unrelated site's articles and paths cannot collide with this package.
    var existingMatches = Set<Key>()
    if !destinations.isEmpty {
      for draft in existingDrafts {
        try Task.checkCancellation()
        guard case .site(let id) = draft.scope, destinations.contains(id),
          let profile = existingProfilesByID[id]
        else { continue }
        let key = Key(
          destination: .existing(id), path: profile.markdownPath(for: draft).lowercased())
        if incomingCounts[key] != nil { existingMatches.insert(key) }
      }
    }

    return candidates.compactMap { candidate in
      let collidesWithIncoming = (incomingCounts[candidate.key] ?? 0) > 1
      let collidesWithExisting = existingMatches.contains(candidate.key)
      guard collidesWithIncoming || collidesWithExisting else { return nil }
      return WorkspaceExchangePublishPathConflict(
        sourceDraftID: candidate.sourceDraftID,
        title: candidate.title,
        slug: candidate.slug,
        destinationProfileName: candidate.profileName,
        path: candidate.path
      )
    }
    .sorted { $0.sourceDraftID.uuidString < $1.sourceDraftID.uuidString }
  }

  private enum Destination: Hashable {
    case existing(UUID)
    case new(UUID)
  }

  private struct Candidate {
    let sourceDraftID: UUID
    let title: String
    let slug: String
    let key: Key
    let profileName: String
    let path: String
  }

  private struct Key: Hashable {
    let destination: Destination
    let path: String
  }
}
