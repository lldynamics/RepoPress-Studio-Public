import Foundation
import PublishingAICore
import PublishingCoreSupport

public enum AIChatContextSegmentKind: String, Codable, Hashable, Sendable {
  case implicitArticle
  case editorSelection
  case focusedParagraph
  case explicitReference
  case automaticKnowledge
  case conversationHistory
  case currentInput

  public var systemImage: String {
    switch self {
    case .implicitArticle:
      return "doc.text"
    case .editorSelection:
      return "selection.pin.in.out"
    case .focusedParagraph:
      return "text.quote"
    case .explicitReference:
      return "at"
    case .automaticKnowledge:
      return "books.vertical"
    case .conversationHistory:
      return "bubble.left.and.bubble.right"
    case .currentInput:
      return "square.and.pencil"
    }
  }
}

public struct AIChatInjectedContextSegment: Identifiable, Hashable, Sendable {
  public let id: String
  public let kind: AIChatContextSegmentKind
  public let title: String
  public let sourceCharacterCount: Int
  public let injectedCharacterCount: Int
  public let estimatedTokens: Int
  public let isTruncated: Bool
  public let truncationNote: String?
  public let previewSnippet: String

  public init(
    id: String,
    kind: AIChatContextSegmentKind,
    title: String,
    sourceCharacterCount: Int,
    injectedCharacterCount: Int,
    estimatedTokens: Int,
    isTruncated: Bool,
    truncationNote: String? = nil,
    previewSnippet: String
  ) {
    self.id = id
    self.kind = kind
    self.title = title
    self.sourceCharacterCount = max(0, sourceCharacterCount)
    self.injectedCharacterCount = max(0, injectedCharacterCount)
    self.estimatedTokens = max(0, estimatedTokens)
    self.isTruncated = isTruncated
    self.truncationNote = truncationNote
    self.previewSnippet = previewSnippet
  }
}

public struct AIChatContextBudgetEstimate: Equatable, Sendable {
  public let modelName: String
  public let estimatedPromptTokens: Int
  public let promptTokenLimit: Int
  public let contextWindow: Int
  public let outputTokenReserve: Int
  public let usageFraction: Double
  public let isTruncated: Bool
  public let truncationBadges: [String]
  public let activeSourceCount: Int

  public init(
    modelName: String,
    estimatedPromptTokens: Int,
    promptTokenLimit: Int,
    contextWindow: Int,
    outputTokenReserve: Int,
    usageFraction: Double,
    isTruncated: Bool,
    truncationBadges: [String],
    activeSourceCount: Int
  ) {
    self.modelName = modelName
    self.estimatedPromptTokens = max(0, estimatedPromptTokens)
    self.promptTokenLimit = max(1, promptTokenLimit)
    self.contextWindow = max(1, contextWindow)
    self.outputTokenReserve = max(0, outputTokenReserve)
    self.usageFraction = min(1, max(0, usageFraction))
    self.isTruncated = isTruncated
    self.truncationBadges = truncationBadges
    self.activeSourceCount = max(0, activeSourceCount)
  }

  public var formattedUsageText: String {
    let used = AIChatRequestTokenBudget.formatTokenCount(estimatedPromptTokens)
    let limit = AIChatRequestTokenBudget.formatTokenCount(promptTokenLimit)
    return "\(used) / \(limit)"
  }
}

public struct AIChatContextInjectionPreview: Equatable, Sendable {
  public let estimate: AIChatContextBudgetEstimate
  public let segments: [AIChatInjectedContextSegment]

  public init(
    estimate: AIChatContextBudgetEstimate,
    segments: [AIChatInjectedContextSegment]
  ) {
    self.estimate = estimate
    self.segments = segments
  }
}

public struct AIChatContextInspectionParameters: Sendable {
  public var mode: AIPublishingChatContextMode
  public var draft: ArticleDraft?
  public var conversationID: UUID?
  public var connectionProfileID: UUID?
  public var providerConfig: AIProviderConfig
  public var activeModel: String?
  public var selectedReferences: [AIContextReference]
  public var knowledgePolicy: KnowledgeRetrievalPolicy
  public var composerText: String
  public var selectedImageCount: Int
  public var windowID: UUID?

  public init(
    mode: AIPublishingChatContextMode,
    draft: ArticleDraft?,
    conversationID: UUID? = nil,
    connectionProfileID: UUID? = nil,
    providerConfig: AIProviderConfig,
    activeModel: String? = nil,
    selectedReferences: [AIContextReference] = [],
    knowledgePolicy: KnowledgeRetrievalPolicy = .automatic,
    composerText: String = "",
    selectedImageCount: Int = 0,
    windowID: UUID? = nil
  ) {
    self.mode = mode
    self.draft = draft
    self.conversationID = conversationID
    self.connectionProfileID = connectionProfileID
    self.providerConfig = providerConfig
    self.activeModel = activeModel
    self.selectedReferences = selectedReferences
    self.knowledgePolicy = knowledgePolicy
    self.composerText = composerText
    self.selectedImageCount = max(0, selectedImageCount)
    self.windowID = windowID
  }
}

extension WorkbenchAIStore {
  private static let implicitSelectionCharacterCap = 4_000
  private static let implicitFocusedParagraphCap = 2_000
  private static let historySlidingWindowLimit = 12
  private static let chatBodyPromptShare = 0.6

  public func estimateAIChatContextBudget(
    _ parameters: AIChatContextInspectionParameters
  ) -> AIChatContextBudgetEstimate {
    let resolvedConfig = resolvedInspectionConfig(for: parameters)
    let siteID = parameters.mode == .site ? parameters.draft?.siteProfileID : nil
    let modelBudget = modelBudgetForPreview(
      connectionID: parameters.connectionProfileID,
      siteID: siteID,
      config: resolvedConfig
    )
    let requestBudget = aiPublishingAssistantService.client.requestTokenBudget(
      for: resolvedConfig,
      modelBudget: modelBudget
    )
    let promptBudget = AIPublishingPromptBudget(
      client: aiPublishingAssistantService.client,
      config: resolvedConfig,
      purpose: .interactiveChat,
      modelBudget: modelBudget
    )
    let outputReserve = max(
      0,
      requestBudget.contextWindow - requestBudget.safetyMargin - promptBudget.promptTokenLimit
    )

    var totalTokens = 220
    var badges: [String] = []
    var sourceCount = 0

    let explicitAssessment = assessExplicitReferencesSync(
      parameters.selectedReferences,
      promptBudget: promptBudget
    )
    totalTokens += explicitAssessment.estimatedTokens
    sourceCount += explicitAssessment.count
    badges.append(contentsOf: explicitAssessment.badges)

    let conversationMessages = resolvedInspectionMessages(for: parameters)
    if !conversationMessages.isEmpty {
      sourceCount += 1
      if conversationMessages.count > Self.historySlidingWindowLimit {
        badges.append(CoreL10n.text("历史滑窗"))
      }
      for turn in conversationMessages.suffix(Self.historySlidingWindowLimit) {
        totalTokens += 8 + promptBudget.tokenCount(turn.content)
      }
    }

    let trimmedComposer = parameters.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    let inputTokens =
      (trimmedComposer.isEmpty ? 0 : 8 + promptBudget.tokenCount(trimmedComposer))
      + (parameters.selectedImageCount * 512)
    if !trimmedComposer.isEmpty || parameters.selectedImageCount > 0 {
      sourceCount += 1
      totalTokens += inputTokens
    }

    if parameters.mode == .site, let draft = parameters.draft {
      sourceCount += 1
      let metadataHeader = "\(draft.title)\n\(draft.summary)\n\(draft.tags.joined(separator: "、"))"
      totalTokens += 160 + promptBudget.tokenCount(metadataHeader)

      if let selection = validatedEditorSelection(for: draft, windowID: parameters.windowID) {
        sourceCount += 1
        let clipped = String(selection.selectedText.prefix(Self.implicitSelectionCharacterCap))
        totalTokens += promptBudget.tokenCount(clipped)
        if selection.selectedText.count > Self.implicitSelectionCharacterCap {
          badges.append(CoreL10n.text("选区截断"))
        }
      }

      if let paragraph = resolvedFocusedParagraph(
        for: draft, conversationID: parameters.conversationID)
      {
        sourceCount += 1
        let clipped = String(paragraph.text.prefix(Self.implicitFocusedParagraphCap))
        totalTokens += promptBudget.tokenCount(clipped)
        if paragraph.text.count > Self.implicitFocusedParagraphCap {
          badges.append(CoreL10n.text("聚焦段落截断"))
        }
      }

      let nonBodyRequiredTokens =
        240 + explicitAssessment.estimatedTokens + inputTokens
        + promptBudget.tokenCount(metadataHeader)
      let bodyAllowance = min(
        max(0, promptBudget.promptTokenLimit - nonBodyRequiredTokens),
        Int(Double(promptBudget.promptTokenLimit) * Self.chatBodyPromptShare)
      )
      let bodyTokens = promptBudget.tokenCount(draft.bodyMarkdown)
      if !draft.bodyMarkdown.isEmpty, bodyTokens > bodyAllowance {
        badges.append(CoreL10n.text("正文节选"))
        totalTokens += max(0, bodyAllowance)
      } else {
        totalTokens += bodyTokens
      }
    }

    if totalTokens > promptBudget.promptTokenLimit {
      badges.append(CoreL10n.text("窗口预算裁剪"))
      totalTokens = promptBudget.promptTokenLimit
    }

    let deduplicatedBadges = deduplicateBadges(badges)
    let fraction = Double(totalTokens) / Double(max(1, promptBudget.promptTokenLimit))
    return AIChatContextBudgetEstimate(
      modelName: resolvedConfig.normalizedModel,
      estimatedPromptTokens: totalTokens,
      promptTokenLimit: promptBudget.promptTokenLimit,
      contextWindow: requestBudget.contextWindow,
      outputTokenReserve: outputReserve,
      usageFraction: fraction,
      isTruncated: !deduplicatedBadges.isEmpty,
      truncationBadges: deduplicatedBadges,
      activeSourceCount: sourceCount
    )
  }

  public func previewAIChatInjectedContext(
    _ parameters: AIChatContextInspectionParameters
  ) async -> AIChatContextInjectionPreview {
    let resolvedConfig = resolvedInspectionConfig(for: parameters)
    let siteID = parameters.mode == .site ? parameters.draft?.siteProfileID : nil
    let modelBudget = modelBudgetForPreview(
      connectionID: parameters.connectionProfileID,
      siteID: siteID,
      config: resolvedConfig
    )
    let requestBudget = aiPublishingAssistantService.client.requestTokenBudget(
      for: resolvedConfig,
      modelBudget: modelBudget
    )
    let promptBudget = AIPublishingPromptBudget(
      client: aiPublishingAssistantService.client,
      config: resolvedConfig,
      purpose: .interactiveChat,
      modelBudget: modelBudget
    )
    let outputReserve = max(
      0,
      requestBudget.contextWindow - requestBudget.safetyMargin - promptBudget.promptTokenLimit
    )
    let privacy = AIOutboundPayloadPrivacyService()
    var segments: [AIChatInjectedContextSegment] = []
    var badges: [String] = []

    let explicitSegments = await buildExplicitReferenceSegments(
      parameters: parameters,
      promptBudget: promptBudget,
      privacy: privacy,
      badges: &badges
    )

    let automaticKnowledgeSegment = await buildAutomaticKnowledgeSegment(
      parameters: parameters,
      promptBudget: promptBudget,
      privacy: privacy
    )

    if parameters.mode == .site, let draft = parameters.draft {
      let sanitizedBody = privacy.sanitize(draft.bodyMarkdown).text
      let explicitTokens = explicitSegments.reduce(0) { $0 + $1.estimatedTokens }
      let knowledgeTokens = automaticKnowledgeSegment?.estimatedTokens ?? 0
      let trimmedInput = privacy.sanitize(
        parameters.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
      ).text
      let latestUserTokens = trimmedInput.isEmpty ? 0 : promptBudget.tokenCount(trimmedInput) + 16
      let headerSummary =
        "标题：\(privacy.sanitize(draft.title).text)\n摘要：\(privacy.sanitize(draft.summary).text.nilIfEmpty ?? "未设置")\n标签：\(draft.tags.map { privacy.sanitize($0).text }.joined(separator: "、"))"
      let requiredOverhead =
        260 + promptBudget.tokenCount(headerSummary) + explicitTokens + knowledgeTokens
        + latestUserTokens
      let availableBodyTokens = min(
        max(0, promptBudget.promptTokenLimit - requiredOverhead),
        Int(Double(promptBudget.promptTokenLimit) * Self.chatBodyPromptShare)
      )
      let window = AIArticleBodyWindowService(tokenizer: promptBudget.tokenizer).window(
        for: sanitizedBody,
        focus: .outline,
        maximumTokens: availableBodyTokens
      )
      let injectedBody =
        window.text.isEmpty && window.isTruncated ? "正文未全文发送。" : window.text
      let fullSnippet =
        injectedBody.isEmpty
        ? headerSummary
        : "\(headerSummary)\n\n当前文章正文：\n\(injectedBody)"
      if window.isTruncated {
        badges.append(CoreL10n.text("正文节选"))
      }
      segments.append(
        AIChatInjectedContextSegment(
          id: "implicit-article-\(draft.id.uuidString)",
          kind: .implicitArticle,
          title: CoreL10n.text("当前文章上下文"),
          sourceCharacterCount: headerSummary.count + sanitizedBody.count,
          injectedCharacterCount: fullSnippet.count,
          estimatedTokens: promptBudget.tokenCount(fullSnippet),
          isTruncated: window.isTruncated,
          truncationNote: window.isTruncated
            ? CoreL10n.format(
              "正文超过单轮 60%% 预算（上限约 %@ tokens），已按章节大纲与各节开头生成节选，省略处标为 […]",
              AIChatRequestTokenBudget.formatTokenCount(availableBodyTokens)
            )
            : nil,
          previewSnippet: fullSnippet
        )
      )

      if let selection = validatedEditorSelection(for: draft, windowID: parameters.windowID) {
        let sanitizedSelection = privacy.sanitize(selection.selectedText).text
        let clipped = String(sanitizedSelection.prefix(Self.implicitSelectionCharacterCap))
        let truncated = sanitizedSelection.count > Self.implicitSelectionCharacterCap
        if truncated { badges.append(CoreL10n.text("选区截断")) }
        segments.append(
          AIChatInjectedContextSegment(
            id: "implicit-editor-selection",
            kind: .editorSelection,
            title: CoreL10n.text("当前编辑器选区"),
            sourceCharacterCount: sanitizedSelection.count,
            injectedCharacterCount: clipped.count,
            estimatedTokens: promptBudget.tokenCount(clipped),
            isTruncated: truncated,
            truncationNote: truncated
              ? CoreL10n.text("编辑器选区最多自动附带前 4,000 字，超出部分已省略。")
              : nil,
            previewSnippet: clipped
          )
        )
      }

      if let paragraph = resolvedFocusedParagraph(
        for: draft, conversationID: parameters.conversationID)
      {
        let sanitizedParagraph = privacy.sanitize(paragraph.text).text
        let clipped = String(sanitizedParagraph.prefix(Self.implicitFocusedParagraphCap))
        let truncated = sanitizedParagraph.count > Self.implicitFocusedParagraphCap
        if truncated { badges.append(CoreL10n.text("聚焦段落截断")) }
        segments.append(
          AIChatInjectedContextSegment(
            id: "implicit-focused-paragraph",
            kind: .focusedParagraph,
            title: "\(CoreL10n.text("聚焦段落"))：\(privacy.sanitize(paragraph.title).text)",
            sourceCharacterCount: sanitizedParagraph.count,
            injectedCharacterCount: clipped.count,
            estimatedTokens: promptBudget.tokenCount(clipped),
            isTruncated: truncated,
            truncationNote: truncated
              ? CoreL10n.text("聚焦段落最多附带前 2,000 字，超出部分已省略。")
              : nil,
            previewSnippet: clipped
          )
        )
      }
    }

    segments.append(contentsOf: explicitSegments)
    if let automaticKnowledgeSegment {
      segments.append(automaticKnowledgeSegment)
    }

    let conversationMessages = resolvedInspectionMessages(for: parameters)
    if !conversationMessages.isEmpty {
      let retained = Array(conversationMessages.suffix(Self.historySlidingWindowLimit))
      let historyTruncated = retained.count < conversationMessages.count
      if historyTruncated {
        badges.append(CoreL10n.text("历史滑窗"))
      }
      let historySnippet = retained.map { turn in
        let roleName = turn.role.displayName
        let clean = privacy.sanitize(turn.content).text
        let previewLine =
          clean.count > 240 ? String(clean.prefix(240)) + "…" : clean
        return "[\(roleName)] \(previewLine)"
      }.joined(separator: "\n\n")
      let sourceChars = conversationMessages.reduce(0) { $0 + $1.content.count }
      let injectedChars = retained.reduce(0) { $0 + $1.content.count }
      let historyTokens = retained.reduce(0) { $0 + 8 + promptBudget.tokenCount($1.content) }
      segments.append(
        AIChatInjectedContextSegment(
          id: "conversation-history",
          kind: .conversationHistory,
          title: CoreL10n.format(
            "对话历史（保留最近 %lld / %lld 条）",
            Int64(retained.count),
            Int64(conversationMessages.count)
          ),
          sourceCharacterCount: sourceChars,
          injectedCharacterCount: injectedChars,
          estimatedTokens: historyTokens,
          isTruncated: historyTruncated,
          truncationNote: historyTruncated
            ? CoreL10n.format(
              "单次请求最多滑窗携带最近 %lld 条历史消息，更早的 %lld 条不会重复发送。",
              Int64(Self.historySlidingWindowLimit),
              Int64(conversationMessages.count - retained.count)
            )
            : nil,
          previewSnippet: historySnippet
        )
      )
    }

    let trimmedComposer = parameters.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedComposer.isEmpty || parameters.selectedImageCount > 0 {
      let cleanInput = privacy.sanitize(trimmedComposer).text
      let imageSuffix =
        parameters.selectedImageCount > 0
        ? "\n[附带 \(parameters.selectedImageCount) 张待发送图片]"
        : ""
      let snippet = (cleanInput + imageSuffix).trimmingCharacters(in: .whitespacesAndNewlines)
      let tokens =
        (cleanInput.isEmpty ? 0 : 8 + promptBudget.tokenCount(cleanInput))
        + (parameters.selectedImageCount * 512)
      segments.append(
        AIChatInjectedContextSegment(
          id: "current-composer-input",
          kind: .currentInput,
          title: CoreL10n.text("本次待发送输入"),
          sourceCharacterCount: cleanInput.count,
          injectedCharacterCount: cleanInput.count,
          estimatedTokens: tokens,
          isTruncated: false,
          previewSnippet: snippet
        )
      )
    }

    let rawSegmentTokens = 220 + segments.reduce(0) { $0 + $1.estimatedTokens }
    var totalTokens = rawSegmentTokens
    if totalTokens > promptBudget.promptTokenLimit {
      badges.append(CoreL10n.text("窗口预算裁剪"))
      totalTokens = promptBudget.promptTokenLimit
    }
    let deduplicatedBadges = deduplicateBadges(badges)
    let estimate = AIChatContextBudgetEstimate(
      modelName: resolvedConfig.normalizedModel,
      estimatedPromptTokens: totalTokens,
      promptTokenLimit: promptBudget.promptTokenLimit,
      contextWindow: requestBudget.contextWindow,
      outputTokenReserve: outputReserve,
      usageFraction: Double(totalTokens) / Double(max(1, promptBudget.promptTokenLimit)),
      isTruncated: !deduplicatedBadges.isEmpty || segments.contains(where: \.isTruncated),
      truncationBadges: deduplicatedBadges,
      activeSourceCount: segments.count
    )
    return AIChatContextInjectionPreview(estimate: estimate, segments: segments)
  }
}
