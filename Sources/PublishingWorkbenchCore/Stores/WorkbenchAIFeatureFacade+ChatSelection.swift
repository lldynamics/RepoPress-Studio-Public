import Foundation
import PublishingAICore

extension WorkbenchAIFeatureFacade {
  /// Window-scoped chat controls must never redirect the globally selected site.
  @discardableResult
  public func selectChatConnectionProfile(_ connectionID: UUID, for draft: ArticleDraft) -> Bool {
    guard !isChatRunning, !isAutomationRunning,
      let currentDraft = store.drafts.first(where: { $0.id == draft.id }),
      currentDraft.siteProfileID == draft.siteProfileID,
      currentDraft.isGeneralDraft == draft.isGeneralDraft
    else { return false }
    return store.selectAIConnectionProfile(
      connectionID, forProfileID: store.profile(for: currentDraft).id)
  }

  public func chatModelGrade(for draft: ArticleDraft) -> AIChatModelGrade {
    store.aiStore.aiChatSessionState(for: draft.id)?.modelGrade ?? .standard
  }

  public func chatSelectedModel(for draft: ArticleDraft) -> String {
    store.aiStore.aiChatSessionState(for: draft.id)?.selectedModel ?? ""
  }

  public func setChatModelGrade(_ grade: AIChatModelGrade, for draft: ArticleDraft) {
    guard !isChatRunning, !isAutomationRunning,
      let currentDraft = store.drafts.first(where: { $0.id == draft.id }),
      currentDraft.siteProfileID == draft.siteProfileID,
      currentDraft.isGeneralDraft == draft.isGeneralDraft
    else { return }
    var state =
      store.aiStore.aiChatSessionState(for: currentDraft.id) ?? AIPublishingChatSessionState()
    state.modelGrade = grade
    state.selectedModel =
      grade == .custom
      ? AIChatModelCatalog.model(
        for: grade, config: chatProviderConfig(for: currentDraft), currentModel: state.selectedModel
      )
      : ""
    store.aiStore.setAIChatSessionState(state, for: currentDraft.id)
    store.save()
  }

  public func setChatCustomModel(_ model: String, for draft: ArticleDraft) {
    let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !model.isEmpty, !isChatRunning, !isAutomationRunning,
      let currentDraft = store.drafts.first(where: { $0.id == draft.id }),
      currentDraft.siteProfileID == draft.siteProfileID,
      currentDraft.isGeneralDraft == draft.isGeneralDraft
    else { return }
    var state =
      store.aiStore.aiChatSessionState(for: currentDraft.id) ?? AIPublishingChatSessionState()
    state.modelGrade = .custom
    state.selectedModel = model
    store.aiStore.setAIChatSessionState(state, for: currentDraft.id)
    store.save()
  }
}
