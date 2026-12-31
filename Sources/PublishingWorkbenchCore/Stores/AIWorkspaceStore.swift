import Combine
import Foundation
import Observation

/// Shared AI workspace state. Views that read these properties are tracked
/// by Observation per property; Combine-based facades bridge through
/// `publisher(for:)` until they are migrated as well.
@MainActor
@Observable
public final class AIWorkspaceStore {
  @ObservationIgnored private let propertyChanges = PassthroughSubject<AnyKeyPath, Never>()

  public internal(set) var aiTokenAvailability: KeychainTokenAvailability {
    didSet {
      guard oldValue != aiTokenAvailability else { return }
      propertyChanges.send(\AIWorkspaceStore.aiTokenAvailability)
    }
  }
  public internal(set) var aiActionResult: AIPublishingActionResult? {
    didSet {
      guard oldValue != aiActionResult else { return }
      propertyChanges.send(\AIWorkspaceStore.aiActionResult)
    }
  }
  public internal(set) var aiActionMessage: String? {
    didSet {
      if oldValue != aiActionMessage {
        propertyChanges.send(\AIWorkspaceStore.aiActionMessage)
      }
      if aiActionMessageIsFailure {
        aiActionMessageIsFailure = false
      }
    }
  }
  public internal(set) var aiActionMessageIsFailure = false {
    didSet {
      guard oldValue != aiActionMessageIsFailure else { return }
      propertyChanges.send(\AIWorkspaceStore.aiActionMessageIsFailure)
    }
  }
  public internal(set) var isAIActionRunning: Bool {
    didSet {
      guard oldValue != isAIActionRunning else { return }
      propertyChanges.send(\AIWorkspaceStore.isAIActionRunning)
    }
  }
  public internal(set) var aiMetadataApplicationRecords: [AIPublishingMetadataApplicationRecord] {
    didSet {
      guard oldValue != aiMetadataApplicationRecords else { return }
      propertyChanges.send(\AIWorkspaceStore.aiMetadataApplicationRecords)
    }
  }
  public internal(set) var automationRunRecords: [WorkbenchAutomationRunRecord] {
    didSet {
      guard oldValue != automationRunRecords else { return }
      propertyChanges.send(\AIWorkspaceStore.automationRunRecords)
    }
  }
  public internal(set) var aiMetadataSuggestionDraftID: UUID? {
    didSet {
      guard oldValue != aiMetadataSuggestionDraftID else { return }
      propertyChanges.send(\AIWorkspaceStore.aiMetadataSuggestionDraftID)
    }
  }
  public internal(set) var aiMetadataSuggestion: AIPublishingMetadataSuggestion? {
    didSet {
      guard oldValue != aiMetadataSuggestion else { return }
      propertyChanges.send(\AIWorkspaceStore.aiMetadataSuggestion)
    }
  }
  public internal(set) var isAIMetadataSuggestionRunning: Bool {
    didSet {
      guard oldValue != isAIMetadataSuggestionRunning else { return }
      propertyChanges.send(\AIWorkspaceStore.isAIMetadataSuggestionRunning)
    }
  }
  public internal(set) var aiChatDraftID: UUID? {
    didSet {
      guard oldValue != aiChatDraftID else { return }
      propertyChanges.send(\AIWorkspaceStore.aiChatDraftID)
    }
  }
  public internal(set) var aiChatConversationTitle: String? {
    didSet {
      guard oldValue != aiChatConversationTitle else { return }
      propertyChanges.send(\AIWorkspaceStore.aiChatConversationTitle)
    }
  }
  // Structural writes invalidate the list. Stream ticks update only its last
  // assistant in place, so synchronous readers still see the current text
  // without making every observer walk the transcript on every publication.
  @ObservationIgnored private var messageStorage: [AIPublishingChatMessage]
  @ObservationIgnored private var hasUnpublishedMessageChanges = false
  public internal(set) var aiChatMessages: [AIPublishingChatMessage] {
    get {
      access(keyPath: \.aiChatMessages)
      return messageStorage
    }
    set {
      guard hasUnpublishedMessageChanges || messageStorage != newValue else { return }
      withMutation(keyPath: \.aiChatMessages) {
        messageStorage = newValue
        hasUnpublishedMessageChanges = false
      }
      propertyChanges.send(\AIWorkspaceStore.aiChatMessages)
    }
  }
  public internal(set) var aiChatContextMode: AIPublishingChatContextMode {
    didSet {
      guard oldValue != aiChatContextMode else { return }
      propertyChanges.send(\AIWorkspaceStore.aiChatContextMode)
    }
  }
  public internal(set) var aiChatKnowledgePolicy: KnowledgeRetrievalPolicy {
    didSet {
      guard oldValue != aiChatKnowledgePolicy else { return }
      propertyChanges.send(\AIWorkspaceStore.aiChatKnowledgePolicy)
    }
  }
  public internal(set) var aiChatModelGrade: AIChatModelGrade {
    didSet {
      guard oldValue != aiChatModelGrade else { return }
      propertyChanges.send(\AIWorkspaceStore.aiChatModelGrade)
    }
  }
  public internal(set) var aiChatReasoningLevel: AIChatReasoningLevel {
    didSet {
      guard oldValue != aiChatReasoningLevel else { return }
      propertyChanges.send(\AIWorkspaceStore.aiChatReasoningLevel)
    }
  }
  public internal(set) var aiChatSelectedModel: String {
    didSet {
      guard oldValue != aiChatSelectedModel else { return }
      propertyChanges.send(\AIWorkspaceStore.aiChatSelectedModel)
    }
  }
  public internal(set) var aiChatFocusedParagraphID: String? {
    didSet {
      guard oldValue != aiChatFocusedParagraphID else { return }
      propertyChanges.send(\AIWorkspaceStore.aiChatFocusedParagraphID)
    }
  }
  public internal(set) var aiChatCustomPrompts: [AIPublishingCustomPrompt] {
    didSet {
      guard oldValue != aiChatCustomPrompts else { return }
      propertyChanges.send(\AIWorkspaceStore.aiChatCustomPrompts)
    }
  }
  @ObservationIgnored private var conversationStorage: [AIConversation]
  public internal(set) var aiConversations: [AIConversation] {
    get {
      access(keyPath: \.aiConversations)
      return conversationStorage
    }
    set {
      withMutation(keyPath: \.aiConversations) { conversationStorage = newValue }
      propertyChanges.send(\AIWorkspaceStore.aiConversations)
    }
  }
  public internal(set) var activeAIConversationIDsByDraftID: [UUID: UUID] {
    didSet {
      guard oldValue != activeAIConversationIDsByDraftID else { return }
      propertyChanges.send(\AIWorkspaceStore.activeAIConversationIDsByDraftID)
    }
  }
  public internal(set) var activeAIConversationIDsByScope: [String: UUID] {
    didSet {
      guard oldValue != activeAIConversationIDsByScope else { return }
      propertyChanges.send(\AIWorkspaceStore.activeAIConversationIDsByScope)
    }
  }
  public internal(set) var pendingAIQuickPromptRequest: AIPublishingQuickPromptRequest? {
    didSet {
      guard oldValue != pendingAIQuickPromptRequest else { return }
      propertyChanges.send(\AIWorkspaceStore.pendingAIQuickPromptRequest)
    }
  }
  public var pendingAIQuickPrompt: AIPublishingQuickPrompt? {
    pendingAIQuickPromptRequest?.prompt
  }
  public internal(set) var aiChatMessage: String? {
    didSet {
      if oldValue != aiChatMessage {
        propertyChanges.send(\AIWorkspaceStore.aiChatMessage)
      }
      if aiChatMessageIsFailure {
        aiChatMessageIsFailure = false
      }
    }
  }
  public internal(set) var aiChatMessageIsFailure = false {
    didSet {
      guard oldValue != aiChatMessageIsFailure else { return }
      propertyChanges.send(\AIWorkspaceStore.aiChatMessageIsFailure)
    }
  }
  public internal(set) var isAIChatRunning: Bool {
    didSet {
      guard oldValue != isAIChatRunning else { return }
      propertyChanges.send(\AIWorkspaceStore.isAIChatRunning)
    }
  }
  public internal(set) var isAutomationRunning: Bool {
    didSet {
      guard oldValue != isAutomationRunning else { return }
      propertyChanges.send(\AIWorkspaceStore.isAutomationRunning)
    }
  }
  public internal(set) var activeAutomationPlanID: UUID? {
    didSet {
      guard oldValue != activeAutomationPlanID else { return }
      propertyChanges.send(\AIWorkspaceStore.activeAutomationPlanID)
    }
  }
  public internal(set) var automationCancellationRequested: Bool {
    didSet {
      guard oldValue != automationCancellationRequested else { return }
      propertyChanges.send(\AIWorkspaceStore.automationCancellationRequested)
    }
  }
  public internal(set) var seoSocialPreviewSnapshots: [UUID: SEOSocialPreviewSnapshot] {
    didSet {
      guard oldValue != seoSocialPreviewSnapshots else { return }
      propertyChanges.send(\AIWorkspaceStore.seoSocialPreviewSnapshots)
    }
  }
  public internal(set) var seoSocialPreviewSnapshot: SEOSocialPreviewSnapshot? {
    didSet {
      guard oldValue != seoSocialPreviewSnapshot else { return }
      propertyChanges.send(\AIWorkspaceStore.seoSocialPreviewSnapshot)
    }
  }
  public internal(set) var seoSocialPreviewMessage: String? {
    didSet {
      guard oldValue != seoSocialPreviewMessage else { return }
      propertyChanges.send(\AIWorkspaceStore.seoSocialPreviewMessage)
    }
  }
  public internal(set) var isAIPublishingAssistantPresented: Bool {
    didSet {
      guard oldValue != isAIPublishingAssistantPresented else { return }
      propertyChanges.send(\AIWorkspaceStore.isAIPublishingAssistantPresented)
    }
  }

  init(
    aiTokenAvailability: KeychainTokenAvailability = KeychainTokenAvailability(hasToken: false),
    aiActionResult: AIPublishingActionResult? = nil,
    aiActionMessage: String? = nil,
    isAIActionRunning: Bool = false,
    aiMetadataApplicationRecords: [AIPublishingMetadataApplicationRecord] = [],
    automationRunRecords: [WorkbenchAutomationRunRecord] = [],
    aiMetadataSuggestionDraftID: UUID? = nil,
    aiMetadataSuggestion: AIPublishingMetadataSuggestion? = nil,
    isAIMetadataSuggestionRunning: Bool = false,
    aiChatDraftID: UUID? = nil,
    aiChatConversationTitle: String? = nil,
    aiChatMessages: [AIPublishingChatMessage] = [],
    aiChatContextMode: AIPublishingChatContextMode = .site,
    aiChatKnowledgePolicy: KnowledgeRetrievalPolicy = .automatic,
    aiChatModelGrade: AIChatModelGrade = .standard,
    aiChatReasoningLevel: AIChatReasoningLevel = .deep,
    aiChatSelectedModel: String = "",
    aiChatFocusedParagraphID: String? = nil,
    aiChatCustomPrompts: [AIPublishingCustomPrompt] = [],
    aiConversations: [AIConversation] = [],
    activeAIConversationIDsByDraftID: [UUID: UUID] = [:],
    activeAIConversationIDsByScope: [String: UUID] = [:],
    pendingAIQuickPromptRequest: AIPublishingQuickPromptRequest? = nil,
    aiChatMessage: String? = nil,
    isAIChatRunning: Bool = false,
    isAutomationRunning: Bool = false,
    activeAutomationPlanID: UUID? = nil,
    automationCancellationRequested: Bool = false,
    seoSocialPreviewSnapshots: [UUID: SEOSocialPreviewSnapshot] = [:],
    seoSocialPreviewSnapshot: SEOSocialPreviewSnapshot? = nil,
    seoSocialPreviewMessage: String? = nil,
    isAIPublishingAssistantPresented: Bool = false
  ) {
    self.aiTokenAvailability = aiTokenAvailability
    self.aiActionResult = aiActionResult
    self.aiActionMessage = aiActionMessage
    self.isAIActionRunning = isAIActionRunning
    self.aiMetadataApplicationRecords = aiMetadataApplicationRecords
    self.automationRunRecords = automationRunRecords
    self.aiMetadataSuggestionDraftID = aiMetadataSuggestionDraftID
    self.aiMetadataSuggestion = aiMetadataSuggestion
    self.isAIMetadataSuggestionRunning = isAIMetadataSuggestionRunning
    self.aiChatDraftID = aiChatDraftID
    self.aiChatConversationTitle = aiChatConversationTitle
    self.messageStorage = aiChatMessages
    self.aiChatContextMode = aiChatContextMode
    self.aiChatKnowledgePolicy = aiChatKnowledgePolicy
    self.aiChatModelGrade = aiChatModelGrade
    self.aiChatReasoningLevel = aiChatReasoningLevel
    self.aiChatSelectedModel = aiChatSelectedModel
    self.aiChatFocusedParagraphID = aiChatFocusedParagraphID
    self.aiChatCustomPrompts = aiChatCustomPrompts
    self.conversationStorage = aiConversations
    self.activeAIConversationIDsByDraftID = activeAIConversationIDsByDraftID
    self.activeAIConversationIDsByScope = activeAIConversationIDsByScope
    self.pendingAIQuickPromptRequest = pendingAIQuickPromptRequest
    self.aiChatMessage = aiChatMessage
    self.isAIChatRunning = isAIChatRunning
    self.isAutomationRunning = isAutomationRunning
    self.activeAutomationPlanID = activeAutomationPlanID
    self.automationCancellationRequested = automationCancellationRequested
    self.seoSocialPreviewSnapshots = seoSocialPreviewSnapshots
    self.seoSocialPreviewSnapshot = seoSocialPreviewSnapshot
    self.seoSocialPreviewMessage = seoSocialPreviewMessage
    self.isAIPublishingAssistantPresented = isAIPublishingAssistantPresented
  }
}

extension AIWorkspaceStore {
  /// Combine bridge with `@Published` projection semantics: the current
  /// value on subscription, then each assigned value synchronously.
  func publisher<Value>(
    for keyPath: KeyPath<AIWorkspaceStore, Value>
  ) -> AnyPublisher<Value, Never> {
    Deferred { [weak self] in
      Just(self?[keyPath: keyPath]).compactMap { $0 }
    }
    .append(
      propertyChanges
        .filter { $0 == keyPath }
        .compactMap { [weak self] _ in self?[keyPath: keyPath] }
    )
    .eraseToAnyPublisher()
  }

  /// Emits after any tracked property changes.
  var anyPropertyChange: AnyPublisher<Void, Never> {
    propertyChanges.map { _ in () }.eraseToAnyPublisher()
  }

  /// Only a known assistant at the tail may bypass transcript notifications.
  /// A concurrent structural change falls back to the normal identity lookup.
  func replaceStreamingTail(
    _ message: AIPublishingChatMessage, conversationID: UUID, scope: AIConversationScope
  ) -> Bool {
    guard message.role == .assistant,
      let index = conversationStorage.firstIndex(where: {
        $0.id == conversationID && $0.scope == scope && !$0.isArchived
      }),
      conversationStorage[index].messages.last?.id == message.id,
      let tail = conversationStorage[index].messages.indices.last
    else { return false }

    if case .draft(let draftID) = scope, aiChatDraftID == draftID,
      activeAIConversationIDsByDraftID[draftID] == conversationID
    {
      guard messageStorage.last?.id == message.id, let activeTail = messageStorage.indices.last
      else { return false }
      messageStorage[activeTail] = message
      hasUnpublishedMessageChanges = true
    }
    let createdAt = conversationStorage[index].createdAt
    conversationStorage[index].messages[tail] = message
    conversationStorage[index].updatedAt = max(Date(), createdAt)
    return true
  }

  /// Applies a chat session snapshot without touching unchanged properties.
  /// Streaming ticks only evolve messages and occasionally the title.
  func applyChatSessionState(_ state: AIPublishingChatSessionState, streaming: Bool = false) {
    if aiChatConversationTitle != state.conversationTitle {
      aiChatConversationTitle = state.conversationTitle
    }
    aiChatMessages = state.messages
    guard !streaming else { return }
    if aiChatContextMode != state.contextMode { aiChatContextMode = state.contextMode }
    if aiChatKnowledgePolicy != state.knowledgePolicy {
      aiChatKnowledgePolicy = state.knowledgePolicy
    }
    if aiChatModelGrade != state.modelGrade { aiChatModelGrade = state.modelGrade }
    if aiChatReasoningLevel != state.reasoningLevel {
      aiChatReasoningLevel = state.reasoningLevel
    }
    if aiChatSelectedModel != state.selectedModel { aiChatSelectedModel = state.selectedModel }
    if aiChatFocusedParagraphID != state.focusedParagraphID {
      aiChatFocusedParagraphID = state.focusedParagraphID
    }
  }
}
