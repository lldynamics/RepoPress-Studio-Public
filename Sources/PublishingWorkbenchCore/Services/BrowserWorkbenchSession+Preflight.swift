import Foundation
import PublishingDomainContracts
import PublishingMarkdownCore

extension BrowserWorkbenchSession {
  func wantsIncludeLocal(_ payload: [String: Any]) -> Bool {
    optionalBoolean(payload["includeLocal"]) == true
      || (payload["includeLocal"] as? Int) == 1
      || (payload["includeLocal"] as? String) == "1"
  }

  func allowsLocalDraft(_ payload: [String: Any]) -> Bool {
    optionalBoolean(payload["localDraft"]) == true || wantsIncludeLocal(payload)
  }

  func areasResponse(
    _ payload: [String: Any], store: WorkbenchStore, enabledAreas: Set<String>
  ) -> [String: Any] {
    guard wantsIncludeLocal(payload) else {
      return ["areas": enabledAreas.sorted()]
    }
    let localCount = visibleWritingDrafts(store, includeLocal: true).filter(\.isGeneralDraft).count
    return [
      "areas": enabledAreas.sorted(),
      "includeLocal": true,
      "localDraftCount": localCount,
    ]
  }

  func openedDraftResponse(
    _ draft: ArticleDraft, includeLocal: Bool, store: WorkbenchStore
  ) throws -> [String: Any] {
    var response = try open(draft, store: store)
    if includeLocal || draft.isGeneralDraft {
      response["localDraft"] = draft.isGeneralDraft
      response["draft"] = draft.draft || draft.isGeneralDraft
    }
    return response
  }

  func checkedSlugSupportingLocal(
    _ payload: [String: Any], draft: ArticleDraft, store: WorkbenchStore
  ) throws -> ArticleDraft {
    guard draft.isGeneralDraft else {
      return try checkedSlug(payload, draft: draft, store: store)
    }
    guard payload["slug"] != nil else { return draft }
    guard let slug = payload["slug"] as? String else { throw Self.invalid }
    if slug == draft.slug { return draft }
    let profile = store.activeProfile
    guard slug.utf8.count <= 240, SlugService.isValid(slug, rule: profile.slugValidationRule),
      slug.range(of: #"^[\p{L}\p{N}_-]+$"#, options: .regularExpression) != nil
    else { throw BrowserWorkbenchFailure(status: 400, message: "网址别名不符合当前站点规则。") }
    var updated = draft
    updated.slug = slug
    guard isVisible(updated, store: store, includeLocal: true) else { throw Self.conflict }
    return updated
  }

  func publishReviewDetails(_ review: RepositoryWorktreePublishConfirmation) -> (
    changedFiles: [[String: Any]], outgoingCommits: [[String: Any]]
  ) {
    let reviewsByID = Dictionary(
      uniqueKeysWithValues: review.fileReviews.map { ($0.entryID, $0) })
    let changedFiles: [[String: Any]] = review.snapshot.entries.map { entry in
      let patch = reviewsByID[entry.id]?.patch ?? ""
      let maxPatchChars = 32_768
      return [
        "path": entry.path,
        "sourcePath": entry.sourcePath ?? "",
        "status": entry.status,
        "kind": entry.kind.rawValue,
        "kindName": entry.kind.localizedName,
        "byteSize": entry.byteSize,
        "patch": String(patch.prefix(maxPatchChars)),
        "truncated": patch.count > maxPatchChars,
      ]
    }
    let outgoingCommits: [[String: Any]] =
      review.snapshot.outgoingHistory?.commitReviews.map { commit in
        [
          "commitSHA": commit.commitSHA,
          "parentSHA": commit.parentSHA,
          "files": commit.entries.map {
            ["path": $0.path, "status": $0.status, "kind": $0.kind.rawValue]
          },
        ]
      } ?? []
    return (changedFiles, outgoingCommits)
  }

  func publishPreflight(_ payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    try requireEnabled("writing")
    let profile = store.activeProfile
    let repoReport = store.repositoryStore.repositoryReport(for: profile, store: store)
    if payload["id"] != nil {
      let allowLocal = allowsLocalDraft(payload)
      let draft = try currentDraft(id(payload), store: store, includeLocal: allowLocal)
      var live = draft
      if let body = payload["body"] as? String ?? payload["bodyMarkdown"] as? String {
        try checkBodySize(body)
        live.bodyMarkdown = body
      } else {
        live.bodyMarkdown = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
      }
      try applyLivePreflightMetadata(payload, draft: &live, profile: profile)
      let siteDrafts = visibleWritingDrafts(store)
      let (preflightIssues, bodyRanges, seoReport) = await Task.detached(priority: .userInitiated) {
        let issues = PreflightCheckService().run(
          draft: live,
          allDrafts: siteDrafts,
          profile: profile,
          repositoryReport: repoReport,
          includeRepositoryReadiness: true
        )
        let seo = SEOAuditService().report(draft: live, profile: profile)
        return (issues, Self.preflightBodyRanges(issues, body: live.bodyMarkdown), seo)
      }.value
      try requireActiveSite(store)
      try requireEnabled("writing")
      _ = try currentDraft(draft.id, store: store, includeLocal: allowLocal)
      var issueRows: [[String: Any]] =
        preflightIssues
        .filter { $0.title != CoreL10n.text("检查通过") }
        .map { issue in
          preflightIssueRow(
            issue, draftID: draft.id.uuidString, source: "preflight", range: bodyRanges[issue.id])
        }
      for finding in seoReport.findings where finding.severity != .info {
        issueRows.append([
          "severity": finding.severity.rawValue,
          "title": finding.title,
          "message": finding.message,
          "field": finding.field ?? "seo",
          "draftID": draft.id.uuidString,
          "source": "seo",
        ])
      }
      let errorCount = issueRows.filter {
        ($0["severity"] as? String) == PreflightSeverity.error.rawValue
      }.count
      let warningCount = issueRows.filter {
        ($0["severity"] as? String) == PreflightSeverity.warning.rawValue
      }.count
      return [
        "draftID": draft.id.uuidString,
        "canPublish": errorCount == 0,
        "errorCount": errorCount,
        "warningCount": warningCount,
        "issues": issueRows,
        "seo": [
          "status": seoReport.statusTitle,
          "errors": seoReport.errorCount,
          "warnings": seoReport.warningCount,
          "hasCover": seoReport.hasPublishableCoverImage,
        ],
      ]
    }

    let siteDrafts = visibleWritingDrafts(store)
    let siteIssues = repoReport?.preflightIssues ?? []
    let health = try await ContentHealthReportService().reportAsync(
      drafts: siteDrafts,
      profile: profile,
      sitePreflightIssues: siteIssues,
      presentations: [:],
      validatesExternalLinks: false
    )
    try requireActiveSite(store)
    try requireEnabled("writing")
    var issueRows: [[String: Any]] = health.sitePreflightIssues.map {
      preflightIssueRow($0, draftID: "", source: "site")
    }
    for summary in health.draftSummaries {
      for issue in summary.issues where issue.title != CoreL10n.text("检查通过") {
        issueRows.append(
          preflightIssueRow(issue, draftID: summary.draftID.uuidString, source: "preflight"))
      }
    }
    let errorCount = issueRows.filter {
      ($0["severity"] as? String) == PreflightSeverity.error.rawValue
    }.count
    let warningCount = issueRows.filter {
      ($0["severity"] as? String) == PreflightSeverity.warning.rawValue
    }.count
    return [
      "canPublish": errorCount == 0,
      "errorCount": errorCount,
      "warningCount": warningCount,
      "issues": issueRows,
    ]
  }

  private func applyLivePreflightMetadata(
    _ payload: [String: Any], draft: inout ArticleDraft, profile: SiteProfile
  ) throws {
    if let title = payload["title"] as? String {
      guard title.utf8.count <= 2048 else { throw Self.invalid }
      draft.title = title
    }
    if let summary = payload["summary"] as? String {
      guard summary.utf8.count <= 16_384 else { throw Self.invalid }
      draft.summary = summary
    }
    if let slug = payload["slug"] as? String {
      guard slug.utf8.count <= 240 else { throw Self.invalid }
      // Preview arbitrary editor text as a slug warning without using it as a path.
      let isUnsafeSlug =
        slug.contains(where: { $0 == "/" || $0 == "\\" || $0 == "\0" })
        || slug == "." || slug == ".."
      draft.slug = isUnsafeSlug ? "" : slug
    }
    if let tags = try preflightTaxonomy(payload["tags"]) { draft.tags = tags }
    if let categories = try preflightTaxonomy(payload["categories"]) {
      draft.categories = categories
    }
    if let siteDraft = optionalBoolean(payload["siteDraft"]), !draft.isGeneralDraft {
      draft.draft = siteDraft
    }
    var metadata = payload
    if (metadata["date"] as? String)?.isEmpty == true { metadata["date"] = nil }
    try Self.applyWritingMetadata(metadata, to: &draft, profile: profile)
  }

  private func preflightTaxonomy(_ value: Any?) throws -> [String]? {
    guard let value else { return nil }
    guard let terms = value as? [String], terms.count <= 100,
      terms.allSatisfy({ $0.utf8.count <= 512 })
    else { throw Self.invalid }
    return terms
  }

  private nonisolated static func preflightBodyRanges(_ issues: [PreflightIssue], body: String)
    -> [UUID: NSRange]
  {
    guard body.utf8.count <= bodyLimit else { return [:] }
    let source = body as NSString
    var ranges: [UUID: NSRange] = [:]
    // Bound scans on documents with many diagnostics; other issues still open the body editor.
    let related = issues.lazy.filter {
      $0.field == "body" && ($0.bodyRange != nil || $0.relatedValue != nil)
    }.prefix(32)
    for issue in related {
      if let range = issue.bodyRange {
        if range.length > 0, Range(range, in: body) != nil { ranges[issue.id] = range }
        continue
      }
      guard let needle = issue.relatedValue, !needle.isEmpty, needle.utf8.count <= 2_048 else {
        continue
      }
      let first = source.range(of: needle, options: .literal)
      guard first.location != NSNotFound else { continue }
      let next = first.location + 1
      let remainder = NSRange(location: next, length: source.length - next)
      if source.range(of: needle, options: .literal, range: remainder).location == NSNotFound {
        ranges[issue.id] = first
      }
    }
    return ranges
  }

  func publishReceipt(_ payload: [String: Any], store: WorkbenchStore, owner: String?) async throws
    -> [String: Any]
  {
    try requireEnabled("writing")
    let receiptID = try id(payload)
    let unknown = ["phase": "unknown", "id": receiptID.uuidString]
    if let pending = pendingPublishReceipts[receiptID] {
      guard pending.owner == owner, accessibleDraft(pending.draftID, store: store) != nil
      else { return unknown }
      return ["phase": "waiting", "id": receiptID.uuidString]
    }
    let profile = store.activeProfile
    func confirmedRow() -> [String: Any]? {
      guard let record = store.activeProfileReleaseRecords.first(where: { $0.id == receiptID }),
        record.kind == .remoteDirectCommit, record.deploymentCommitSHA != nil,
        var row = siteHistoryRow(record, store: store, profile: profile)
      else { return nil }
      row["phase"] = "pushed"
      if record.verifiedRemoteDescendantSHA != nil {
        row["remoteAdvanced"] = true
        row["status"] = CoreL10n.text("已核实此提交在远端分支历史中。分支已有更新，网站部署与页面版本仍需单独验证。")
      }
      return row
    }
    if store.releaseRecords.contains(where: { $0.id == receiptID }) {
      return confirmedRow() ?? unknown
    }
    let receipt: RepositoryWorktreePushRecoveryRecord
    do {
      guard
        let found = try store.worktreePushRecoveryStore.records(profileID: profile.id)
          .first(where: { $0.receiptID == receiptID })
      else { return unknown }
      receipt = found
    } catch { return unknown }
    func visible() -> Bool {
      guard store.activeProfile == profile,
        receipt.repositoryIdentity == DraftRepositoryIdentity(profile: profile),
        let article = receipt.article, accessibleDraft(article.draftID, store: store) != nil
      else { return false }
      return isVisibleReleasePath(article.markdownPath, profile: profile)
        && receipt.committedPaths.allSatisfy { isVisibleReleasePath($0, profile: profile) }
    }
    guard visible() else { return unknown }
    var pending = [
      "phase": "verificationRequired", "id": receiptID.uuidString,
      "commit": String(receipt.commitSHA.prefix(8)),
    ]
    func canCheck() -> Bool {
      !store.isRemoteRepositoryPublishing && !store.isRemoteRepositoryChecking
        && !store.isRepositorySafeSyncOperationRunning && !store.isLocalRepositoryMutationRunning
        && !store.isLocalRepositoryBranchOperationRunning
    }
    guard canCheck() else { return pending }
    let result: RepositoryWorktreePublishResult?
    do {
      result = try await Task.detached(priority: .userInitiated) {
        try RepositoryWorktreePushRetryService().confirmedRecordedPush(receipt, profile: profile)
      }.value
    } catch RepositoryRemotePublicationEvidenceError.missingObject {
      result = nil
      pending["status"] = WorkbenchStore.missingPushHistoryMessage
    } catch { result = nil }
    try requireActiveSite(store)
    try requireEnabled("writing")
    guard !Task.isCancelled, visible() else { return unknown }
    if let result, canCheck() {
      _ = store.restoreConfirmedReceipt(receipt, result: result, profile: profile)
    }
    return confirmedRow() ?? pending
  }

  func publishStatus(_ payload: [String: Any], store: WorkbenchStore) -> [String: Any] {
    let isPublishing = store.isRemoteRepositoryPublishing
    let isChecking = store.isRemoteRepositoryChecking
    let isLocalMutating = store.isLocalRepositoryMutationRunning
    let isSafeSync = store.isRepositorySafeSyncOperationRunning
    let isBranchOp = store.isLocalRepositoryBranchOperationRunning
    let running = isPublishing || isChecking || isLocalMutating || isSafeSync || isBranchOp
    let progress = store.remoteRepositoryPublishProgress
    let phase: String
    if let progress {
      phase = progress.stage.rawValue
    } else if isPublishing {
      phase = "publishing"
    } else if isChecking {
      phase = "checking"
    } else if isSafeSync {
      phase = "syncing"
    } else if isLocalMutating {
      phase = "writing"
    } else if isBranchOp {
      phase = "branching"
    } else {
      phase = "idle"
    }
    let message =
      progress?.message ?? store.publishActionFeedback?.message ?? store.publishActionMessage ?? ""
    let progressValue = progress?.progress ?? progress?.byteProgress ?? (running ? 0.5 : 0.0)
    return [
      "running": running,
      "phase": phase,
      "message": message,
      "progress": progressValue,
      "detail": progress?.detail ?? "",
      "filePath": progress?.filePath ?? "",
      "deployChecking": store.isDeploymentStatusChecking,
      "deployMessage": store.deploymentStatusMessage ?? "",
    ]
  }

  private func preflightIssueRow(
    _ issue: PreflightIssue, draftID: String, source: String, range: NSRange? = nil
  ) -> [String: Any] {
    var row: [String: Any] = [
      "severity": issue.severity.rawValue,
      "title": issue.title,
      "message": issue.message,
      "field": issue.field ?? "",
      "draftID": draftID,
      "source": source,
    ]
    if let range {
      row["range"] = ["location": range.location, "length": range.length]
    }
    return row
  }
}
