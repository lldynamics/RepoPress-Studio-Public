import PublishingWorkbenchCore
import SwiftUI

extension ContentView {
  func publishFromToolbar() {
    if let draftID = publishableArticleID {
      publishArticle(draftID)
    }
  }

  var publishableArticleID: UUID? {
    guard windowSession.selectedSection == .writing,
      let draftID = windowSession.selectedDraftID,
      let draft = store.draft(for: draftID),
      !draft.isGeneralDraft,
      draft.belongs(toSiteProfileID: store.activeProfileID)
    else { return nil }
    return draftID
  }

  var publishCommandAction: PublishCommandAction {
    let draftID = publishableArticleID
    var publishCurrent: (@MainActor @Sendable () -> Void)?
    if let draftID {
      publishCurrent = { publishArticle(draftID) }
    }
    var command = PublishCommandAction(
      currentArticleID: draftID,
      isBusy: publishSession.isBusy,
      publishArticle: publishCurrent,
      publishAll: { publishAllChanges() }
    )
    command.reviewInWriting = { id in
      guard windowSession.selectedDraftID == id, let draft = store.draft(for: id),
        draft.belongs(toSiteProfileID: store.activeProfileID), !draft.isGeneralDraft
      else { return }
      focusWindowDraft(id, section: .writing)
      openPublishChecks()
    }
    return command
  }

  private func publishArticle(_ draftID: UUID) {
    guard publishableArticleID == draftID, activateCurrentWindowSharedContext() else { return }
    startPublish(.article(draftID))
  }

  private func publishAllChanges() {
    guard activateCurrentWindowSharedContext() else { return }
    startPublish(.all)
  }

  private func startPublish(_ target: WorkspacePublishSession.Target) {
    clearArticlePublishRepair()
    let currentContext: @MainActor () -> WorkspacePublishSession.Context? = {
      publishSession.context(window: windowSession, store: store, target: target)
    }
    guard let context = currentContext() else { return }
    publishSession.prepare(target, context: context, store: store, currentContext: currentContext)
  }

  func navigateToPublishIssue(draftID: UUID, target: PublishReadinessTarget) {
    guard store.draft(for: draftID) != nil else { return }
    clearArticlePublishRepair()
    isFocusMode = false
    let route = ArticlePublishRepairRoutePolicy.route(for: target)

    switch route {
    case .repository:
      focusWindowDraft(draftID, section: route.workspaceSection)
      repositoryContextStage = .overview

    case .article(let articleTarget):
      focusWindowDraft(draftID, section: route.workspaceSection)
      let repairSession = ArticlePublishRepairSession(draftID: draftID, target: articleTarget)
      articlePublishRepairSession = repairSession
      let request = PublishReadinessNavigationRequest(draftID: draftID, target: articleTarget)
      publishReadinessNavigationRequest = request
      if let tab = articleTarget.inspectorTab {
        windowSession.inspectorTab = .information
        articleInspectorPresentation.select(tab, for: draftID, section: .writing)
      }
      switch articleTarget {
      case .body(let text, let span):
        store.requestEditorFocus(draftID: draftID, field: "body", query: text, selectedRange: span)
        if let request = store.editorFocusRequest {
          windowSession.registerEditorFocusRequest(request.id)
        }
      case .images(let attachmentID):
        if let attachmentID {
          _ = store.focusImageInspector(
            draftID: draftID, attachmentID: attachmentID, section: .writing)
        }
        revealPublishIssueInspector(request)
      case .metadata, .seo:
        revealPublishIssueInspector(request)
      case .repository:
        break
      }
    }
  }

  private func revealPublishIssueInspector(_ request: PublishReadinessNavigationRequest) {
    if prepareInspectorForUserRequest() {
      store.setInspectorPresented(true)
    } else {
      readinessInspectorSheet = request
    }
  }

  /// Shows the 发布检查 panel: in the inspector when the window has room for
  /// it, otherwise in a sheet. Publishing still goes through its own sheet.
  func openPublishChecks(message: String? = nil) {
    guard activateCurrentWindowSharedContext() else { return }
    clearArticlePublishRepair()
    windowSession.receiveSharedDraft(store.selectedDraftID)
    let showsInspector = prepareInspectorForUserRequest()
    deferredPublishIssue.cancel()
    isFocusMode = false
    windowSession.inspectorTab = .publish
    withAnimation(
      WorkbenchMotion.animation(
        for: .drawerPresentation,
        reduceMotion: accessibilityReduceMotion
      )
    ) {
      if showsInspector {
        modalPresentation.dismiss(.compactPublishInspector)
        store.setInspectorPresented(true)
      } else {
        modalPresentation.present(.compactPublishInspector)
      }
    }
    if let message {
      store.setPublishActionMessage(message, status: .information)
    }
  }

  var compactPublishSheetContent: some View {
    VStack(spacing: 0) {
      HStack {
        Text("发布检查").font(.workbenchHeadline)
          .accessibilityIdentifier("workspace-compact-publish-sheet")
        Spacer()
        Button("关闭") { modalPresentation.dismiss(.compactPublishInspector) }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("compact-publish-close")
      }
      .padding(WorkbenchSpacing.control)
      Divider()
      PublishChecklistView(
        publishingFacade: store.publishing, store: store,
        draftID: windowSession.selectedDraftID,
        onNavigateIssue: { draftID, target in
          deferredPublishIssue.enqueue(
            profileID: store.activeProfileID, draftID: draftID, target: target)
          modalPresentation.dismiss(.compactPublishInspector)
        },
        onRequestAIFix: { requestPublishAIFix(draftID: $0, target: $1, isCompact: true) }
      )
    }
    .frame(width: 420, height: 620)
    .background { publishFieldReviewHost(isCompact: true) }
  }

  /// The one sheet of the publish flow. Its content follows the session:
  /// confirmation, blocking checks, push retry, then the outcome.
  @ViewBuilder
  var publishSheetContent: some View {
    if let request = publishSession.pendingBuildAuthorization {
      RepositoryPublishBuildTrustConfirmationView(
        request: request,
        cancelAction: { publishSession.finishBuildAuthorization(request, allow: false) },
        confirmAction: { publishSession.finishBuildAuthorization(request, allow: true) }
      )
      .interactiveDismissDisabled(false)
    } else if let review = publishSession.pendingReview, let update = review.compactUpdate {
      CompactArticleUpdateConfirmationView(
        update: update,
        fullReviewAction: { publishSession.showFullReview(review.id) },
        cancelAction: { publishSession.discardReview(store: store) },
        confirmAction: { publishSession.confirm(review, store: store) }
      )
    } else if let review = publishSession.pendingReview {
      RepositoryWorktreePublishConfirmationView(
        confirmation: review.confirmation,
        subject: review.title,
        siteName: store.activeProfile.name,
        isUpdate: review.target.draftID.flatMap(store.draft(for:))?.articleState == .published,
        note: review.clearedDraftFlag
          ? String(localized: "这篇文章仍是草稿。确认发布后才会取消草稿标记。") : nil,
        isPublishing: publishSession.isPublishing,
        cancelAction: { publishSession.discardReview(store: store) },
        confirmAction: { publishSession.confirm(review, store: store) }
      )
      .interactiveDismissDisabled(publishSession.isPublishing)
    } else if let confirmation = publishSession.pendingPushRetry {
      RepositoryWorktreePushRetryConfirmationView(
        confirmation: confirmation,
        isPublishing: publishSession.isPublishing,
        cancelAction: { publishSession.discardPushRetry() },
        confirmAction: { publishSession.confirmPushRetry(confirmation, store: store) },
        feedback: nil,
        reviewAgainAction: { publishSession.preparePushRetry(store: store) }
      )
      .interactiveDismissDisabled(publishSession.isPublishing)
    } else if let blockers = publishSession.pendingBlockers {
      PublishBlockersView(
        blockers: blockers,
        navigate: { target in
          publishSession.pendingBlockers = nil
          deferredPublishIssue.enqueue(
            profileID: store.activeProfileID, draftID: blockers.draftID, target: target)
        },
        dismissAction: { publishSession.pendingBlockers = nil }
      )
    } else if let outcome = publishSession.outcome {
      PublishOutcomeView(
        store: store,
        outcome: outcome,
        isBusy: publishSession.isBusy,
        retryPushAction: { publishSession.preparePushRetry(store: store) },
        openHistoryAction: {
          publishSession.outcome = nil
          openReleaseHistorySubpage()
        },
        dismissAction: { publishSession.outcome = nil }
      )
    } else if publishSession.isBusy && !publishSession.isBackgroundPublishing {
      ProgressView(publishSession.progressTitle ?? String(localized: "正在准备发布…"))
        .padding(WorkbenchSpacing.spacious)
        .frame(width: 580)
        .interactiveDismissDisabled(true)
    }
  }

  /// Runs for every site transition, including A -> B -> A before a render,
  /// so a deferred repair request from the old site can never be replayed.
  func resetProfileScopedWindowState() {
    windowSession.selectedContentHealthIssue = nil
    deferredPublishIssue.cancel()
    clearArticlePublishRepair()
  }

  func requestPublishAIFix(draftID: UUID, target: PublishReadinessTarget, isCompact: Bool) {
    publishSession.presentFieldReview(
      draftID: draftID, target: target, window: windowSession, store: store,
      manualRepairID: articlePublishRepairSession?.id, isCompact: isCompact)
  }

  func publishFieldReviewHost(isCompact: Bool) -> some View {
    WorkspacePublishFieldReviewHost(
      session: publishSession, window: windowSession, store: store, isCompact: isCompact,
      currentManualRepairID: { articlePublishRepairSession?.id })
  }

  func returnToPublishChecks(from repairSession: ArticlePublishRepairSession, advance: Bool = false)
  {
    guard articlePublishRepairSession?.id == repairSession.id,
      !publishSession.isRefreshingChecks
    else { return }
    guard store.draft(for: repairSession.draftID) != nil else {
      endArticlePublishRepair(
        repairSession,
        message: String(localized: "文章已不存在，无法返回发布检查。"))
      return
    }
    let currentContext: @MainActor () -> WorkspacePublishSession.Context? = {
      publishSession.context(
        window: windowSession, store: store, target: .article(repairSession.draftID))
    }
    guard let context = currentContext() else { return }
    publishSession.refreshDraftChecks(
      context: context, repairID: repairSession.id, store: store,
      currentContext: currentContext,
      currentRepairID: { articlePublishRepairSession?.id },
      onResult: {
        if advance, let draft = store.draft(for: repairSession.draftID),
          windowSession.selectedDraftID == draft.id, draft.siteProfileID == store.activeProfileID
        {
          let readiness = ArticlePublishAttention.readiness(store: store, draft: draft)
          if !readiness.isAwaitingPreflight, !readiness.isLoading,
            let next = readiness.issueGroups.flatMap(\.issues).first(where: {
              !$0.isOptionalOptimization && $0.draftID == draft.id
                && $0.canNavigate(using: store.cachedPreflightResult(for: draft.id))
            })
          {
            navigateToPublishIssue(draftID: draft.id, target: next.target)
            return
          }
        }
        openPublishChecks(message: String(localized: "发布检查已刷新。"))
      })
  }

  func endArticlePublishRepair(
    _ repairSession: ArticlePublishRepairSession,
    message: String? = nil
  ) {
    guard articlePublishRepairSession?.id == repairSession.id else { return }
    clearArticlePublishRepair()
    if let message {
      store.setPublishActionMessage(message, status: .information)
    }
  }

  func clearArticlePublishRepair() {
    articlePublishRepairSession = nil
    publishSession.cancelRepairWork()
    publishReadinessNavigationRequest = nil
    readinessInspectorSheet = nil
  }

  func performDeferredPublishIssueIfReady() {
    guard modalPresentation.presented == nil,
      let request = deferredPublishIssue.consume(
        isKeyWindow: windowSession.isKeyWindow, currentProfileID: store.activeProfileID)
    else { return }
    navigateToPublishIssue(draftID: request.draftID, target: request.target)
  }

  @discardableResult
  func activateCurrentWindowSharedContext() -> Bool {
    guard controlActiveState == .key else { return false }
    let activate: (WorkspaceSection, UUID?) -> Void = { section, draftID in
      activateSharedContext(section: section, draftID: draftID)
    }
    let wasKeyWindow = windowSession.isKeyWindow
    windowSession.setKeyWindow(true, activateSharedContext: activate)
    if wasKeyWindow {
      windowSession.activateSharedContext(activate)
    }
    return true
  }

  func activateSharedContext(
    section: WorkspaceSection,
    draftID: UUID?
  ) {
    if store.selectedSection != section {
      store.selectSection(section)
    }
    let activatedDraftID = store.activateDraftSelectionContext(draftID)
    windowSession.receiveSharedDraft(activatedDraftID)
  }
}

private struct WorkspacePublishFieldReviewHost: View {
  @ObservedObject var session: WorkspacePublishSession
  let window: WorkspaceWindowSession
  let store: WorkbenchStore
  let isCompact: Bool
  let currentManualRepairID: @MainActor () -> UUID?

  var body: some View {
    if let review = session.fieldReview, review.isCompact == isCompact {
      ArticleInfoAssistSheetHost(
        controller: review.controller, store: store,
        isCurrentDraft: { draftID in
          session.ownsFieldReview(
            review, draftID: draftID, window: window, store: store,
            manualRepairID: currentManualRepairID())
        },
        onChanged: { draftID in
          session.refreshFieldReview(
            review, draftID: draftID, window: window, store: store,
            currentManualRepairID: currentManualRepairID)
        }
      )
      .id(review.id)
      .onDisappear { session.dismissFieldReview(review.id) }
    }
  }
}

extension WorkspacePublishSession {
  func ownsFieldReview(
    _ review: FieldReview, draftID: UUID, window: WorkspaceWindowSession, store: WorkbenchStore,
    manualRepairID: UUID?
  ) -> Bool {
    fieldReview?.id == review.id && review.manualRepairID == manualRepairID
      && review.context.draftID == draftID
      && context(window: window, store: store, target: .article(draftID)) == review.context
  }

  func refreshFieldReview(
    _ review: FieldReview, draftID: UUID, window: WorkspaceWindowSession, store: WorkbenchStore,
    currentManualRepairID: @escaping @MainActor () -> UUID?
  ) {
    let currentRepairID: @MainActor () -> UUID? = { [weak self] in
      guard let self,
        self.ownsFieldReview(
          review, draftID: draftID, window: window, store: store,
          manualRepairID: currentManualRepairID())
      else { return nil }
      return review.id
    }
    guard currentRepairID() != nil else { return }
    // The latest edit or undo needs its own refresh even if the last one is running.
    cancelRepairRefresh()
    refreshDraftChecks(
      context: review.context, repairID: review.id, store: store,
      currentContext: { [weak self] in
        self?.context(window: window, store: store, target: .article(draftID))
      },
      currentRepairID: currentRepairID)
  }

  @discardableResult
  func refreshDraftChecks(
    context: Context, repairID: UUID, store: WorkbenchStore,
    currentContext: @escaping @MainActor () -> Context?,
    currentRepairID: @escaping @MainActor () -> UUID?,
    onResult: @escaping @MainActor () -> Void = {}
  ) -> Bool {
    guard let draftID = context.draftID else { return false }
    return refreshChecks(
      context: context, repairID: repairID, currentContext: currentContext,
      currentRepairID: currentRepairID,
      operation: { isCurrent in
        let preflight = await store.runPreflight(for: draftID)
        guard isCurrent() else { return false }
        if preflight == nil || store.cachedPreflightResult(for: draftID) == nil {
          // A concurrent refresh or an editor update can supersede the forced request.
          guard await store.ensurePreflight(for: draftID) != nil, isCurrent() else { return false }
        }
        guard store.cachedPreflightResult(for: draftID) != nil,
          await store.refreshPublishPreview(for: draftID) != nil
        else { return false }
        return store.cachedPreflightResult(for: draftID) != nil
      },
      onResult: onResult)
  }
}

struct RepositoryPublishBuildTrustConfirmationView: View {
  let request: RepositoryPublishBuildAuthorizationRequest
  let cancelAction: () -> Void
  let confirmAction: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Label(String(localized: "确认运行发布前构建"), systemImage: "terminal.fill")
        .font(.workbenchTitle2.weight(.semibold))
      Text(request.repositoryPath)
        .font(.workbenchMetadata.monospaced()).textSelection(.enabled)
      Text(request.commands.joined(separator: "\n"))
        .font(.workbenchMetadata.monospaced()).textSelection(.enabled)
      Label(
        String(
          localized:
            "构建会以你的用户权限在这台 Mac 上执行仓库代码，包括项目配置和已安装依赖。只有信任此仓库及其依赖时才继续。本次确认只允许这一次构建；发布确认后的复检需要再次授权。"),
        systemImage: "exclamationmark.shield.fill"
      )
      .font(.workbenchBody).foregroundStyle(WorkbenchTheme.warning)
      HStack {
        Spacer()
        Button(String(localized: "取消"), role: .cancel, action: cancelAction)
          .keyboardShortcut(.cancelAction)
        Button(String(localized: "允许这次构建"), action: confirmAction)
          .workbenchProminentActionStyle().keyboardShortcut(.defaultAction)
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .workbenchSheetSize(.compact)
    .accessibilityIdentifier("repository-publish-build-trust-confirmation")
  }
}

extension ContentView {
  @ViewBuilder
  func readinessInspectorSheetContent(_ request: PublishReadinessNavigationRequest) -> some View {
    WorkbenchModalSurface {
      VStack(spacing: 0) {
        if let initialDraft = store.draft(for: request.draftID) {
          WorkspaceTaskInspector(
            section: .writing,
            draft: Binding(
              get: { store.draft(for: request.draftID) ?? initialDraft },
              set: { store.updateDraftMetadataFromEditor($0) }
            ),
            store: store,
            rssStore: rssStore,
            presentation: articleInspectorPresentation
          )
          .environment(\.publishReadinessNavigationRequest, request)
        } else {
          EmptyStateView(
            title: "文章已不存在。",
            systemImage: "doc.questionmark",
            density: .compactPane
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        Divider()
        HStack {
          Spacer()
          Button("完成") { readinessInspectorSheet = nil }
            .workbenchProminentActionStyle()
            .keyboardShortcut(.cancelAction)
        }
        .padding(WorkbenchSpacing.card)
      }
    }
    .workbenchSheetSize(.compact)
    .onExitCommand { readinessInspectorSheet = nil }
  }
}
