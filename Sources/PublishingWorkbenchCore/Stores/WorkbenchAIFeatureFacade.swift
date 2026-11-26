import Combine
import Foundation
import PublishingAICore
import PublishingKnowledgeCore

@MainActor
public final class WorkbenchAIFeatureFacade: ObservableObject {
  unowned let store: WorkbenchStore
  private var cancellables = Set<AnyCancellable>()
  public let inlineStructuredEditReviewState = AIInlineStructuredEditReviewState()

  init(store: WorkbenchStore) {
    self.store = store
    store.publishingStore.objectWillChange
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
    store.aiWorkspaceStore.anyPropertyChange
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
    store.aiStore.objectWillChange
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
    store.imageStore.objectWillChange
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
    store.siteMaintenanceStore.objectWillChange
      .sink { [weak self] _ in self?.objectWillChange.send() }
      .store(in: &cancellables)
  }

  public var tokenAvailability: KeychainTokenAvailability {
    store.aiTokenAvailability
  }

  public var credentialStorageMode: AICredentialStorageMode {
    store.aiStore.aiCredentialStorageMode
  }

  public func credentialStorageMode(forConnectionProfileID id: UUID) -> AICredentialStorageMode {
    store.aiStore.aiCredentialStorageMode(forConnectionProfileID: id)
  }

  public func keyAvailability(
    forConnectionProfileID connectionProfileID: UUID
  ) -> KeychainTokenAvailability {
    store.aiStore.aiKeyAvailability(
      forConnectionProfileID: connectionProfileID
    )
  }

  public var isActionRunning: Bool {
    store.isAIActionRunning
  }

  public var actionMessage: String? {
    store.aiActionMessage
  }

  public var actionResult: AIPublishingActionResult? {
    store.aiActionResult
  }

  public var dataSharingConsent: AIDataSharingConsentPresentation {
    store.aiStore.aiDataSharingConsentPresentation
  }

  public func dataSharingConsent(
    for config: AIProviderConfig
  ) -> AIDataSharingConsentPresentation {
    store.aiStore.aiDataSharingConsentPresentation(for: config)
  }

  public var isRemoteAIEnabled: Bool {
    store.aiStore.isRemoteAIEnabled
  }

  public var metadataSuggestion: AIPublishingMetadataSuggestion? {
    store.aiMetadataSuggestion
  }

  public var chatDraftID: UUID? {
    store.aiChatDraftID
  }

  public var chatMessages: [AIPublishingChatMessage] {
    if store.aiChatContextMode == .general {
      return store.aiStore.activeGeneralAIChatConversation?.messages ?? []
    }
    return store.aiChatMessages
  }

  public var chatContextMode: AIPublishingChatContextMode {
    store.aiChatContextMode
  }

  public var chatKnowledgePolicy: KnowledgeRetrievalPolicy {
    store.aiChatKnowledgePolicy
  }

  public var chatModelGrade: AIChatModelGrade {
    store.aiChatModelGrade
  }

  public var chatReasoningLevel: AIChatReasoningLevel {
    store.aiChatReasoningLevel
  }

  public var chatSelectedModel: String {
    store.aiChatSelectedModel
  }

  /// The active reusable connection owns the ChatGPT/App Server effort
  /// override.  Interactive chat currently resolves this through the active
  /// connection even when a general conversation is visible; keeping the
  /// setting at that boundary makes the quick switch sheet and the request
  /// path agree on which profile is being edited.
  public var chatReasoningEffortOverride: String? {
    store.activeAIConnectionProfile.config.resolvedAdvancedSettings
      .reasoningEffortOverride?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
  }

  public var chatCustomPrompts: [AIPublishingCustomPrompt] {
    store.aiChatCustomPrompts
  }

  public var activeChatConversationID: UUID? {
    guard let draftID = store.aiChatDraftID else { return nil }
    return store.aiStore.activeAIChatConversationID(for: draftID)
  }

  public var generalChatConversationsIncludingArchived: [AIConversation] {
    store.aiStore.generalAIChatConversations(includingArchived: true)
  }

  public var activeGeneralChatConversationID: UUID? {
    store.aiStore.activeGeneralAIChatConversationID
  }

  public var activeGeneralChatConversation: AIConversation? {
    store.aiStore.activeGeneralAIChatConversation
  }

  public func generalChatConversation(
    withID conversationID: UUID,
    includingArchived: Bool = true
  ) -> AIConversation? {
    store.aiStore.generalAIChatConversation(
      withID: conversationID,
      includingArchived: includingArchived
    )
  }

  public var activeGeneralChatConnectionProfile: AIConnectionProfile {
    store.aiStore.activeGeneralAIChatConversation?.connectionProfileID
      .flatMap(store.aiConnectionProfile(for:))
      ?? store.activeAIConnectionProfile
  }

  public var activeGeneralChatConnectionProfileID: UUID? {
    store.aiStore.activeGeneralAIChatConversation?.connectionProfileID
  }

  public var activeGeneralChatProviderConfig: AIProviderConfig? {
    activeGeneralChatConnectionProfileID
      .flatMap(store.aiConnectionProfile(for:))?
      .config
  }

  public var generalChatManualRetryState: AIGeneralChatManualRetryState? {
    store.aiStore.aiGeneralChatManualRetryState
  }

  public func startNewGeneralChatConversation(
    connectionProfileID: UUID? = nil
  ) -> AIConversation? {
    store.aiStore.startNewGeneralAIChatConversation(
      connectionProfileID: connectionProfileID
    )
  }

  @discardableResult
  public func selectGeneralChatConversation(_ conversationID: UUID) -> Bool {
    store.aiStore.selectGeneralAIChatConversation(conversationID)
  }

  @discardableResult
  public func setGeneralChatConnectionProfile(
    _ connectionProfileID: UUID,
    conversationID: UUID? = nil
  ) -> Bool {
    store.aiStore.setGeneralAIChatConnectionProfile(
      connectionProfileID,
      conversationID: conversationID
    )
  }

  @discardableResult
  public func setGeneralChatModelGrade(
    _ modelGrade: AIChatModelGrade,
    conversationID: UUID? = nil
  ) -> Bool {
    store.aiStore.setGeneralAIChatModelGrade(
      modelGrade,
      conversationID: conversationID
    )
  }

  @discardableResult
  public func setGeneralChatSelectedModel(
    _ model: String,
    conversationID: UUID? = nil
  ) -> Bool {
    store.aiStore.setGeneralAIChatSelectedModel(
      model,
      conversationID: conversationID
    )
  }

  @discardableResult
  public func setGeneralChatKnowledgePolicy(
    _ policy: KnowledgeRetrievalPolicy,
    conversationID: UUID? = nil
  ) -> Bool {
    store.aiStore.setGeneralAIChatKnowledgePolicy(
      policy,
      conversationID: conversationID
    )
  }

  @discardableResult
  public func sendGeneralChatMessage(
    _ text: String,
    conversationID: UUID? = nil,
    connectionProfileID: UUID? = nil,
    imageAttachments: [AIChatImageAttachment] = [],
    contextReferences: [AIContextReference] = [],
    ownerToken: UUID? = nil,
    expectedConversation: AIChatGeneralConversationExpectation? = nil
  ) async -> AIPublishingChatMessage? {
    await store.aiStore.sendGeneralAIChatMessage(
      text,
      conversationID: conversationID,
      connectionProfileID: connectionProfileID,
      imageAttachments: imageAttachments,
      contextReferences: contextReferences,
      ownerToken: ownerToken,
      expectedConversation: expectedConversation
    )
  }

  @discardableResult
  public func retryLastFailedGeneralChatReply(
    confirmingPossibleDuplicateCharge: Bool = false,
    conversationID: UUID? = nil,
    ownerToken: UUID? = nil
  ) async -> AIPublishingChatMessage? {
    await store.aiStore.retryLastFailedGeneralAIChatReply(
      confirmingPossibleDuplicateCharge: confirmingPossibleDuplicateCharge,
      conversationID: conversationID,
      ownerToken: ownerToken
    )
  }

  public func activeChatConversationID(for draftID: UUID) -> UUID? {
    store.aiStore.activeAIChatConversationID(for: draftID)
  }

  public func chatConversations(
    for draftID: UUID,
    includingArchived: Bool = false
  ) -> [AIConversation] {
    store.aiStore.aiChatConversations(
      for: draftID,
      includingArchived: includingArchived
    )
  }

  public var isAssistantPresented: Bool {
    store.isAIPublishingAssistantPresented
  }

  public var selectedChatDraft: ArticleDraft? {
    store.selectedDraft
  }

  /// Inspector windows may retain a local selection while another window is
  /// key. Callers that have a window-scoped identifier must not fall back to
  /// the shared `selectedDraft`.
  public func chatDraft(for draftID: UUID) -> ArticleDraft? {
    store.draft(for: draftID)
  }

  public var chatMessage: String? {
    store.aiChatMessage
  }

  public var isChatRunning: Bool {
    store.isAIChatRunning
  }

  public var isAutomationRunning: Bool {
    store.aiWorkspaceStore.isAutomationRunning
  }

  public var automationRunRecords: [WorkbenchAutomationRunRecord] {
    store.automationRunRecords
  }

  public var chatManualRetryState: AIChatManualRetryState? {
    store.aiChatManualRetryState
  }

  @discardableResult
  public func recordKnowledgeBacklinks(
    _ citations: [KnowledgeCitation],
    target: KnowledgeBacklinkTarget
  ) async -> KnowledgeBacklinkRecordingResult {
    await store.knowledge.recordBacklinks(citations: citations, target: target)
  }

  @discardableResult
  public func openKnowledgeCitation(_ citation: KnowledgeCitation) -> Bool {
    guard store.knowledge.selectCitation(citation) else { return false }
    store.hideAIPublishingAssistant()
    store.selectSection(.library)
    return true
  }

  public func refreshKeyAvailability() {
    store.refreshAIKeyAvailability()
  }

  public func setCredentialStorageMode(_ mode: AICredentialStorageMode) {
    store.setAICredentialStorageMode(mode)
  }

  public func setCredentialStorageMode(
    _ mode: AICredentialStorageMode, connectionProfileID: UUID
  ) {
    store.setAICredentialStorageMode(mode, connectionProfileID: connectionProfileID)
  }

  @discardableResult
  public func saveAPIKey(_ token: String, connectionProfileID: UUID? = nil) -> Bool {
    store.aiStore.saveAIAPIKey(token, forConnectionProfileID: connectionProfileID)
  }

  public func deleteAPIKey(connectionProfileID: UUID? = nil) {
    store.aiStore.deleteAIAPIKey(forConnectionProfileID: connectionProfileID)
  }

  public func discoverModels(
    for connectionProfileID: UUID,
    config: AIProviderConfig
  ) async throws -> [AIModelDescriptor] {
    try await store.aiStore.discoverAIModels(
      forConnectionProfileID: connectionProfileID,
      requestedConfig: config
    )
  }

  public func grantDataSharingConsent() {
    store.aiStore.grantAIDataSharingConsent()
  }

  public func grantDataSharingConsent(
    for config: AIProviderConfig,
    enablingRemoteAI: Bool
  ) {
    store.aiStore.grantAIDataSharingConsent(
      for: config,
      enablingRemoteAI: enablingRemoteAI
    )
  }

  public func revokeDataSharingConsent(connectionProfileID: UUID? = nil) {
    store.aiStore.revokeAIDataSharingConsent(connectionProfileID: connectionProfileID)
  }

  public func setRemoteAIEnabled(_ enabled: Bool) {
    store.aiStore.setRemoteAIEnabled(enabled)
  }

  public func hideAssistant() {
    store.hideAIPublishingAssistant()
  }

  public func closeAssistantPanel() {
    store.hideAIPublishingAssistant()
    store.setInspectorPresented(false)
  }

  public func prepareChat(for draft: ArticleDraft) {
    store.prepareAIChat(for: draft)
  }

  public func setChatModelGrade(_ grade: AIChatModelGrade) {
    store.setAIChatModelGrade(grade)
  }

  public func setChatReasoningLevel(_ level: AIChatReasoningLevel) {
    store.setAIChatReasoningLevel(level)
  }

  @discardableResult
  public func setGeneralChatReasoningLevel(
    _ level: AIChatReasoningLevel,
    conversationID: UUID? = nil
  ) -> Bool {
    store.aiStore.setGeneralAIChatReasoningLevel(
      level,
      conversationID: conversationID
    )
  }

  public func setChatCustomModel(_ model: String) {
    store.setAIChatCustomModel(model)
  }

  /// Persists the ChatGPT/App Server reasoning effort on the active reusable
  /// connection profile.  A nil/blank override restores the model default and
  /// keeps an otherwise empty advanced-settings value absent from the snapshot.
  public func setChatReasoningEffortOverride(_ effort: String?) {
    var profile = store.activeAIConnectionProfile
    var config = profile.config
    var advancedSettings = config.resolvedAdvancedSettings
    advancedSettings.reasoningEffortOverride =
      effort?
      .trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    config.advancedSettings = advancedSettings.isDefault ? nil : advancedSettings
    profile.config = config
    _ = store.updateAIConnectionProfile(profile)
  }

  public func resetChatModelToProfileDefault() {
    store.resetAIChatModelToProfileDefault()
  }

  public func updateChatDraft(_ draft: ArticleDraft) {
    store.updateDraft(draft)
  }

  public func selectChatDraft(_ id: UUID?) {
    store.selectDraft(id)
    if let draft = store.selectedDraft {
      store.prepareAIChat(for: draft)
    }
  }

  public func saveChatDraftChanges() {
    store.save()
  }

  public func chatProfile(for draft: ArticleDraft) -> SiteProfile {
    store.profile(for: draft)
  }

  public func chatProviderConfig(for draft: ArticleDraft) -> AIProviderConfig {
    store.aiProviderConfig(for: store.profile(for: draft))
  }

  /// The reusable profiles are exposed to the chat shortcut sheet so changing
  /// an endpoint does not require leaving the writing workspace.
  public var chatConnectionProfiles: [AIConnectionProfile] {
    store.aiConnectionProfiles
  }

  public var activeChatConnectionProfile: AIConnectionProfile {
    store.activeAIConnectionProfile
  }

  public func selectChatConnectionProfile(_ connectionID: UUID) {
    store.selectAIConnectionProfile(connectionID)
  }

  public func relatedChatArticleSuggestions(
    for draft: ArticleDraft,
    limit: Int = 5
  ) -> [SiteRelationSuggestion] {
    store.relatedArticleSuggestions(for: draft, limit: limit)
  }

  public func setActionResult(_ result: AIPublishingActionResult?) {
    store.setAIActionResult(result)
  }

  public func setActionMessage(_ message: String?) {
    store.setAIActionMessage(message)
  }

  public func setChatContextMode(_ mode: AIPublishingChatContextMode) {
    store.setAIChatContextMode(mode)
  }

  public func setChatKnowledgePolicy(_ policy: KnowledgeRetrievalPolicy) {
    store.setAIChatKnowledgePolicy(policy)
  }

  public func setChatMessage(_ message: String?) {
    store.setAIChatMessage(message)
  }

  @discardableResult
  public func saveChatCustomPrompt(title: String, prompt: String) -> AIPublishingCustomPrompt? {
    store.saveAIChatCustomPrompt(title: title, prompt: prompt)
  }

  public func deleteChatCustomPrompt(_ promptID: AIPublishingCustomPrompt.ID) {
    store.deleteAIChatCustomPrompt(promptID)
  }

  @discardableResult
  public func selectChatConversation(_ conversationID: UUID) -> Bool {
    store.selectAIChatConversation(conversationID)
  }

  @discardableResult
  public func startNewChatConversation(
    draft: ArticleDraft? = nil
  ) -> AIConversation? {
    store.startNewAIChatConversation(draft: draft)
  }

  @discardableResult
  public func renameChatConversation(
    _ conversationID: UUID,
    title: String?
  ) -> Bool {
    store.renameAIChatConversation(conversationID, title: title)
  }

  @discardableResult
  public func archiveChatConversation(_ conversationID: UUID) -> Bool {
    store.archiveAIChatConversation(conversationID)
  }

  @discardableResult
  public func restoreChatConversation(_ conversationID: UUID) -> Bool {
    store.restoreAIChatConversation(conversationID)
  }

  @discardableResult
  public func deleteChatConversation(_ conversationID: UUID) -> Bool {
    store.deleteAIChatConversation(conversationID)
  }

  @discardableResult
  public func branchChatConversation(
    after messageID: AIPublishingChatMessage.ID,
    draft: ArticleDraft? = nil
  ) -> AIConversation? {
    store.branchAIChatConversation(after: messageID, draft: draft)
  }

  public func cancelChatReply(expectedOwnerToken: UUID) {
    store.aiStore.cancelAIChatReply(expectedOwnerToken: expectedOwnerToken)
  }

  @discardableResult
  public func executeAutomationPlan(
    conversationID: UUID,
    messageID: AIPublishingChatMessage.ID,
    onlyStepID: UUID? = nil,
    confirmedStepIDs: Set<UUID> = []
  ) async -> WorkbenchAutomationExecutionResult? {
    await store.executeAutomationPlan(
      conversationID: conversationID,
      messageID: messageID,
      onlyStepID: onlyStepID,
      confirmedStepIDs: confirmedStepIDs
    )
  }

  public func automationDraftPreview(
    conversationID: UUID,
    messageID: AIPublishingChatMessage.ID,
    stepID: UUID
  ) -> WorkbenchAutomationDraftPreview? {
    store.automationDraftPreview(
      conversationID: conversationID,
      messageID: messageID,
      stepID: stepID
    )
  }

  public func cancelAutomationPlan(
    conversationID: UUID,
    messageID: AIPublishingChatMessage.ID
  ) {
    store.cancelAutomationPlan(
      conversationID: conversationID,
      messageID: messageID
    )
  }

  @discardableResult
  public func rollbackAutomationRun(_ recordID: UUID) -> Int {
    store.rollbackAutomationRun(recordID)
  }

  @discardableResult
  public func retryLastFailedChatReply(
    confirmingPossibleDuplicateCharge: Bool,
    draft: ArticleDraft? = nil,
    ownerToken: UUID? = nil,
    expectedContextMode: AIPublishingChatContextMode? = nil
  ) async -> AIPublishingChatMessage? {
    await store.retryLastFailedAIChatReply(
      confirmingPossibleDuplicateCharge: confirmingPossibleDuplicateCharge,
      draft: draft,
      ownerToken: ownerToken,
      expectedContextMode: expectedContextMode
    )
  }

  public func chatImageAttachmentLoadResult(
    for draft: ArticleDraft,
    attachmentIDs: Set<UUID>
  ) async -> AIChatImageAttachmentLoadResult {
    await store.aiStore.aiChatImageAttachmentLoadResult(
      for: draft,
      attachmentIDs: attachmentIDs
    )
  }

  public func recordStructuredEditFeedback(
    _ decision: AILocalEditFeedbackDecision,
    proposal: AIStructuredEditProposal,
    model: String?
  ) {
    var records = localFeedbackRecords()
    records.append(
      AILocalEditFeedbackRecord(
        decision: decision,
        actionIdentifier: "structured.edit.\(proposal.category.rawValue)",
        modelIdentifier: model?.nilIfEmpty ?? "unknown",
        category: proposal.category
      )
    )
    persistLocalFeedbackRecords(records)
  }

  @discardableResult
  public func performAction(
    _ kind: AIPublishingActionKind,
    draft: ArticleDraft,
    selectedText: String? = nil
  ) async -> AIPublishingActionResult? {
    await store.performAIAction(kind, draft: draft, selectedText: selectedText)
  }

  @discardableResult
  public func performAction(
    _ convergence: AIPublishingActionConvergence,
    draft: ArticleDraft,
    selectedText: String? = nil
  ) async -> AIPublishingActionResult? {
    await store.performAIAction(convergence, draft: draft, selectedText: selectedText)
  }

  public func translateRSSArticle(
    _ article: RSSArticle,
    target: RSSArticleTranslationTarget
  ) async throws -> RSSArticleTranslationResult {
    try await store.aiStore.translateRSSArticle(article, target: target)
  }

  private func localFeedbackRecords() -> [AILocalEditFeedbackRecord] {
    guard
      let data = UserDefaults.standard.data(
        forKey: "aiLocalContentFreeFeedbackRecords"
      ),
      let records = try? JSONDecoder().decode(
        [AILocalEditFeedbackRecord].self,
        from: data
      )
    else {
      return []
    }
    return AILocalEditFeedbackService().boundedRecords(records)
  }

  private func persistLocalFeedbackRecords(
    _ records: [AILocalEditFeedbackRecord]
  ) {
    let bounded = AILocalEditFeedbackService().boundedRecords(records)
    guard let data = try? JSONEncoder().encode(bounded) else { return }
    UserDefaults.standard.set(data, forKey: "aiLocalContentFreeFeedbackRecords")
  }
}
