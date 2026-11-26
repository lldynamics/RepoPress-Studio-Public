import Foundation

/// A local-only review. It deliberately has no persistence or network capability.
public struct SiteBrokenLinkReview: Sendable {
  public let sourceID: UUID
  public let replacementID: UUID
  public let proposedBody: String
  public let replacedCount: Int
  public let replacementRoute: String
  fileprivate let sourceRevision: UInt64
  fileprivate let replacementRevision: UInt64
  fileprivate let profile: SiteProfile
  fileprivate let drafts: [ArticleDraft]
  fileprivate let brokenTarget: String
}

public struct SiteBrokenLinkRepairPlan: Sendable {
  public let sourceID: UUID
  public let expectedBodyRevision: UInt64
  public let expectedBody: String
  public let proposedBody: String
  public let replacedCount: Int
}

public struct SiteBrokenLinkReviewService: Sendable {
  public init() {}

  public func prepare(
    sourceID: UUID, replacementID: UUID, brokenTarget: String,
    sourceRevision: UInt64, replacementRevision: UInt64,
    drafts: [ArticleDraft], profile: SiteProfile
  ) -> SiteBrokenLinkReview? {
    let scoped = snapshot(drafts, profile: profile)
    guard Set(drafts.map(\.id)).count == drafts.count,
      let source = scoped.first(where: { $0.id == sourceID }),
      let replacement = scoped.first(where: { $0.id == replacementID }),
      source.id != replacement.id, !source.isPrivate, !replacement.isPrivate,
      !source.isGeneralDraft, !replacement.isGeneralDraft,
      let route = route(replacement, profile: profile)
    else { return nil }
    let report = SiteLinkAuditService().report(drafts: scoped, profile: profile)
    let references = report.references.filter {
      $0.sourceDraftID == sourceID && $0.target == brokenTarget
        && $0.resolution == .brokenInternal
    }
    guard !references.isEmpty else { return nil }
    let original = source.bodyMarkdown as NSString
    var body = source.bodyMarkdown
    var upperBound = original.length
    for reference in references.sorted(by: {
      $0.targetUTF16Range.location > $1.targetUTF16Range.location
    }) {
      let range = reference.targetUTF16Range
      guard range.location >= 0, range.length > 0,
        range.location <= upperBound, range.length <= upperBound - range.location
      else { return nil }
      upperBound = range.location
      let target = reference.syntax == .wiki ? replacement.slug : route
      guard !target.isEmpty else { return nil }
      body = (body as NSString).replacingCharacters(in: range, with: target)
    }
    guard body != source.bodyMarkdown else { return nil }
    // Re-audit the exact proposal: collision, unsupported route and syntax are fail-closed.
    var proposal = source
    proposal.bodyMarkdown = body
    let proposedDrafts = scoped.map { $0.id == sourceID ? proposal : $0 }
    let after = SiteLinkAuditService().report(drafts: proposedDrafts, profile: profile)
      .references.filter { $0.sourceDraftID == sourceID }
    let before = report.references.filter { $0.sourceDraftID == sourceID }
    guard after.count == before.count else { return nil }
    for (old, new) in zip(before, after) where old.target == brokenTarget {
      guard old.resolution == .brokenInternal, new.resolution == .validInternal,
        new.resolvedDraftID == replacementID
      else { return nil }
    }
    return SiteBrokenLinkReview(
      sourceID: sourceID, replacementID: replacementID, proposedBody: body,
      replacedCount: references.count, replacementRoute: route,
      sourceRevision: sourceRevision, replacementRevision: replacementRevision,
      profile: profile, drafts: scoped, brokenTarget: brokenTarget)
  }

  /// The caller must apply synchronously with a compare-and-set of expectedBodyRevision/body.
  /// Returning a plan is not authorization to write later without that final check.
  public func confirm(
    _ review: SiteBrokenLinkReview, sourceRevision: UInt64, replacementRevision: UInt64,
    drafts: [ArticleDraft], profile: SiteProfile
  ) -> SiteBrokenLinkRepairPlan? {
    guard sourceRevision == review.sourceRevision,
      replacementRevision == review.replacementRevision,
      profile == review.profile, snapshot(drafts, profile: profile) == review.drafts,
      let fresh = prepare(
        sourceID: review.sourceID, replacementID: review.replacementID,
        brokenTarget: review.brokenTarget, sourceRevision: sourceRevision,
        replacementRevision: replacementRevision, drafts: drafts, profile: profile),
      fresh.replacementRoute == review.replacementRoute,
      fresh.proposedBody == review.proposedBody,
      let source = fresh.drafts.first(where: { $0.id == review.sourceID })
    else { return nil }
    return SiteBrokenLinkRepairPlan(
      sourceID: source.id, expectedBodyRevision: sourceRevision,
      expectedBody: source.bodyMarkdown, proposedBody: fresh.proposedBody,
      replacedCount: fresh.replacedCount)
  }

  private func snapshot(_ drafts: [ArticleDraft], profile: SiteProfile) -> [ArticleDraft] {
    drafts.filter { $0.siteProfileID == profile.id }
      .sorted { $0.id.uuidString < $1.id.uuidString }
  }

  private func route(_ draft: ArticleDraft, profile: SiteProfile) -> String? {
    let path = SiteArticleURLResolver().relativeWebPath(
      from: profile.markdownPath(for: draft), profile: profile, permalink: draft.permalink)
    let parts = path.split(separator: "/")
    guard !parts.isEmpty, !parts.contains(".."), !parts.contains("."),
      !path.contains(":"), !path.contains("?"), !path.contains("#"),
      !path.contains("\\"), !path.contains("\n"), !path.contains("\r")
    else { return nil }
    return "/" + parts.joined(separator: "/") + "/"
  }
}

extension WorkbenchStore {
  public func brokenLinkTargets(for sourceID: UUID) -> [String] {
    guard let source = draft(for: sourceID), source.siteProfileID == activeProfileID,
      !source.isPrivate, !source.isGeneralDraft
    else { return [] }
    let current = draftsIncludingPendingBodyEdits(for: Set(drafts.map(\.id)))
    return Array(
      Set(
        SiteLinkAuditService().report(
          drafts: current.filter { $0.belongs(toSiteProfileID: activeProfileID) },
          profile: activeProfile
        ).references.filter {
          $0.sourceDraftID == sourceID && $0.resolution == .brokenInternal
        }.map(\.target))
    ).sorted()
  }

  public func prepareBrokenLinkReview(
    sourceID: UUID, replacementID: UUID, brokenTarget: String
  ) -> SiteBrokenLinkReview? {
    guard let source = draft(for: sourceID), source.siteProfileID == activeProfileID,
      !draftBodyEditorBuffer(for: sourceID).isDirty,
      !draftBodyEditorBuffer(for: replacementID).isDirty
    else { return nil }
    return SiteBrokenLinkReviewService().prepare(
      sourceID: sourceID, replacementID: replacementID, brokenTarget: brokenTarget,
      sourceRevision: draftBodyEditorBuffer(for: sourceID).revision,
      replacementRevision: draftBodyEditorBuffer(for: replacementID).revision,
      drafts: drafts, profile: activeProfile)
  }

  /// MainActor synchronous CAS: no suspension between final review check and durable write.
  /// Success means the local workbench snapshot is saved, not a Git commit or publication.
  public func applyBrokenLinkReview(_ review: SiteBrokenLinkReview) -> Bool {
    guard !isPersistenceRecoveryWriteProtected, !isPreparingSafeTermination,
      !isRetryingProjectFileWrites,
      !siteDraftFileWritesInProgress.contains(review.sourceID),
      !siteDraftFileWritesInProgress.contains(review.replacementID),
      activeProfileID == review.profile.id,
      !draftBodyEditorBuffer(for: review.sourceID).isDirty,
      !draftBodyEditorBuffer(for: review.replacementID).isDirty,
      let plan = SiteBrokenLinkReviewService().confirm(
        review, sourceRevision: draftBodyEditorBuffer(for: review.sourceID).revision,
        replacementRevision: draftBodyEditorBuffer(for: review.replacementID).revision,
        drafts: drafts, profile: activeProfile),
      let index = drafts.firstIndex(where: { $0.id == plan.sourceID }),
      drafts[index].bodyMarkdown == plan.expectedBody
    else { return false }
    let original = drafts[index]
    let buffer = draftBodyEditorBuffer(for: original.id)
    guard buffer.revision == plan.expectedBodyRevision, buffer.bodyMarkdown == plan.expectedBody
    else { return false }
    var proposed = original
    proposed.bodyMarkdown = plan.proposedBody
    let update = publishingStore.prepareDraftUpdate(proposed, replacing: original, store: self)
    var input = persistenceStore.persistence.snapshotInput(from: self)
    input.drafts[index] = update.draft
    input.draftVersions = publishingStore.draftLifecycleService.recordingVersion(
      of: original, reason: .beforeBatchProcessing, in: draftVersions)
    let hadUnsavedChanges = persistenceStore.hasUnsavedChanges
    persistenceStore.markUnsavedChanges()
    guard persistenceStore.flush(input: input), !isPersistenceRecoveryWriteProtected else {
      if hadUnsavedChanges {
        persistenceStore.resumeAutosaveAfterFailedCommit(input: { [weak self] in
          guard let self else { return nil }
          return self.persistenceStore.persistence.snapshotInput(from: self)
        })
      }
      return false
    }
    publishingStore.draftVersions = input.draftVersions
    publishingStore.installPreparedDraftUpdate(
      update, at: index, store: self, scheduleSnapshotAutosave: false)
    finishDraftUpdate(from: original, to: update.draft, buffer: buffer)
    if publishingStore.draftBodyEditorBuffers.values.contains(where: \.isDirty) {
      persistenceStore.markUnsavedChanges()
    }
    return true
  }
}
