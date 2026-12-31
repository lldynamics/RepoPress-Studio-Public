import Foundation
import PublishingDomainContracts

extension BrowserWorkbenchSession {
  struct PublishPlan {
    let owner: String?
    let profile: SiteProfile
    let id: UUID
    let version: String
    let expires: ContinuousClock.Instant
    let review: RepositoryWorktreePublishConfirmation
    let warnings: [String]
  }

  func transferLocalDraftToSite(_ payload: [String: Any], store: WorkbenchStore) throws
    -> [String: Any]
  {
    try requireEnabled("writing")
    try requireWritable(store)
    guard let target = payload["siteID"] as? String, let targetID = UUID(uuidString: target),
      optionalBoolean(payload["confirmed"]) == true
    else { throw Self.invalid }
    guard targetID == profileID else { throw Self.conflict }

    let draft = try matchingDraft(payload, store: store, includeLocal: true)
    guard draft.isGeneralDraft else { throw Self.conflict }
    try checkBodySize(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown)
    let plan = store.draftOwnershipTransferPlan(
      draftIDs: [draft.id], operation: .moveToSite, targetProfileID: targetID)
    let publishing = store.publishingStore
    let previousUndo = publishing.latestDraftOwnershipTransferUndoState
    let previousReusePlan = publishing.latestGeneralDraftReusePlan
    guard plan.canApply,
      let moved = publishing.applyDraftOwnershipTransfer(
        plan, store: store, changesDesktopSelection: false)
    else {
      throw BrowserWorkbenchFailure(
        status: 409, message: "无法将文章加入当前站点，请在 Mac 上核对目标站点或文章路径。")
    }
    // Keep the ownership change and any failure rollback in one main-actor turn.
    // The transferred draft has no project binding, so saving cannot write a Git file.
    guard store.saveDraftImmediately(draftID: draft.id) else {
      if publishing.undoLatestDraftOwnershipTransfer(
        expectedUndoID: moved.undoID, store: store, restoresDesktopSelection: false)
      {
        publishing.latestDraftOwnershipTransferUndoState = previousUndo
        publishing.latestGeneralDraftReusePlan = previousReusePlan
        _ = store.saveDraftImmediately(draftID: draft.id)
      }
      throw BrowserWorkbenchFailure(
        status: 503, message: "Mac 尚未确认写入，请保留修改，并在主窗口检查文件冲突或保存状态。")
    }
    return try openedDraftResponse(
      currentDraft(draft.id, store: store), includeLocal: true, store: store)
  }

  func preparePublish(
    _ payload: [String: Any], store: WorkbenchStore, owner: String?
  ) async throws -> [String: Any] {
    try requireWritable(store)
    // Older pages used promoteDraft to ask for a combined mutation. Recognize
    // their source draft so the response can direct them to the separate action.
    let allowLocal = allowsLocalDraft(payload) || optionalBoolean(payload["promoteDraft"]) == true
    let draft = try matchingDraft(payload, store: store, includeLocal: allowLocal)
    let profile = store.activeProfile
    guard !draft.isGeneralDraft else {
      throw BrowserWorkbenchFailure(status: 409, message: "仅本地草稿不能直接发布，请先转为站点文章。")
    }
    guard !draft.draft else {
      throw BrowserWorkbenchFailure(status: 409, message: "这篇文章仍标记为网站草稿。请先修改并保存稿件状态。")
    }
    let baseline = publishBaseline(for: draft, store: store)
    let prepared = await store.prepareArticleRepositoryPublish(
      draftID: draft.id, requiresCurrentSelection: false,
      buildConsent: nativeBuildConsent(
        for: draft, store: store, profile: profile, preparing: baseline))
    try requireWritable(store)
    guard store.activeProfile == profile,
      let current = accessibleDraft(draft.id, store: store),
      matchesPublishBaseline(
        baseline, current: current, store: store, profile: profile, preparing: true)
    else { throw Self.conflict }
    guard case .review(let review) = prepared,
      let target = review.articleVerificationTarget, target.draftID == current.id,
      let scope = review.pathScope, !scope.isEmpty, !review.snapshot.paths.isEmpty,
      scope.contains(target.markdownPath),
      Set(review.snapshot.paths).isSubset(of: Set(scope)),
      scope.allSatisfy({ path in
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\")
          && !path.split(separator: "/").contains("..") && !profile.isPrivateContentPath(path)
      }),
      review.snapshot.outgoingHistory?.isHistoryReviewComplete ?? true,
      RepositoryWorktreeFileReview.isComplete(
        entries: review.snapshot.entries, reviews: review.fileReviews),
      review.safetyReport.canPublish, review.sitePreflightResult?.blocksPublication == false,
      !review.articlePreflightIssues.contains(where: { $0.severity == .error })
    else {
      throw BrowserWorkbenchFailure(
        status: 409, message: "未取得可直接确认的单篇发布清单。请在 Mac 主窗口核对站点、变更或待确认事项。")
    }

    // Show the native warning titles; detailed messages can contain excerpts and local paths.
    let warnings =
      review.safetyReport.warnings.map { $0.title + " · " + $0.message }
      + review.articlePreflightIssues
      .filter { PublishCheckClassification.classify($0) == .warning }
      .map(\.title)
    let now = ContinuousClock.now
    plans = plans.filter { _, plan in
      plan.expires > now && (plan.owner != owner || plan.id != current.id)
    }
    let ownedPlans = plans.filter { $0.value.owner == owner }
    if ownedPlans.count >= 8,
      let oldest = ownedPlans.min(by: { $0.value.expires < $1.value.expires })?.key
    {
      plans[oldest] = nil
    }
    guard plans.count < 256 else {
      throw BrowserWorkbenchFailure(status: 429, message: "正在处理其他请求，请稍后再试。")
    }
    let token = UUID()
    let currentVersion = version(current, store: store)
    plans[token] = PublishPlan(
      owner: owner, profile: profile, id: current.id, version: currentVersion,
      expires: now.advanced(by: .seconds(300)), review: review, warnings: warnings)
    let details = publishReviewDetails(review)
    return [
      "plan": token.uuidString, "title": current.title, "files": review.snapshot.paths,
      "changedFiles": details.changedFiles, "outgoingCommits": details.outgoingCommits,
      "version": currentVersion, "previousVersion": baseline.version,
      "branch": review.snapshot.branch, "warnings": warnings,
      "siteID": profile.id.uuidString, "siteName": profile.name, "path": target.markdownPath,
      "promoted": false,
    ]
  }

  private struct PublishBaseline {
    let draft: ArticleDraft
    let body: DraftBodyEditorBuffer
    let version: String
  }

  private func publishBaseline(for draft: ArticleDraft, store: WorkbenchStore) -> PublishBaseline {
    PublishBaseline(
      draft: draft, body: store.draftBodyEditorBuffer(for: draft.id),
      version: version(draft, store: store))
  }

  private func matchesPublishBaseline(
    _ baseline: PublishBaseline, current: ArticleDraft, store: WorkbenchStore,
    profile: SiteProfile, preparing: Bool
  ) -> Bool {
    let body = store.draftBodyEditorBuffer(for: current.id)
    guard body.revision == baseline.body.revision,
      body.hasSameSource(as: baseline.body.bodyMarkdown)
    else { return false }
    if version(current, store: store) == baseline.version { return true }

    // Preparing an unbound site draft can add its first project path. Accept
    // one such revision only when the bound file represents the reviewed text.
    var original = baseline.draft
    original.bodyMarkdown = baseline.body.bodyMarkdown
    let path = profile.markdownPath(for: original).normalizedRelativePath()
    guard preparing, original.repositoryPath == nil, original.repositoryBinding == nil,
      current.editorMetadataRevision == original.editorMetadataRevision &+ 1,
      current.repositoryPath == path, let binding = current.repositoryBinding,
      binding.identity == DraftRepositoryIdentity(profile: profile), binding.repositoryPath == path,
      binding.projectFileRenderedContentDigest
        == original.renderedRepositoryContentDigest(profile: profile)
    else { return false }

    var withoutBinding = current
    withoutBinding.preserveRepositoryState(from: original)
    return withoutBinding.hasSameEditorMetadata(as: original)
      && withoutBinding.hasSameListMetadata(as: original)
      && withoutBinding.translationLink == original.translationLink
  }

  private func nativeBuildConsent(
    for draft: ArticleDraft, store: WorkbenchStore, profile: SiteProfile,
    preparing: PublishBaseline? = nil
  ) -> RepositoryPublishBuildConsentHandler {
    let baseline = preparing ?? publishBaseline(for: draft, store: store)
    let id = draft.id
    return { [weak self, weak store] request in
      guard let self, let store, !Task.isCancelled, !self.showingBuildRequest,
        request.profileID == profile.id, store.activeProfile == profile,
        let current = self.accessibleDraft(id, store: store),
        self.matchesPublishBaseline(
          baseline, current: current, store: store, profile: profile, preparing: preparing != nil)
      else { return nil }
      self.showingBuildRequest = true
      defer { self.showingBuildRequest = false }
      let accepted = await self.requestBuildPermission(
        profile.name, request.repositoryPath, request.commands)
      guard accepted, !Task.isCancelled,
        store.activeProfile == profile, let latest = self.accessibleDraft(id, store: store),
        self.matchesPublishBaseline(
          baseline, current: latest, store: store, profile: profile, preparing: preparing != nil)
      else { return nil }
      return request.authorize()
    }
  }

  func confirmPublish(
    _ payload: [String: Any], store: WorkbenchStore, owner: String?
  ) async throws -> [String: Any] {
    try requireWritable(store)
    let draft = try matchingDraft(payload, store: store)
    guard let token = payload["plan"] as? String, let planID = UUID(uuidString: token),
      let plan = plans[planID], plan.owner == owner, plan.expires > ContinuousClock.now,
      plan.profile == store.activeProfile, plan.id == draft.id,
      plan.version == version(draft, store: store)
    else {
      throw BrowserWorkbenchFailure(status: 409, message: "发布确认已失效，请重新检查这篇文章。")
    }
    guard plan.warnings.isEmpty || optionalBoolean(payload["acknowledgeWarnings"]) == true else {
      throw BrowserWorkbenchFailure(status: 400, message: "请核对这次发布的提醒后再确认。")
    }
    plans.removeValue(forKey: planID)
    pendingPublishReceipts[planID] = (draft.id, owner)
    defer { pendingPublishReceipts[planID] = nil }
    guard
      let result = await store.publishRepositoryWorktree(
        plan.review,
        buildConsent: nativeBuildConsent(for: draft, store: store, profile: plan.profile),
        receiptID: planID),
      result.pushed
    else {
      throw BrowserWorkbenchFailure(status: 409, message: "未确认推送成功。请在 Mac 核对发布记录后再操作。")
    }
    try requireActiveSite(store)
    var response: [String: Any] = [
      "published": true,
      "commit": result.commitSHA,
      "branch": result.branch,
      "pushed": result.pushed,
      "committedPaths": result.committedPaths,
      "promoted": false,
      "receiptID": planID.uuidString,
    ]
    if let remoteCommitSHA = result.remoteCommitSHA {
      response["remoteCommit"] = remoteCommitSHA
    }
    if let updated = accessibleDraft(draft.id, store: store) {
      response["version"] = version(updated, store: store)
      response["siteDraft"] = updated.draft
      response["localDraft"] = updated.isGeneralDraft
    }
    return response
  }
}
