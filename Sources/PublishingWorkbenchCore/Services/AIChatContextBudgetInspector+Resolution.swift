import Foundation
import PublishingAICore
import PublishingCoreSupport

extension WorkbenchAIStore {
  static let explicitTotalCap = 48_000
  static let explicitArticleCap = 24_000
  static let explicitKnowledgeCap = 16_000
  static let explicitRSSCap = RSSAIContextBridgeService.maximumExplicitArticleBodyCharacters

  struct SyncExplicitAssessment {
    let count: Int
    let estimatedTokens: Int
    let badges: [String]
  }

  func resolvedInspectionConfig(for parameters: AIChatContextInspectionParameters)
    -> AIProviderConfig
  {
    var config = parameters.providerConfig
    if let activeModel = parameters.activeModel?.trimmingCharacters(in: .whitespacesAndNewlines)
      .nilIfEmpty
    {
      config.model = activeModel
    }
    return config
  }

  func resolvedInspectionMessages(
    for parameters: AIChatContextInspectionParameters
  ) -> [AIPublishingChatMessage] {
    if parameters.mode == .general {
      if let conversationID = parameters.conversationID,
        let conversation = aiConversations.first(where: {
          $0.id == conversationID && $0.scope == .general && !$0.isArchived
        })
      {
        return conversation.messages
      }
      return parameters.conversationID == nil ? activeGeneralAIChatConversation?.messages ?? [] : []
    }
    guard let draft = parameters.draft else { return [] }
    if let conversationID = parameters.conversationID ?? activeAIChatConversationID(for: draft.id),
      let conversation = aiChatConversations(for: draft.id).first(where: { $0.id == conversationID }
      )
    {
      return conversation.messages
    }
    return parameters.conversationID == nil && aiChatDraftID == draft.id ? aiChatMessages : []
  }

  func validatedEditorSelection(
    for draft: ArticleDraft,
    windowID: UUID?
  ) -> ActiveEditorSelection? {
    guard let selection = store.activeEditorSelection,
      selection.draftID == draft.id,
      selection.windowID == windowID,
      selection.validatedRange(in: draft) != nil
    else {
      return nil
    }
    return selection
  }

  func resolvedFocusedParagraph(
    for draft: ArticleDraft, conversationID: UUID? = nil
  ) -> AIPublishingChatDraftParagraph? {
    let focusedID: String?
    if let conversationID {
      focusedID =
        aiChatConversations(for: draft.id)
        .first(where: { $0.id == conversationID })?.sessionState.focusedParagraphID
    } else if aiChatDraftID == draft.id {
      focusedID = aiChatFocusedParagraphID
    } else {
      focusedID = activeAIChatConversation(for: draft.id)?.sessionState.focusedParagraphID
    }
    guard let focusedID else { return nil }
    return AIPublishingChatDraftParagraphParser.extract(from: draft.bodyMarkdown).first {
      $0.id == focusedID
    }
  }

  func assessExplicitReferencesSync(
    _ references: [AIContextReference],
    promptBudget: AIPublishingPromptBudget
  ) -> SyncExplicitAssessment {
    guard !references.isEmpty else {
      return SyncExplicitAssessment(count: 0, estimatedTokens: 0, badges: [])
    }
    var remaining = Self.explicitTotalCap
    var totalChars = 0
    var badges: [String] = []

    for reference in references.prefix(8) {
      let rawCount = max(0, reference.characterCount)
      let itemCap: Int
      let badgeLabel: String?
      switch reference.kind {
      case .currentArticle, .specifiedArticle:
        itemCap = Self.explicitArticleCap
        badgeLabel = rawCount > itemCap ? CoreL10n.text("@文章截断") : nil
      case .knowledgeEntry:
        itemCap = Self.explicitKnowledgeCap
        badgeLabel = rawCount > itemCap ? CoreL10n.text("@资料截断") : nil
      case .rssArticle:
        itemCap = Self.explicitRSSCap
        badgeLabel = rawCount > itemCap ? CoreL10n.text("@RSS截断") : nil
      case .currentSelection, .siteProfile, .publishCheck:
        itemCap = Self.explicitTotalCap
        badgeLabel = nil
      }
      if let badgeLabel {
        badges.append(badgeLabel)
      }
      let itemBounded = min(rawCount, itemCap)
      if itemBounded > remaining {
        badges.append(CoreL10n.text("@引用总上限截断"))
      }
      let admitted = min(remaining, itemBounded)
      totalChars += admitted + 48
      remaining = max(0, remaining - admitted)
    }

    let estimatedTokens =
      totalChars == 0
      ? 0
      : max(
        24,
        promptBudget.tokenCount(String(repeating: "字", count: min(totalChars, 64)))
          * max(1, totalChars / 64))
    return SyncExplicitAssessment(
      count: min(8, references.count),
      estimatedTokens: estimatedTokens,
      badges: badges
    )
  }

  func buildExplicitReferenceSegments(
    parameters: AIChatContextInspectionParameters,
    promptBudget: AIPublishingPromptBudget,
    privacy: AIOutboundPayloadPrivacyService,
    badges: inout [String]
  ) async -> [AIChatInjectedContextSegment] {
    let approved: [AIContextReference]
    if parameters.mode == .general {
      approved = approvedGeneralAIChatContextReferences(parameters.selectedReferences)
    } else if let draft = parameters.draft {
      approved = approvedAIChatContextReferences(parameters.selectedReferences, for: draft)
    } else {
      approved = []
    }
    guard !approved.isEmpty else { return [] }

    var remaining = Self.explicitTotalCap
    var segments: [AIChatInjectedContextSegment] = []

    for reference in approved {
      let resolved = await resolveSingleExplicitReference(
        reference,
        parameters: parameters,
        privacy: privacy
      )
      guard let resolved else { continue }
      let sanitizedSection = privacy.sanitize(resolved.formattedSection).text
      let bounded = String(sanitizedSection.prefix(max(0, remaining)))
      let hitTotalCap = bounded.count < sanitizedSection.count
      remaining = max(0, remaining - bounded.count)

      let isTruncated = resolved.hitItemCap || hitTotalCap
      var reasonParts: [String] = []
      if let itemReason = resolved.itemCapNote {
        reasonParts.append(itemReason)
        badges.append(resolved.badgeLabel)
      }
      if hitTotalCap {
        reasonParts.append(CoreL10n.text("已达 @ 引用总上限 48,000 字，超出部分未注入。"))
        badges.append(CoreL10n.text("@引用总上限截断"))
      }

      segments.append(
        AIChatInjectedContextSegment(
          id: "explicit-\(reference.id.uuidString)",
          kind: .explicitReference,
          title: resolved.title,
          sourceCharacterCount: resolved.rawCharacterCount,
          injectedCharacterCount: bounded.count,
          estimatedTokens: bounded.isEmpty ? 0 : promptBudget.tokenCount(bounded),
          isTruncated: isTruncated,
          truncationNote: reasonParts.isEmpty ? nil : reasonParts.joined(separator: " "),
          previewSnippet: bounded.nilIfEmpty ?? CoreL10n.text("（超出 48,000 字总预算，本项未注入）")
        )
      )
    }

    return segments
  }

  private struct ResolvedExplicitItem {
    let title: String
    let rawCharacterCount: Int
    let formattedSection: String
    let hitItemCap: Bool
    let itemCapNote: String?
    let badgeLabel: String
  }

  private func resolveSingleExplicitReference(
    _ reference: AIContextReference,
    parameters: AIChatContextInspectionParameters,
    privacy: AIOutboundPayloadPrivacyService
  ) async -> ResolvedExplicitItem? {
    let titlePrefix = "@ \(reference.kind.displayName)"
    let displayTitle =
      reference.displayName.isEmpty ? titlePrefix : "\(titlePrefix)：\(reference.displayName)"

    switch reference.kind {
    case .currentSelection:
      guard
        let draftID = reference.resourceID.flatMap(UUID.init(uuidString:)),
        let draft = (parameters.draft?.id == draftID ? parameters.draft : nil)
          ?? store.visibleDrafts.first(where: { $0.id == draftID }),
        let range = reference.sourceRange?.nsRange
      else { return nil }
      let body = draft.bodyMarkdown as NSString
      guard range.location >= 0, range.length >= 0,
        range.location <= body.length,
        range.length <= body.length - range.location
      else { return nil }
      let rawText = body.substring(with: range)
      return ResolvedExplicitItem(
        title: displayTitle,
        rawCharacterCount: rawText.count,
        formattedSection: "<explicit_current_selection>\n\(rawText)\n</explicit_current_selection>",
        hitItemCap: false,
        itemCapNote: nil,
        badgeLabel: ""
      )

    case .currentArticle, .specifiedArticle:
      guard
        let draftID = reference.resourceID.flatMap(UUID.init(uuidString:)),
        let article = (parameters.draft?.id == draftID ? parameters.draft : nil)
          ?? store.visibleDrafts.first(where: { $0.id == draftID })
      else { return nil }
      let tag =
        reference.kind == .currentArticle
        ? "explicit_current_article" : "explicit_specified_article"
      let hitCap = article.bodyMarkdown.count > Self.explicitArticleCap
      return ResolvedExplicitItem(
        title: displayTitle,
        rawCharacterCount: article.bodyMarkdown.count,
        formattedSection: articleContext(article, tag: tag),
        hitItemCap: hitCap,
        itemCapNote: hitCap ? CoreL10n.text("单篇引用文章正文上限 24,000 字，超出部分已截断。") : nil,
        badgeLabel: CoreL10n.text("@文章截断")
      )

    case .siteProfile:
      guard
        let profileID = reference.resourceID.flatMap(UUID.init(uuidString:)),
        let profile = store.profiles.first(where: { $0.id == profileID })
      else { return nil }
      let raw = siteProfileContext(profile)
      return ResolvedExplicitItem(
        title: displayTitle,
        rawCharacterCount: raw.count,
        formattedSection: "<explicit_site_profile>\n\(raw)\n</explicit_site_profile>",
        hitItemCap: false,
        itemCapNote: nil,
        badgeLabel: ""
      )

    case .knowledgeEntry:
      guard
        let documentID = reference.resourceID.flatMap(UUID.init(uuidString:)),
        let document = store.knowledgeDocuments.first(where: { $0.id == documentID }),
        let snapshot = await store.explicitKnowledgeContextSnapshot(documentID: documentID)
      else { return nil }
      let hitCap = snapshot.text.count > Self.explicitKnowledgeCap
      let source =
        document.sourceURL?.absoluteString.nilIfEmpty ?? document.sourceName.nilIfEmpty ?? "本地资料库"
      let section = """
        <explicit_knowledge_entry title="\(privacy.sanitize(document.title).text)">
        来源：\(privacy.sanitize(source).text)
        \(String(snapshot.text.prefix(Self.explicitKnowledgeCap)))
        </explicit_knowledge_entry>
        """
      return ResolvedExplicitItem(
        title: displayTitle,
        rawCharacterCount: snapshot.text.count,
        formattedSection: section,
        hitItemCap: hitCap,
        itemCapNote: hitCap ? CoreL10n.text("单条资料库引用上限 16,000 字，超出部分已截断。") : nil,
        badgeLabel: CoreL10n.text("@资料截断")
      )

    case .publishCheck:
      guard
        let draftID = reference.resourceID.flatMap(UUID.init(uuidString:)),
        let article = (parameters.draft?.id == draftID ? parameters.draft : nil)
          ?? store.visibleDrafts.first(where: { $0.id == draftID })
      else { return nil }
      let issues = store.preflightIssues(for: article)
      let hitCap = issues.count > 40
      let raw = publishCheckContext(issues)
      return ResolvedExplicitItem(
        title: displayTitle,
        rawCharacterCount: raw.count,
        formattedSection: "<explicit_publish_check>\n\(raw)\n</explicit_publish_check>",
        hitItemCap: hitCap,
        itemCapNote: hitCap ? CoreL10n.text("发布检查最多附带前 40 项问题。") : nil,
        badgeLabel: CoreL10n.text("@检查截断")
      )

    case .rssArticle:
      guard let articleID = reference.resourceID?.nilIfEmpty,
        let rssFileURL = store.rssReaderFileURL,
        let section = await RSSAIContextBridgeService.loadExplicitArticleSnapshot(
          fileURL: rssFileURL,
          articleID: articleID
        )
      else { return nil }
      let hitCap = reference.characterCount > Self.explicitRSSCap
      return ResolvedExplicitItem(
        title: displayTitle,
        rawCharacterCount: max(reference.characterCount, section.count),
        formattedSection: section,
        hitItemCap: hitCap,
        itemCapNote: hitCap ? CoreL10n.text("RSS 文章正文最多提取前 12,000 字与 12 条批注。") : nil,
        badgeLabel: CoreL10n.text("@RSS截断")
      )
    }
  }

  func buildAutomaticKnowledgeSegment(
    parameters: AIChatContextInspectionParameters,
    promptBudget: AIPublishingPromptBudget,
    privacy: AIOutboundPayloadPrivacyService
  ) async -> AIChatInjectedContextSegment? {
    guard parameters.knowledgePolicy != .off else { return nil }
    let trimmedInput = parameters.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    let query: String
    if parameters.mode == .general {
      guard !trimmedInput.isEmpty else { return nil }
      query = trimmedInput
    } else if let draft = parameters.draft {
      let selectionText =
        validatedEditorSelection(for: draft, windowID: parameters.windowID)?.selectedText
        ?? resolvedFocusedParagraph(for: draft, conversationID: parameters.conversationID)?.text
      query = knowledgeQuery(
        draft: draft,
        selectedText: selectionText,
        instruction: trimmedInput.nilIfEmpty
      )
    } else {
      return nil
    }
    guard !query.isEmpty,
      let snapshot = await store.knowledgeContext(query: query, policy: parameters.knowledgePolicy),
      let sanitized = privacy.sanitizedKnowledgeContext(snapshot),
      !sanitized.citations.isEmpty
    else {
      return nil
    }
    let promptText = sanitized.promptText
    return AIChatInjectedContextSegment(
      id: "automatic-knowledge",
      kind: .automaticKnowledge,
      title: CoreL10n.format(
        "资料库检索片段（%lld 条）",
        Int64(sanitized.citations.count)
      ),
      sourceCharacterCount: promptText.count,
      injectedCharacterCount: promptText.count,
      estimatedTokens: promptBudget.tokenCount(promptText),
      isTruncated: false,
      previewSnippet: promptText
    )
  }

  func deduplicateBadges(_ badges: [String]) -> [String] {
    var seen = Set<String>()
    return badges.filter { !$0.isEmpty && seen.insert($0).inserted }
  }
}

extension WorkbenchAIFeatureFacade {
  public func estimateChatContextBudget(
    _ parameters: AIChatContextInspectionParameters
  ) -> AIChatContextBudgetEstimate {
    store.aiStore.estimateAIChatContextBudget(parameters)
  }

  public func previewChatInjectedContext(
    _ parameters: AIChatContextInspectionParameters
  ) async -> AIChatContextInjectionPreview {
    await store.aiStore.previewAIChatInjectedContext(parameters)
  }
}
