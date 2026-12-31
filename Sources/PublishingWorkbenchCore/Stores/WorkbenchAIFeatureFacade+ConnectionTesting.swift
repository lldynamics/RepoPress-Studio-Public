import Foundation
import PublishingAICore

extension WorkbenchAIFeatureFacade {
  public func chatConnectionProfile(for draft: ArticleDraft) -> AIConnectionProfile {
    store.aiConnectionProfile(for: store.profile(for: draft))
  }

  public func chatConnectionTestScope(for draft: ArticleDraft) -> AIChatConnectionTestScope? {
    guard let currentDraft = store.draft(for: draft.id),
      currentDraft.scope == draft.scope
    else { return nil }
    let profile = store.profile(for: currentDraft)
    guard currentDraft.isGeneralDraft || profile.id == currentDraft.scope.siteProfileID else {
      return nil
    }
    return .article(
      draftID: currentDraft.id, draftScope: currentDraft.scope, siteProfileID: profile.id,
      conversationID: activeChatConversationID(for: currentDraft.id))
  }

  public func chatQuickSetupTarget(for scope: AIChatConnectionTestScope) -> AIChatQuickSetupTarget?
  {
    store.aiStore.chatQuickSetupTarget(for: scope)
  }

  public func setUpChatConnection(
    target: AIChatQuickSetupTarget, config: AIProviderConfig, apiKey: String,
    allowSharing: Bool, enableRemoteAI: Bool
  ) async -> AIChatQuickSetupOutcome {
    await store.aiStore.setUpChatConnection(
      target: target, config: config, apiKey: apiKey,
      allowSharing: allowSharing, enableRemoteAI: enableRemoteAI)
  }

  public func testChatConnection(
    scope: AIChatConnectionTestScope,
    connectionProfileID: UUID,
    model: String,
    expectedConfig: AIProviderConfig
  ) async -> AIConnectionTestReport? {
    await store.aiStore.testChatConnection(
      scope: scope, connectionProfileID: connectionProfileID, model: model,
      expectedConfig: expectedConfig)
  }

  public func testConnection(
    connectionProfileID: UUID? = nil,
    model: String? = nil,
    expectedConfig: AIProviderConfig? = nil,
    probeCapabilities: Set<AIProviderCapabilityProbeKind> = []
  ) async -> AIConnectionTestReport? {
    await store.aiStore.testAIConnection(
      connectionProfileID: connectionProfileID,
      model: model,
      expectedConfig: expectedConfig,
      probeCapabilities: probeCapabilities
    )
  }
}
