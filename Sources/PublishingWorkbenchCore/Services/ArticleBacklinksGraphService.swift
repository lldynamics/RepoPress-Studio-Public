import Foundation

public struct ArticleBacklinkEdge: Identifiable, Hashable, Sendable {
  public var id: String
  public var sourceDraftID: UUID
  public var sourceTitle: String
  public var targetDraftID: UUID?
  public var targetTitle: String?
  public var anchorText: String
  public var target: String
  public var resolution: SiteLinkResolution
  public var sourceIsPrivate: Bool
  public var targetIsPrivate: Bool

  public init(
    id: String,
    sourceDraftID: UUID,
    sourceTitle: String,
    targetDraftID: UUID?,
    targetTitle: String?,
    anchorText: String,
    target: String,
    resolution: SiteLinkResolution,
    sourceIsPrivate: Bool = false,
    targetIsPrivate: Bool = false
  ) {
    self.id = id
    self.sourceDraftID = sourceDraftID
    self.sourceTitle = sourceTitle
    self.targetDraftID = targetDraftID
    self.targetTitle = targetTitle
    self.anchorText = anchorText
    self.target = target
    self.resolution = resolution
    self.sourceIsPrivate = sourceIsPrivate
    self.targetIsPrivate = targetIsPrivate
  }
}

public struct ArticleBacklinksSummary: Equatable, Sendable {
  public var draftID: UUID
  public var incomingLinks: [ArticleBacklinkEdge]
  public var outgoingLinks: [ArticleBacklinkEdge]
  public var brokenOutgoingLinks: [ArticleBacklinkEdge]
  public var isOrphan: Bool
  public var isIsolated: Bool

  public init(
    draftID: UUID,
    incomingLinks: [ArticleBacklinkEdge],
    outgoingLinks: [ArticleBacklinkEdge],
    brokenOutgoingLinks: [ArticleBacklinkEdge],
    isOrphan: Bool,
    isIsolated: Bool
  ) {
    self.draftID = draftID
    self.incomingLinks = incomingLinks
    self.outgoingLinks = outgoingLinks
    self.brokenOutgoingLinks = brokenOutgoingLinks
    self.isOrphan = isOrphan
    self.isIsolated = isIsolated
  }
}

public struct SiteOrphanArticle: Identifiable, Equatable, Sendable {
  public var id: UUID { draftID }
  public var draftID: UUID
  public var title: String
  public var outgoingLinkCount: Int
  public var isCompletelyIsolated: Bool
  public var isPrivate: Bool

  public init(
    draftID: UUID,
    title: String,
    outgoingLinkCount: Int,
    isCompletelyIsolated: Bool,
    isPrivate: Bool
  ) {
    self.draftID = draftID
    self.title = title
    self.outgoingLinkCount = outgoingLinkCount
    self.isCompletelyIsolated = isCompletelyIsolated
    self.isPrivate = isPrivate
  }
}

public struct SiteBacklinksGraphReport: Equatable, Sendable {
  public var siteProfileID: UUID
  public var totalArticleCount: Int
  public var totalInternalLinkCount: Int
  public var orphanArticles: [SiteOrphanArticle]
  public var summariesByDraftID: [UUID: ArticleBacklinksSummary]

  public init(
    siteProfileID: UUID,
    totalArticleCount: Int,
    totalInternalLinkCount: Int,
    orphanArticles: [SiteOrphanArticle],
    summariesByDraftID: [UUID: ArticleBacklinksSummary]
  ) {
    self.siteProfileID = siteProfileID
    self.totalArticleCount = totalArticleCount
    self.totalInternalLinkCount = totalInternalLinkCount
    self.orphanArticles = orphanArticles
    self.summariesByDraftID = summariesByDraftID
  }

  public func summary(for draftID: UUID) -> ArticleBacklinksSummary? {
    summariesByDraftID[draftID]
  }
}

/// Computes bi-directional article-to-article backlinks and orphan article status
/// across a site profile from `SiteLinkAuditService` without network access.
public struct ArticleBacklinksGraphService: Sendable {
  private let linkAuditService: SiteLinkAuditService

  public init(linkAuditService: SiteLinkAuditService = SiteLinkAuditService()) {
    self.linkAuditService = linkAuditService
  }

  public func report(
    drafts: [ArticleDraft],
    profile: SiteProfile,
    includePrivateArticles: Bool = true
  ) -> SiteBacklinksGraphReport {
    var seen = Set<UUID>()
    let siteDrafts = drafts.filter { draft in
      !draft.isGeneralDraft
        && draft.softwareGuideID == nil
        && draft.belongs(toSiteProfileID: profile.id)
        && (includePrivateArticles || !draft.isPrivate)
        && seen.insert(draft.id).inserted
    }
    let audit = linkAuditService.report(drafts: siteDrafts, profile: profile)
    return buildReport(from: audit, siteDrafts: siteDrafts, profileID: profile.id)
  }

  public func summary(
    for draftID: UUID,
    drafts: [ArticleDraft],
    profile: SiteProfile,
    includePrivateArticles: Bool = true
  ) -> ArticleBacklinksSummary? {
    report(
      drafts: drafts,
      profile: profile,
      includePrivateArticles: includePrivateArticles
    ).summary(for: draftID)
  }

  private func buildReport(
    from audit: SiteLinkAuditReport,
    siteDrafts: [ArticleDraft],
    profileID: UUID
  ) -> SiteBacklinksGraphReport {
    let draftsByID = Dictionary(uniqueKeysWithValues: siteDrafts.map { ($0.id, $0) })
    var incomingByID: [UUID: [ArticleBacklinkEdge]] = [:]
    var outgoingByID: [UUID: [ArticleBacklinkEdge]] = [:]
    var brokenByID: [UUID: [ArticleBacklinkEdge]] = [:]
    var totalValidInternal = 0

    for reference in audit.references {
      guard let sourceDraft = draftsByID[reference.sourceDraftID] else { continue }
      let targetDraft = reference.resolvedDraftID.flatMap { draftsByID[$0] }
      let edge = ArticleBacklinkEdge(
        id: reference.id,
        sourceDraftID: sourceDraft.id,
        sourceTitle: sourceDraft.title.trimmedForPublishing.nilIfEmpty ?? sourceDraft.slug,
        targetDraftID: targetDraft?.id,
        targetTitle: targetDraft.map { $0.title.trimmedForPublishing.nilIfEmpty ?? $0.slug },
        anchorText: reference.anchorText,
        target: reference.target,
        resolution: reference.resolution,
        sourceIsPrivate: sourceDraft.isPrivate,
        targetIsPrivate: targetDraft?.isPrivate ?? false
      )

      switch reference.resolution {
      case .validInternal, .pendingSlugRedirect:
        guard let targetID = targetDraft?.id, targetID != sourceDraft.id else { continue }
        totalValidInternal += 1
        outgoingByID[sourceDraft.id, default: []].append(edge)
        incomingByID[targetID, default: []].append(edge)
      case .brokenInternal, .ambiguousInternal:
        brokenByID[sourceDraft.id, default: []].append(edge)
      case .external, .sameDocument, .ignored:
        continue
      }
    }

    var summaries: [UUID: ArticleBacklinksSummary] = [:]
    var orphans: [SiteOrphanArticle] = []

    for draft in siteDrafts {
      let incoming = (incomingByID[draft.id] ?? []).sorted {
        $0.sourceTitle.localizedStandardCompare($1.sourceTitle) == .orderedAscending
      }
      let outgoing = (outgoingByID[draft.id] ?? []).sorted {
        ($0.targetTitle ?? $0.target).localizedStandardCompare($1.targetTitle ?? $1.target)
          == .orderedAscending
      }
      let broken = (brokenByID[draft.id] ?? []).sorted {
        $0.target.localizedStandardCompare($1.target) == .orderedAscending
      }
      let isOrphan = incoming.isEmpty
      let isIsolated = incoming.isEmpty && outgoing.isEmpty
      summaries[draft.id] = ArticleBacklinksSummary(
        draftID: draft.id,
        incomingLinks: incoming,
        outgoingLinks: outgoing,
        brokenOutgoingLinks: broken,
        isOrphan: isOrphan,
        isIsolated: isIsolated
      )
      if isOrphan {
        orphans.append(
          SiteOrphanArticle(
            draftID: draft.id,
            title: draft.title.trimmedForPublishing.nilIfEmpty ?? draft.slug,
            outgoingLinkCount: outgoing.count,
            isCompletelyIsolated: isIsolated,
            isPrivate: draft.isPrivate
          )
        )
      }
    }

    orphans.sort {
      if $0.isCompletelyIsolated != $1.isCompletelyIsolated {
        return $0.isCompletelyIsolated && !$1.isCompletelyIsolated
      }
      return $0.title.localizedStandardCompare($1.title) == .orderedAscending
    }

    return SiteBacklinksGraphReport(
      siteProfileID: profileID,
      totalArticleCount: siteDrafts.count,
      totalInternalLinkCount: totalValidInternal,
      orphanArticles: orphans,
      summariesByDraftID: summaries
    )
  }
}
