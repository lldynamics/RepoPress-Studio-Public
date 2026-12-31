import Combine
import Foundation
import PublishingWorkbenchCore
import SwiftUI

/// One window's publishing work. There are exactly two actions: publish the
/// current article on its own, or publish every change of the site. Both
/// prepare a frozen Git review, wait for the user's confirmation, then commit
/// and push. Shared store operations may outlive a cancelled preparation;
/// only the operation that is still current can deliver its result here.
@MainActor
final class WorkspacePublishSession: ObservableObject {
  struct Context: Equatable {
    let windowID: UUID
    let profileID: UUID
    /// Set only while publishing one article: switching articles in this
    /// window invalidates that preparation, but not a site-wide one.
    let draftID: UUID?
  }

  @MainActor
  struct FieldReview {
    let id = UUID()
    let context: Context
    let manualRepairID: UUID?
    let isCompact: Bool
    let controller = ArticleInfoAssistController()
  }

  enum Target: Equatable {
    case article(UUID)
    case all

    var draftID: UUID? {
      if case .article(let draftID) = self { return draftID }
      return nil
    }
  }

  struct Review: Identifiable {
    let id = UUID()
    let target: Target
    let title: String
    let confirmation: RepositoryWorktreePublishConfirmation
    /// A website draft is published by clearing its draft flag first.
    let clearedDraftFlag: Bool
    var compactUpdate: CompactArticleUpdate? = nil
  }

  struct Blockers: Identifiable {
    let id = UUID()
    let draftID: UUID
    let title: String
    let issues: [PreflightIssue]
  }

  struct Outcome: Identifiable {
    let id = UUID()
    let message: String
    let status: PublishActionMessageStatus
    let recordID: UUID?
    /// Offer a read-only check only for an existing commit with unconfirmed push status.
    let offersPushRetry: Bool
    var diagnosis: PublishFailureDiagnosis? = nil
  }

  enum PreparationResult {
    case review(Review)
    case blockers(Blockers)
    case outcome(Outcome)
  }

  let articleUpdates = WorkspaceArticleUpdateTracker()
  @Published private(set) var phase = Phase.idle
  @Published private(set) var pendingBuildAuthorization: RepositoryPublishBuildAuthorizationRequest?
  private var buildAuthorizationContinuation:
    CheckedContinuation<RepositoryPublishBuildAuthorization?, Never>?
  private var buildAuthorizationGeneration: UInt64?
  private var continuesAuthorizedBuild = false
  @Published private(set) var pendingReview: Review?
  @Published private(set) var pendingPushRetry: RepositoryWorktreePushRetryConfirmation?
  @Published var pendingBlockers: Blockers?
  @Published var outcome: Outcome?
  @Published private(set) var isRefreshingChecks = false
  @Published private(set) var fieldReview: FieldReview?
  private var operationTask: Task<Void, Never>?
  private var generation: UInt64 = 0
  private let terminationRegistrationID = UUID()
  private var repairTask: (id: UUID, task: Task<Void, Never>)?
  private var repairGeneration: UInt64 = 0
  private var observedWindowID: UUID?
  private var contextObservations: Set<AnyCancellable> = []
  var presentsSheet: Bool {
    (continuesAuthorizedBuild && phase != .idle && !isBackgroundPublishing)
      || pendingBuildAuthorization != nil
      || pendingReview != nil || pendingPushRetry != nil || pendingBlockers != nil || outcome != nil
  }
  init() {
    let id = terminationRegistrationID
    WorkspaceTerminationCoordinator.shared.registerPublishSession(
      id: id,
      isPublishing: { [weak self] in self?.isPublishing ?? false },
      cancelUnconfirmed: { [weak self] in self?.cancel() }
    )
  }

  deinit {
    let id = terminationRegistrationID
    Task { @MainActor in WorkspaceTerminationCoordinator.shared.unregisterPublishSession(id: id) }
    buildAuthorizationContinuation?.resume(returning: nil)
    operationTask?.cancel()
    repairTask?.task.cancel()
  }

  /// Switching article or site in this window cancels a preparation that no
  /// longer matches it. A commit and push in progress is never interrupted.
  func observeWindow(
    _ window: WorkspaceWindowSession, profileChanges: AnyPublisher<UUID, Never>? = nil
  ) {
    guard observedWindowID != window.windowID else { return }
    contextObservations.removeAll()
    cancel()
    observedWindowID = window.windowID
    window.$selectedDraftID.dropFirst().removeDuplicates().sink { [weak self] _ in
      self?.cancelArticleWork()
    }
    .store(in: &contextObservations)
    window.$windowID.dropFirst().sink { [weak self] _ in self?.cancel() }
      .store(in: &contextObservations)
    profileChanges?.removeDuplicates().dropFirst().sink { [weak self] _ in self?.cancel() }
      .store(in: &contextObservations)
  }

  func context(window: WorkspaceWindowSession, store: WorkbenchStore, target: Target) -> Context? {
    if let draftID = target.draftID {
      guard window.selectedDraftID == draftID,
        let draft = store.draft(for: draftID),
        draft.belongs(toSiteProfileID: store.activeProfileID)
      else { return nil }
    }
    return Context(
      windowID: window.windowID, profileID: store.activeProfileID, draftID: target.draftID)
  }

  func presentFieldReview(
    draftID: UUID, target: PublishReadinessTarget, window: WorkspaceWindowSession,
    store: WorkbenchStore, manualRepairID: UUID?, isCompact: Bool
  ) {
    guard let field = target.aiFixField,
      let context = context(window: window, store: store, target: .article(draftID)),
      let draft = store.draft(for: draftID), !draft.isGeneralDraft
    else { return }
    cancelRepairWork()
    let review = FieldReview(context: context, manualRepairID: manualRepairID, isCompact: isCompact)
    review.controller.presentPicker(
      for: draft, store: store, fields: [field], explicitSingleField: true)
    fieldReview = review
  }

  // MARK: Store-backed flows

  func prepare(
    _ target: Target, context: Context, store: WorkbenchStore,
    currentContext: @escaping @MainActor () -> Context?
  ) {
    prepare(
      target, context: context, currentContext: currentContext,
      operation: { [weak self] in
        await self?.preparation(for: target, store: store)
          ?? .outcome(Self.failure(String(localized: "发布已取消。")))
      })
  }

  func confirm(_ candidate: Review, store: WorkbenchStore) {
    guard phase == .idle, let review = pendingReview, review.id == candidate.id else { return }
    let profileID = store.activeProfileID
    if let update = review.compactUpdate, update.profileID != profileID {
      discardReview(store: store)
      return
    }
    let receiptID = review.compactUpdate == nil ? nil : review.id
    publish(review: review) {
      guard store.activeProfileID == profileID else {
        return Self.failure(String(localized: "文章或站点已切换，请重新发布。"))
      }
      let result = await store.publishRepositoryWorktree(
        review.confirmation, buildConsent: self.buildConsentHandler(store: store),
        receiptID: receiptID)
      store.refreshBatchPublishPlanInBackground()
      if store.activeProfileID == profileID, let draftID = review.target.draftID,
        let draft = store.draft(for: draftID)
      {
        store.publishing.refreshPublishPreviewInBackground(for: draft)
      }
      return Self.outcome(
        result: result, profileID: profileID, store: store, receiptID: receiptID)
    }
  }

  func showFullReview(_ id: UUID) {
    guard phase == .idle, pendingReview?.id == id else { return }
    pendingReview?.compactUpdate = nil
  }

  func discardReview(store: WorkbenchStore) {
    guard !isPublishing else { return }
    pendingReview = nil
  }

  func preparePushRetry(store: WorkbenchStore) {
    guard phase == .idle else { return }
    clearPending()
    generation &+= 1
    let operationGeneration = generation
    phase = .preparingPushRetry
    operationTask = Task { @MainActor [weak self] in
      let confirmation = await store.prepareRepositoryWorktreePushRetry(
        buildConsent: self?.buildConsentHandler(store: store))
      guard let self, self.generation == operationGeneration else { return }
      self.operationTask = nil
      self.phase = .idle
      guard !Task.isCancelled else { return }
      if let confirmation {
        self.pendingPushRetry = confirmation
      } else {
        self.outcome = Self.storeOutcome(
          store, fallback: String(localized: "当前没有需要重新推送的提交。"))
      }
    }
  }

  func confirmPushRetry(
    _ confirmation: RepositoryWorktreePushRetryConfirmation, store: WorkbenchStore
  ) {
    guard phase == .idle, pendingPushRetry?.id == confirmation.id else { return }
    let profileID = store.activeProfileID
    generation &+= 1
    let operationGeneration = generation
    phase = .pushingRetry
    operationTask = Task { @MainActor [weak self] in
      let result = await store.retryRepositoryWorktreePush(
        confirmation, buildConsent: self?.buildConsentHandler(store: store))
      store.refreshBatchPublishPlanInBackground()
      guard let self, self.generation == operationGeneration else { return }
      self.operationTask = nil
      self.phase = .idle
      self.pendingPushRetry = nil
      self.outcome = Self.outcome(result: result, profileID: profileID, store: store)
    }
  }

  func discardPushRetry() {
    guard !isPublishing else { return }
    pendingPushRetry = nil
  }

  private func preparation(for target: Target, store: WorkbenchStore) async -> PreparationResult {
    switch target {
    case .all:
      let title = store.activeProfile.name
      return Self.result(
        await store.prepareAllChangesRepositoryPublish(
          buildConsent: buildConsentHandler(store: store)), target: target, title: title,
        clearedDraftFlag: false, store: store)
    case .article(let draftID):
      guard let draft = store.draft(for: draftID) else {
        return .outcome(Self.failure(String(localized: "文章已不存在。")))
      }
      let clearsDraft = draft.articleState == .draft
      return Self.result(
        await store.prepareArticleRepositoryPublish(
          draftID: draftID, publishAsReady: clearsDraft,
          buildConsent: buildConsentHandler(store: store)), target: target,
        title: draft.title, clearedDraftFlag: clearsDraft, store: store)
    }
  }

  static func result(
    _ preparation: RepositoryPublishPreparation, target: Target, title: String,
    clearedDraftFlag: Bool, store: WorkbenchStore
  ) -> PreparationResult {
    switch preparation {
    case .review(let confirmation):
      return .review(
        Review(
          target: target, title: title, confirmation: confirmation,
          clearedDraftFlag: clearedDraftFlag,
          compactUpdate: RepositoryWorktreePublishConfirmationPresentationPolicy.compactUpdate(
            for: confirmation, target: target, clearedDraftFlag: clearedDraftFlag, store: store)))
    case .blocked(let draftID, let issues):
      return .blockers(Blockers(draftID: draftID, title: title, issues: issues))
    case .unavailable(let message):
      let feedback = store.publishDrawerFeedback.flatMap { $0.message == message ? $0 : nil }
      return .outcome(
        Outcome(
          message: message, status: feedback?.status ?? .warning, recordID: nil,
          offersPushRetry: false, diagnosis: feedback?.diagnosis))
    }
  }

  private static func outcome(
    result: RepositoryWorktreePublishResult?, profileID: UUID, store: WorkbenchStore,
    receiptID: UUID? = nil
  ) -> Outcome {
    guard let result, result.pushed,
      result.remoteCommitSHA?.caseInsensitiveCompare(result.commitSHA) == .orderedSame
    else {
      let fallback = String(localized: "发布没有完成，请稍后重试。")
      let feedback = storeOutcome(store, fallback: fallback)
      if receiptID != nil, feedback.status != .warning, feedback.status != .failure {
        return failure(fallback)
      }
      return feedback
    }
    let recordID =
      receiptID
      ?? store.releaseRecords.first {
        $0.commitSHA == result.commitSHA && $0.siteProfileID == profileID
          && $0.kind == .remoteDirectCommit
      }?.id
    return Outcome(
      message: store.publishActionMessage
        ?? String(localized: "已提交并推送到 \(result.branch)。"),
      status: .success, recordID: recordID, offersPushRetry: false)
  }

  static func storeOutcome(_ store: WorkbenchStore, fallback: String) -> Outcome {
    let feedback = store.publishDrawerFeedback
    let status = feedback?.status ?? .warning
    return Outcome(
      message: feedback?.message ?? fallback, status: status, recordID: nil,
      offersPushRetry: feedback?.source == .gitOperation && feedback?.diagnosis == .verifyPush,
      diagnosis: feedback?.diagnosis)
  }

  private static func failure(_ message: String) -> Outcome {
    Outcome(message: message, status: .warning, recordID: nil, offersPushRetry: false)
  }

  // MARK: Ownership

  /// Delivers a preparation only while its window, site and article still
  /// match. `onDiscard` undoes temporary changes of a result nobody sees.
  @discardableResult
  func prepare(
    _ target: Target,
    context: Context,
    currentContext: @escaping @MainActor () -> Context?,
    operation: @escaping @MainActor () async -> PreparationResult,
    onDiscard: @escaping @MainActor () -> Void = {}
  ) -> Bool {
    guard phase == .idle, currentContext() == context else { return false }
    clearPending()
    generation &+= 1
    let operationGeneration = generation
    phase = .preparing(target)
    operationTask = Task { @MainActor [weak self] in
      guard !Task.isCancelled, self?.generation == operationGeneration,
        currentContext() == context
      else {
        onDiscard()
        return
      }
      let result = await operation()
      guard let self, self.generation == operationGeneration, !Task.isCancelled,
        currentContext() == context
      else {
        onDiscard()
        return
      }
      self.operationTask = nil
      self.phase = .idle
      switch result {
      case .review(let review):
        self.pendingReview = review
      case .blockers(let blockers):
        onDiscard()
        self.pendingBlockers = blockers
      case .outcome(let outcome):
        onDiscard()
        self.outcome = outcome
      }
    }
    return true
  }

  /// A confirmed publish always runs to completion and reports its outcome,
  /// even if the user switches article or site meanwhile.
  @discardableResult
  func publish(
    review: Review,
    operation: @escaping @MainActor () async -> Outcome
  ) -> Bool {
    guard phase == .idle, pendingReview?.id == review.id else { return false }
    generation &+= 1
    let operationGeneration = generation
    phase = .publishing(review.target)
    if let update = review.compactUpdate {
      articleUpdates.begin(review.id, update: update)
      pendingReview = nil
    }
    operationTask = Task { @MainActor [weak self] in
      let outcome = await operation()
      guard let self, self.generation == operationGeneration else { return }
      self.operationTask = nil
      self.phase = .idle
      self.pendingReview = nil
      if !self.articleUpdates.finish(review.id, outcome: outcome) {
        self.outcome = outcome
      }
    }
    return true
  }

  @discardableResult
  func refreshChecks(
    context: Context,
    repairID: UUID,
    currentContext: @escaping @MainActor () -> Context?,
    currentRepairID: @escaping @MainActor () -> UUID?,
    operation: @escaping @MainActor (_ isCurrent: @MainActor () -> Bool) async -> Bool,
    onResult: @escaping @MainActor () -> Void
  ) -> Bool {
    guard !isRefreshingChecks,
      currentContext() == context,
      currentRepairID() == repairID
    else { return false }
    repairGeneration &+= 1
    let refreshGeneration = repairGeneration
    isRefreshingChecks = true
    let task = Task { @MainActor [weak self] in
      let isCurrent: @MainActor () -> Bool = { [weak self] in
        !Task.isCancelled && self?.repairGeneration == refreshGeneration
          && currentContext() == context && currentRepairID() == repairID
      }
      guard isCurrent() else {
        if self?.repairGeneration == refreshGeneration { self?.cancelRepairRefresh() }
        return
      }
      let refreshed = await operation(isCurrent)
      guard let self, self.repairGeneration == refreshGeneration else { return }
      self.repairTask = nil
      self.isRefreshingChecks = false
      if refreshed, isCurrent() { onResult() }
    }
    repairTask = (id: repairID, task: task)
    return true
  }

  func dismissFieldReview(_ expectedID: UUID) {
    guard fieldReview?.id == expectedID else { return }
    discardFieldReview()
    if repairTask?.id == expectedID { cancelRepairRefresh() }
  }

  func cancelRepairWork() {
    discardFieldReview()
    cancelRepairRefresh()
  }

  private func discardFieldReview() {
    guard let fieldReview else { return }
    fieldReview.controller.cancel()
    self.fieldReview = nil
  }

  func cancelRepairRefresh() {
    repairGeneration &+= 1
    repairTask?.task.cancel()
    repairTask = nil
    isRefreshingChecks = false
  }

  /// Cancels preparations and pending reviews. A running commit and push is
  /// left to finish; Git, not this window, owns that outcome.
  func cancel() {
    cancelRepairWork()
    guard !isPublishing || pendingBuildAuthorization != nil else { return }
    if pendingBuildAuthorization != nil { articleUpdates.cancelPendingAuthorization() }
    declineBuildAuthorization()
    generation &+= 1
    operationTask?.cancel()
    operationTask = nil
    phase = .idle
    pendingReview = nil
    pendingPushRetry = nil
    pendingBlockers = nil
  }

  /// The user closed the publish sheet without choosing an action.
  func sheetDidDismiss(store: WorkbenchStore) {
    if pendingBuildAuthorization != nil { cancel() }
    pendingBlockers = nil
    outcome = nil
    discardPushRetry()
    discardReview(store: store)
  }

  private func cancelArticleWork() {
    cancelRepairWork()
    let isArticleWork: Bool
    switch phase {
    case .preparing(.article): isArticleWork = true
    case .publishing(.article) where pendingBuildAuthorization != nil: isArticleWork = true
    case .idle: isArticleWork = pendingReview?.target.draftID != nil || pendingBlockers != nil
    default: isArticleWork = false
    }
    guard isArticleWork else { return }
    cancel()
  }

  private func clearPending() {
    declineBuildAuthorization()
    continuesAuthorizedBuild = false
    pendingReview = nil
    pendingPushRetry = nil
    pendingBlockers = nil
    outcome = nil
  }

  private func buildConsentHandler(store: WorkbenchStore) -> RepositoryPublishBuildConsentHandler {
    let operationGeneration = generation
    let profile = store.activeProfile
    return { [weak self, weak store] request in
      guard let self, let store, !Task.isCancelled,
        self.generation == operationGeneration, store.activeProfile == profile,
        request.profileID == profile.id
      else { return nil }
      let authorization = await self.requestBuildAuthorization(request)
      guard !Task.isCancelled, self.generation == operationGeneration,
        store.activeProfile == profile
      else { return nil }
      return authorization
    }
  }

  /// The sheet owns one continuation. Cancellation and late button events can
  /// complete it at most once, and a new generation never inherits approval.
  func requestBuildAuthorization(
    _ request: RepositoryPublishBuildAuthorizationRequest
  ) async -> RepositoryPublishBuildAuthorization? {
    guard !Task.isCancelled, pendingBuildAuthorization == nil else { return nil }
    let operationGeneration = generation
    let authorization: RepositoryPublishBuildAuthorization? = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard !Task.isCancelled, generation == operationGeneration,
          pendingBuildAuthorization == nil
        else {
          continuation.resume(returning: nil)
          return
        }
        buildAuthorizationContinuation = continuation
        buildAuthorizationGeneration = operationGeneration
        pendingBuildAuthorization = request
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.finishBuildAuthorization(request, allow: false) }
    }
    return Task.isCancelled ? nil : authorization
  }

  func finishBuildAuthorization(
    _ request: RepositoryPublishBuildAuthorizationRequest, allow: Bool
  ) {
    guard pendingBuildAuthorization == request else { return }
    let isCurrent = buildAuthorizationGeneration == generation
    let continuation = buildAuthorizationContinuation
    buildAuthorizationContinuation = nil
    buildAuthorizationGeneration = nil
    pendingBuildAuthorization = nil
    continuesAuthorizedBuild = allow && isCurrent
    continuation?.resume(returning: allow && isCurrent ? request.authorize() : nil)
  }

  private func declineBuildAuthorization() {
    guard let request = pendingBuildAuthorization else { return }
    finishBuildAuthorization(request, allow: false)
  }

  func waitUntilIdle() async {
    let operation = operationTask
    let repair = repairTask?.task
    await operation?.value
    await repair?.value
  }
}
