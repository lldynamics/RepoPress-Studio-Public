import Foundation
import PublishingAICore

extension WorkbenchAIStore {
  func permitsChatReference(_ reference: AIContextReference, localEndpoint: Bool) -> Bool {
    switch reference.kind {
    case .currentSelection, .currentArticle, .specifiedArticle, .publishCheck:
      guard let id = reference.resourceID.flatMap(UUID.init(uuidString:)),
        let draft = store.draft(for: id)
      else { return false }
      return localEndpoint || !draft.isPrivate
    case .siteProfile, .knowledgeEntry, .rssArticle:
      return true
    }
  }

  private func permittedChatMessages(
    _ messages: [AIPublishingChatMessage], localEndpoint: Bool
  ) -> [AIPublishingChatMessage] {
    messages.map { message in
      var allowed = message
      allowed.contextReferences = message.contextReferences.filter {
        permitsChatReference($0, localEndpoint: localEndpoint)
      }
      return allowed
    }
  }

  func requirePermittedChatReferences(
    _ references: [AIContextReference], config: AIProviderConfig
  ) throws {
    guard references.allSatisfy({ permitsChatReference($0, localEndpoint: config.isLocalEndpoint) })
    else { throw PrivateRemoteAIError.privateDraftRequiresLocalModel }
  }

  func generalAIChatRequest(
    for conversation: AIConversation
  ) async throws -> AIChatRequest {
    let privacyService = AIOutboundPayloadPrivacyService()
    return await assembledGeneralAIChatRequest(
      for: conversation,
      privacyService: privacyService
    )
  }

  func assembledGeneralAIChatRequest(
    for conversation: AIConversation,
    privacyService: AIOutboundPayloadPrivacyService,
    knowledgeContextAssembly: AIKnowledgeContextAssembly = .derive,
    retry: AIGeneralChatRetryAttempt? = nil
  ) async -> AIChatRequest {
    let localEndpoint =
      conversation.connectionProfileID.flatMap {
        store.aiConnectionProfile(for: $0)?.config.isLocalEndpoint
      } == true
    var messages = permittedChatMessages(conversation.messages, localEndpoint: localEndpoint)
    retry?.removeReplacedMessage(from: &messages)
    let latestUserMessage = messages.last(where: { $0.role == .user })
    let explicitReferences = latestUserMessage?.contextReferences ?? []
    let explicitPrompt: String?
    let knowledgeContext: KnowledgeContextSnapshot?
    switch knowledgeContextAssembly {
    case .derive:
      let explicitSnapshot = await explicitGeneralAIChatContextPromptSnapshot(
        references: explicitReferences, query: latestUserMessage?.content,
        localEndpoint: localEndpoint)
      explicitPrompt = explicitSnapshot?.prompt
      let query = latestUserMessage?.content.trimmedForPublishing ?? ""
      let automaticContext: KnowledgeContextSnapshot?
      if query.isEmpty || conversation.knowledgePolicy == .off {
        automaticContext = nil
      } else {
        // General retrieval is driven by the user's question only. In
        // particular, no current draft, editor selection, repository or publish
        // status is read to enrich this query.
        automaticContext = await store.knowledgeContext(
          query: query,
          policy: conversation.knowledgePolicy
        )
      }
      knowledgeContext = mergedAIKnowledgeContext(
        automatic: automaticContext,
        explicitBindings: explicitSnapshot?.authorizationBindings ?? []
      )
    case .frozenKnowledge(let frozenContext):
      let explicitSnapshot = await explicitGeneralAIChatContextPromptSnapshot(
        references: explicitReferences, query: latestUserMessage?.content,
        localEndpoint: localEndpoint)
      explicitPrompt = explicitSnapshot?.prompt
      knowledgeContext = mergedAIKnowledgeContext(
        automatic: frozenContext,
        explicitBindings: explicitSnapshot?.authorizationBindings ?? []
      )
    case .frozen(let frozenContext, let frozenPrompt):
      explicitPrompt = frozenPrompt
      knowledgeContext = frozenContext
    }
    let envelope = AIContextAssembler.generalEnvelope(
      knowledgePolicy: conversation.knowledgePolicy,
      explicitContextReferences: explicitReferences,
      explicitContextPrompt: explicitPrompt.map { privacyService.sanitize($0).text },
      knowledgeContext: privacyService.sanitizedKnowledgeContext(knowledgeContext)
    )
    return AIChatRequest(
      messages: privacyService.sanitizedChatMessages(messages),
      context: envelope,
      modelGrade: conversation.modelGrade,
      reasoningLevel: conversation.reasoningLevel,
      selectedModel: conversation.selectedModel.nilIfEmpty
    )
  }

  func assembledAIChatRequest(
    for draft: ArticleDraft,
    conversationIdentity: AIChatConversationIdentity,
    privacyService: AIOutboundPayloadPrivacyService,
    knowledgeContextAssembly: AIKnowledgeContextAssembly = .derive,
    originatingWindowID: UUID? = nil
  ) async -> AIPublishingChatRequest {
    let session =
      aiChatSessionState(for: conversationIdentity)
      ?? AIPublishingChatSessionState()
    let artifacts = await store.aiPublishingRequestArtifacts(for: draft)
    let localEndpoint = store.aiProviderConfig(for: artifacts.profile).isLocalEndpoint
    let messages = permittedChatMessages(session.messages, localEndpoint: localEndpoint)
    let focusedParagraph = session.focusedParagraphID.flatMap { focusedID in
      AIPublishingChatDraftParagraphParser.extract(from: artifacts.draft.bodyMarkdown).first {
        $0.id == focusedID
      }
    }
    let editorSelection =
      validatedEditorSelection(for: artifacts.draft, windowID: originatingWindowID)
    let latestQuestion = messages.last(where: { $0.role == .user })?.content
    let explicitContextReferences =
      messages.last(where: { $0.role == .user })?.contextReferences ?? []
    let explicitContextPrompt: String?
    let knowledgeContext: KnowledgeContextSnapshot?
    switch knowledgeContextAssembly {
    case .derive:
      let explicitSnapshot = await explicitAIChatContextPromptSnapshot(
        references: explicitContextReferences, draft: artifacts.draft, query: latestQuestion,
        localEndpoint: localEndpoint)
      explicitContextPrompt = explicitSnapshot?.prompt
      let skipAutoKnowledge =
        session.contextMode == .site
        && AIPublishingAssistantService.isProtectedChatEdit(latestUserText: latestQuestion ?? "")
      let automaticContext: KnowledgeContextSnapshot? =
        skipAutoKnowledge
        ? nil
        : await store.knowledgeContext(
          query: knowledgeQuery(
            draft: artifacts.draft,
            selectedText: editorSelection?.selectedText ?? focusedParagraph?.text,
            instruction: latestQuestion),
          policy: session.knowledgePolicy)
      knowledgeContext = mergedAIKnowledgeContext(
        automatic: automaticContext,
        explicitBindings: explicitSnapshot?.authorizationBindings ?? [])
    case .frozenKnowledge(let frozenContext):
      let explicitSnapshot = await explicitAIChatContextPromptSnapshot(
        references: explicitContextReferences, draft: artifacts.draft, query: latestQuestion,
        localEndpoint: localEndpoint)
      explicitContextPrompt = explicitSnapshot?.prompt
      knowledgeContext = mergedAIKnowledgeContext(
        automatic: frozenContext,
        explicitBindings: explicitSnapshot?.authorizationBindings ?? [])
    case .frozen(let frozenContext, let frozenPrompt):
      explicitContextPrompt = frozenPrompt
      knowledgeContext = frozenContext
    }
    return privacyService.makeRedactedChatRequest(
      draft: artifacts.draft,
      profile: artifacts.profile,
      messages: messages,
      contextMode: session.contextMode,
      knowledgePolicy: session.knowledgePolicy,
      knowledgeContext: knowledgeContext,
      modelGrade: session.modelGrade,
      reasoningLevel: session.reasoningLevel,
      selectedModel: session.selectedModel.nilIfEmpty,
      preflightIssues: artifacts.preflightIssues,
      publishPackage: artifacts.publishPackage,
      remoteReviewDraft: artifacts.remoteReviewDraft,
      workflowContext: artifacts.workflowContext,
      focusedParagraph: focusedParagraph,
      editorSelection: editorSelection,
      explicitContextReferences: explicitContextReferences,
      explicitContextPrompt: explicitContextPrompt,
      relatedSuggestions: store.relatedArticleSuggestions(for: artifacts.draft),
      automationDraftVersions: Dictionary(
        uniqueKeysWithValues: store.drafts.map { ($0.id, $0.updatedAt) })
    )
  }
}
