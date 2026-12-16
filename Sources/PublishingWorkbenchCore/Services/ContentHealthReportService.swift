import Foundation

public struct ContentHealthReportService: Sendable {
  private let preflightService: PreflightCheckService
  private let imageWorkbenchService: SiteImageWorkbenchService
  private let aiFixQueueService: AIPublishingFixQueueService
  private let linkAuditService: SiteLinkAuditService
  private let cache: ContentHealthReportCache
  private let cacheNamespace: UUID

  public init(
    preflightService: PreflightCheckService = PreflightCheckService(),
    imageWorkbenchService: SiteImageWorkbenchService = SiteImageWorkbenchService(),
    aiFixQueueService: AIPublishingFixQueueService = AIPublishingFixQueueService(),
    linkAuditService: SiteLinkAuditService = SiteLinkAuditService()
  ) {
    self.init(
      preflightService: preflightService,
      imageWorkbenchService: imageWorkbenchService,
      aiFixQueueService: aiFixQueueService,
      linkAuditService: linkAuditService,
      cache: ContentHealthReportCache()
    )
  }

  init(
    preflightService: PreflightCheckService = PreflightCheckService(),
    imageWorkbenchService: SiteImageWorkbenchService = SiteImageWorkbenchService(),
    aiFixQueueService: AIPublishingFixQueueService = AIPublishingFixQueueService(),
    linkAuditService: SiteLinkAuditService = SiteLinkAuditService(),
    cache: ContentHealthReportCache
  ) {
    self.preflightService = preflightService
    self.imageWorkbenchService = imageWorkbenchService
    self.aiFixQueueService = aiFixQueueService
    self.linkAuditService = linkAuditService
    self.cache = cache
    self.cacheNamespace = UUID()
  }

  /// Internal counters keep focused cache tests from relying on result equality
  /// alone. The report result itself never depends on the cache being available.
  var cacheStatistics: ContentHealthReportCacheStatistics {
    cache.statistics
  }

  public func report(
    drafts: [ArticleDraft],
    profile: SiteProfile,
    sitePreflightIssues: [PreflightIssue],
    presentations: [UUID: ContentHealthDraftPresentation],
    linkAuditReport: SiteLinkAuditReport? = nil
  ) -> ContentHealthReport {
    makeReport(
      drafts: drafts,
      profile: profile,
      sitePreflightIssues: sitePreflightIssues,
      presentations: presentations,
      linkAuditReport: linkAuditReport
        ?? linkAuditService.report(drafts: drafts, profile: profile),
      cancellationCheck: {}
    )
  }

  private func makeReport(
    drafts: [ArticleDraft],
    profile: SiteProfile,
    sitePreflightIssues: [PreflightIssue],
    presentations: [UUID: ContentHealthDraftPresentation],
    linkAuditReport: SiteLinkAuditReport,
    cancellationCheck: () throws -> Void
  ) rethrows -> ContentHealthReport {
    try cancellationCheck()
    let duplicateIndex = PreflightDuplicateIndex(drafts: drafts, profile: profile)
    let draftsByID = Dictionary(
      drafts.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    let links = try SiteLinkPreflightIndex(
      linkAuditReport, includeRedirects: drafts.contains { !$0.pendingSlugRedirectPaths.isEmpty },
      cancellationCheck: cancellationCheck)
    let slugChangeService = SlugChangeRedirectService()
    var slugChangeImpacts: [UUID: SlugChangeImpact] = [:]
    cache.prune(keepingDraftIDs: Set(drafts.map(\.id)))
    var draftSummaries: [DraftPreflightSummary] = []
    draftSummaries.reserveCapacity(drafts.count)
    for draft in drafts {
      try cancellationCheck()
      // The cached summary excludes links. Always project the current audit, even on a hit.
      let draftLinks = links.preflightReport(for: draft.id)
      let linkIssues = ContentHealthSuppressionPolicy.linkIssues(for: draft, report: draftLinks)
      if !draft.pendingSlugRedirectPaths.isEmpty {
        slugChangeImpacts[draft.id] = slugChangeService.impact(
          target: draft, drafts: drafts, profile: profile, linkAuditReport: draftLinks)
      }
      let presentation =
        presentations[draft.id]
        ?? ContentHealthDraftPresentation(
          title: draft.title,
          markdownPath: profile.markdownPath(for: draft)
        )
      let cacheKey = ContentHealthReportCacheKey.make(
        draft: draft,
        profile: profile,
        presentation: presentation,
        hasDuplicateTitle: duplicateIndex.hasDuplicateTitle(for: draft.id) ?? false,
        hasDuplicatePath: duplicateIndex.hasDuplicatePath(for: draft.id) ?? false,
        translationFreshness: draft.translationFreshness(
          source: draft.translationLink.flatMap { draftsByID[$0.sourceDraftID] },
          profile: profile
        ),
        serviceNamespace: cacheNamespace
      )
      if let cachedSummary = cache.lookup(cacheKey) {
        draftSummaries.append(addingLinkIssues(linkIssues, to: cachedSummary))
        continue
      }

      let preflightIssues = preflightService.run(
        draft: draft,
        allDrafts: drafts,
        profile: profile,
        includeRepositoryReadiness: false,
        duplicateIndex: duplicateIndex
      )
      let imageReport = imageWorkbenchService.report(draft: draft, profile: profile)
      let imageIssues = imageReport.issues
        .filter { !$0.isCovered(by: preflightIssues) }
        .compactMap { ContentHealthSuppressionPolicy.imageIssue($0, report: imageReport) }
      let summary = DraftPreflightSummary(
        draftID: draft.id,
        draftTitle: presentation.title,
        markdownPath: presentation.markdownPath,
        issues: merge(preflightIssues: preflightIssues, imageIssues: imageIssues)
      )
      draftSummaries.append(addingLinkIssues(linkIssues, to: summary))
      if let cacheKey {
        cache.insert(summary, for: cacheKey)
      }
    }
    try cancellationCheck()
    let suppressionResult = ContentHealthSuppressionPolicy.apply(
      summaries: draftSummaries, draftsByID: draftsByID, profile: profile
    )
    draftSummaries = suppressionResult.summaries
    let publicRiskSummary = ContentHealthProjection.publicRiskSummary(from: draftSummaries)
    let aiFixQueueItems = aiFixQueueService.items(
      drafts: drafts, profile: profile, summaries: draftSummaries)
    try cancellationCheck()

    return ContentHealthReport(
      sitePreflightIssues: sitePreflightIssues,
      draftSummaries: draftSummaries,
      publicRiskSummary: publicRiskSummary,
      publicRiskDraftSummaries: ContentHealthProjection.publicRiskDraftSummaries(
        from: draftSummaries),
      aiFixQueueItems: aiFixQueueItems,
      slugChangeImpacts: slugChangeImpacts,
      suppressedIssues: suppressionResult.suppressedIssues
    )
  }

  public func reportAsync(
    drafts: [ArticleDraft],
    profile: SiteProfile,
    sitePreflightIssues: [PreflightIssue],
    presentations: [UUID: ContentHealthDraftPresentation],
    linkAuditReport: SiteLinkAuditReport? = nil,
    validatesExternalLinks: Bool = true
  ) async throws -> ContentHealthReport {
    let resolvedLinkAuditReport: SiteLinkAuditReport
    if let linkAuditReport {
      resolvedLinkAuditReport = linkAuditReport
    } else if validatesExternalLinks {
      resolvedLinkAuditReport = try await linkAuditService.reportAsync(
        drafts: drafts,
        profile: profile
      )
    } else {
      resolvedLinkAuditReport = try await linkAuditService.localReportAsync(
        drafts: drafts, profile: profile)
    }
    let task = Task.detached(priority: .utility) {
      try makeReport(
        drafts: drafts,
        profile: profile,
        sitePreflightIssues: sitePreflightIssues,
        presentations: presentations,
        linkAuditReport: resolvedLinkAuditReport,
        cancellationCheck: { try Task.checkCancellation() }
      )
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func merge(
    preflightIssues: [PreflightIssue],
    imageIssues: [PreflightIssue]
  ) -> [PreflightIssue] {
    guard !imageIssues.isEmpty else { return preflightIssues }

    var merged = preflightIssues.filter { $0.title != CoreL10n.text("检查通过") }
    for imageIssue in imageIssues {
      merged.append(imageIssue)
    }
    return merged.sorted {
      if $0.severity.sortRank == $1.severity.sortRank {
        return $0.title < $1.title
      }
      return $0.severity.sortRank < $1.severity.sortRank
    }
  }

  private func addingLinkIssues(
    _ linkIssues: [PreflightIssue],
    to summary: DraftPreflightSummary
  ) -> DraftPreflightSummary {
    guard !linkIssues.isEmpty else { return summary }
    var issues = summary.issues.filter { $0.title != CoreL10n.text("检查通过") }
    issues.append(contentsOf: linkIssues)
    issues.sort {
      if $0.severity.sortRank == $1.severity.sortRank {
        return $0.title < $1.title
      }
      return $0.severity.sortRank < $1.severity.sortRank
    }
    return DraftPreflightSummary(
      draftID: summary.draftID,
      draftTitle: summary.draftTitle,
      markdownPath: summary.markdownPath,
      issues: issues
    )
  }

}

/// Keep offsets into this audit snapshot to avoid copying the entire link graph.
/// Projection needs outgoing findings but only incoming, pending redirects.
struct SiteLinkPreflightIndex: Sendable {
  private let report: SiteLinkAuditReport
  private var itemOffsets: [UUID: [Int]] = [:]
  private var redirectOffsets: [UUID: [Int]] = [:]

  init(
    _ report: SiteLinkAuditReport, includeRedirects: Bool = true,
    cancellationCheck: () throws -> Void
  ) rethrows {
    self.report = report
    for (offset, item) in report.items.enumerated() {
      try cancellationCheck()
      itemOffsets[item.draftID, default: []].append(offset)
    }
    guard includeRedirects else { return }
    for (offset, reference) in report.references.enumerated() {
      try cancellationCheck()
      guard reference.resolution == .pendingSlugRedirect,
        let targetID = reference.resolvedDraftID
      else { continue }
      redirectOffsets[targetID, default: []].append(offset)
    }
  }

  func preflightReport(for draftID: UUID) -> SiteLinkAuditReport {
    SiteLinkAuditReport(
      references: (redirectOffsets[draftID] ?? []).map { report.references[$0] },
      items: (itemOffsets[draftID] ?? []).map { report.items[$0] }
    )
  }
}
