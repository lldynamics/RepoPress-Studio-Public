import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

extension WorkbenchStore {
  /// Computes the 52-week Yin-Yang Dual-Ledger Heatmap across the active site's
  /// public (`content/`) and private (`private/`) drafts.
  public func jinfangDualLedgerHeatmapReport(
    referenceDate: Date? = nil,
    timeZone: TimeZone = .current
  ) -> JinfangDualLedgerHeatmapReport {
    JinfangDualLedgerHeatmapService().report(
      drafts: drafts,
      profile: activeProfile,
      referenceDate: referenceDate,
      timeZone: timeZone
    )
  }

  /// Captures a 1-second quick note into either Jinfang's micro-notes (`content/notes/{YYYY}/`)
  /// or an isolated local private note (`private/notes/{YYYY}/`), persisting immediately.
  @discardableResult
  public func captureQuickNote(
    bodyMarkdown: String,
    title: String? = nil,
    isPrivate: Bool = false,
    tags: [String] = [],
    now: Date = Date(),
    selectCreatedDraft: Bool = true
  ) -> UUID? {
    guard let cleanBody = bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    else {
      return nil
    }

    let profile = activeProfile
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let year = String(format: "%04d", calendar.component(.year, from: now))
    let month = String(format: "%02d", calendar.component(.month, from: now))
    let day = String(format: "%02d", calendar.component(.day, from: now))
    let hour = String(format: "%02d", calendar.component(.hour, from: now))
    let minute = String(format: "%02d", calendar.component(.minute, from: now))
    let second = String(format: "%02d", calendar.component(.second, from: now))
    let baseSlug = "\(year)-\(month)-\(day)-\(hour)\(minute)\(second)"

    let usesJinfangPaths =
      profile.siteKind == .jinfang || profile.usesJinfangRepositoryPaths

    var candidateSlug = baseSlug
    var suffix = 2
    let existingPaths = Set(
      drafts.compactMap { $0.repositoryPath?.normalizedRelativePath().lowercased() }
    )
    func targetPath(for slug: String) -> String {
      if usesJinfangPaths {
        let prefix = isPrivate ? "private/notes" : "content/notes"
        return "\(prefix)/\(year)/\(slug).md"
      }
      var probe = ArticleDraft.empty(profile: profile)
      probe.date = now
      probe.slug = slug
      probe.visibility = isPrivate ? .private : .public
      return profile.markdownPath(for: probe)
    }
    while existingPaths.contains(targetPath(for: candidateSlug).lowercased()) {
      candidateSlug = "\(baseSlug)-\(suffix)"
      suffix += 1
    }

    var draft = publishingStore.applyingNewArticleFrontMatterPreset(
      to: ArticleDraft.empty(profile: profile),
      store: self
    )
    let cleanTitle = title?.trimmedForPublishing.nilIfEmpty
    draft.title = cleanTitle ?? (usesJinfangPaths ? "" : candidateSlug)
    draft.slug = candidateSlug
    draft.date = now
    draft.articleDateIsTrusted = true
    draft.visibility = isPrivate ? .private : .public
    draft.draft = true
    draft.status = .draft
    draft.tags = tags.map(\.trimmedForPublishing).filter { !$0.isEmpty }
    draft.bodyMarkdown = cleanBody
    draft.createdAt = now
    draft.updatedAt = now
    draft.repositoryPath = targetPath(for: candidateSlug)

    publishingStore.drafts.insert(draft, at: 0)
    scheduleSiteDraftFileAutosave(for: draft, immediate: true)

    if selectCreatedDraft {
      publishingStore.draftListContentScope = .currentSite
      publishingStore.draftNavigationHistory.recordVisit(draft.id)
      publishingStore.selectedDraftID = draft.id
      publishingStore.selectedSection = .writing
      setAIPublishingAssistantPresented(false)
      restoreSEOSocialPreviewSnapshotForCurrentSelection()
      runPreflight()
      scheduleImageWorkbenchReportRefresh(for: draft)
    }

    invalidateDraftDerivedCaches()
    save()
    scheduleDraftWordCountRefresh(for: draft.id, bodyMarkdown: draft.bodyMarkdown)
    return draft.id
  }

  /// Signs the active Jinfang repository's `provenance.txt` (and optionally stamps
  /// OpenTimestamps) off the main actor.
  @discardableResult
  public func signActiveJinfangProvenance(
    gpgKeyID: String? = nil,
    stampOpenTimestamps: Bool = false,
    dryRun: Bool = false,
    signingService: JinfangProvenanceSigningService = JinfangProvenanceSigningService()
  ) async throws -> JinfangProvenanceSignatureReport {
    let rawRoot = activeProfile.localRepositoryRootPath.trimmedForPublishing
    guard !rawRoot.isEmpty else {
      throw JinfangProvenanceSigningError.notJinfangRepository
    }
    let rootURL = URL(fileURLWithPath: rawRoot, isDirectory: true)
    let report = try await Task.detached(priority: .userInitiated) {
      try signingService.signProvenance(
        in: rootURL,
        gpgKeyID: gpgKeyID,
        stampOpenTimestamps: stampOpenTimestamps,
        dryRun: dryRun
      )
    }.value

    if !dryRun {
      let shortMerkle = String((report.merkleRoot ?? "").prefix(12))
      setPublishActionMessage(
        CoreL10n.format("已完成站点密码学存证签发（Merkle %@…）", shortMerkle),
        status: .success
      )
    }
    return report
  }
}
