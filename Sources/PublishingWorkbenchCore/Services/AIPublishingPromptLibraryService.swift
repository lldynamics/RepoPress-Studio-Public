import Foundation

public enum AIPublishingPromptLibraryScope: String, CaseIterable, Identifiable, Sendable {
  case all
  case writing
  case editing
  case publishing
  case distribution
  case maintenance

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .all:
      return "全部"
    case .writing:
      return AIPublishingQuickPromptGroup.writing.displayName
    case .editing:
      return AIPublishingQuickPromptGroup.editing.displayName
    case .publishing:
      return AIPublishingQuickPromptGroup.publishing.displayName
    case .distribution:
      return AIPublishingQuickPromptGroup.distribution.displayName
    case .maintenance:
      return AIPublishingQuickPromptGroup.maintenance.displayName
    }
  }

  public var systemImage: String {
    switch self {
    case .all:
      return "sparkles"
    case .writing:
      return AIPublishingQuickPromptGroup.writing.systemImage
    case .editing:
      return AIPublishingQuickPromptGroup.editing.systemImage
    case .publishing:
      return AIPublishingQuickPromptGroup.publishing.systemImage
    case .distribution:
      return AIPublishingQuickPromptGroup.distribution.systemImage
    case .maintenance:
      return AIPublishingQuickPromptGroup.maintenance.systemImage
    }
  }

  func contains(_ group: AIPublishingQuickPromptGroup) -> Bool {
    switch self {
    case .all:
      return true
    case .writing:
      return group == .writing
    case .editing:
      return group == .editing
    case .publishing:
      return group == .publishing
    case .distribution:
      return group == .distribution
    case .maintenance:
      return group == .maintenance
    }
  }
}

public struct AIPublishingPromptLibrarySnapshot: Equatable, Sendable {
  public var selectedScope: AIPublishingPromptLibraryScope
  public var searchText: String
  public var recommendation: AIPublishingActionRecommendation?
  public var recommendedWorkflowGuides: [AIPublishingWorkflowGuide]
  public var workflowGuides: [AIPublishingWorkflowGuide]
  public var promptSections: [AIPublishingQuickPromptSection]
  public var spotlightActionSections: [AIPublishingEditorActionSection]
  public var editorActionSections: [AIPublishingEditorActionSection]

  public var hasVisibleContent: Bool {
    recommendation != nil
      || !recommendedWorkflowGuides.isEmpty
      || !workflowGuides.isEmpty
      || !promptSections.allSatisfy(\.prompts.isEmpty)
      || !spotlightActionSections.allSatisfy(\.actions.isEmpty)
      || !editorActionSections.allSatisfy(\.actions.isEmpty)
  }
}

public struct AIPublishingActionRecommendation: Equatable, Sendable {
  public var title: String
  public var description: String
  public var actions: [AIPublishingActionKind]

  public init(
    title: String,
    description: String,
    actions: [AIPublishingActionKind]
  ) {
    self.title = title
    self.description = description
    self.actions = actions
  }

  public var preferredScope: AIPublishingPromptLibraryScope {
    let groups = Set(actions.map(\.promptLibraryGroup))
    guard groups.count == 1, let group = groups.first else {
      return .all
    }
    return group.promptLibraryScope
  }
}

public struct AIPublishingEditorActionSection: Equatable, Identifiable, Sendable {
  public var group: AIPublishingQuickPromptGroup
  public var actions: [AIPublishingActionKind]

  public var id: AIPublishingQuickPromptGroup.ID {
    group.id
  }

  public init(
    group: AIPublishingQuickPromptGroup,
    actions: [AIPublishingActionKind]
  ) {
    self.group = group
    self.actions = actions
  }
}

public struct AIPublishingActionMenuItem: Equatable, Identifiable, Sendable {
  public var kind: AIPublishingActionKind
  public var systemImage: String

  public var id: AIPublishingActionKind.ID {
    kind.id
  }

  public init(kind: AIPublishingActionKind, systemImage: String) {
    self.kind = kind
    self.systemImage = systemImage
  }
}

public enum AIPublishingPromptLibraryService {
  public static func snapshot(
    selectedScope: AIPublishingPromptLibraryScope = .all,
    searchText: String = "",
    recommendation: AIPublishingActionRecommendation? = nil
  ) -> AIPublishingPromptLibrarySnapshot {
    let query = searchText.trimmedForPublishing
    let visibleRecommendation = visibleRecommendation(
      recommendation,
      selectedScope: selectedScope,
      query: query
    )
    let recommendedWorkflowGuides = recommendedWorkflowGuides(
      selectedScope: selectedScope,
      query: query,
      recommendation: recommendation
    )
    let recommendedActionSet = Set(visibleRecommendation?.actions ?? [])
    let guides = AIPublishingWorkflowGuide.featuredGuides.filter {
      selectedScope.matches($0)
        && matchesWorkflowGuide($0, query: query)
        && !recommendedWorkflowGuides.contains($0)
    }
    let sections: [AIPublishingQuickPromptSection] = AIPublishingQuickPrompt.capabilitySections
      .compactMap { section in
        guard selectedScope.contains(section.group) else {
          return nil
        }
        let prompts = section.prompts.filter { matchesPrompt($0, query: query) }
        guard !prompts.isEmpty else {
          return nil
        }
        return AIPublishingQuickPromptSection(group: section.group, prompts: prompts)
      }
    let spotlightActionSections = spotlightActionSections(
      selectedScope: selectedScope,
      query: query,
      excludedActions: recommendedActionSet
    )
    let spotlightActionSet = Set(spotlightActionSections.flatMap(\.actions))
    let editorActionSections: [AIPublishingEditorActionSection] = AIPublishingQuickPromptGroup
      .allCases.compactMap { group in
        guard selectedScope.contains(group) else {
          return nil
        }
        let actions = AIPublishingActionKind.promptLibraryActions.filter { action in
          action.promptLibraryGroup == group
            && (!query.isEmpty || !action.isCompactMenuVariant)
            && matchesEditorAction(action, query: query)
            && !recommendedActionSet.contains(action)
            && !spotlightActionSet.contains(action)
        }
        guard !actions.isEmpty else {
          return nil
        }
        return AIPublishingEditorActionSection(group: group, actions: actions)
      }

    return AIPublishingPromptLibrarySnapshot(
      selectedScope: selectedScope,
      searchText: query,
      recommendation: visibleRecommendation,
      recommendedWorkflowGuides: recommendedWorkflowGuides,
      workflowGuides: guides,
      promptSections: sections,
      spotlightActionSections: spotlightActionSections,
      editorActionSections: editorActionSections
    )
  }

  public static func snapshot(
    selectedScope: AIPublishingPromptLibraryScope = .all,
    searchText: String = "",
    selectedText: String? = nil,
    draft: ArticleDraft
  ) -> AIPublishingPromptLibrarySnapshot {
    snapshot(
      selectedScope: selectedScope,
      searchText: searchText,
      recommendation: AIPublishingActionRecommendationService.recommendation(
        selectedText: selectedText,
        draft: draft
      )
    )
  }

  private static func visibleRecommendation(
    _ recommendation: AIPublishingActionRecommendation?,
    selectedScope: AIPublishingPromptLibraryScope,
    query: String
  ) -> AIPublishingActionRecommendation? {
    guard query.isEmpty, var recommendation else {
      return nil
    }
    recommendation.actions = recommendation.actions.filter(selectedScope.contains)
    return recommendation.actions.isEmpty ? nil : recommendation
  }

  private static func recommendedWorkflowGuides(
    selectedScope: AIPublishingPromptLibraryScope,
    query: String,
    recommendation: AIPublishingActionRecommendation?
  ) -> [AIPublishingWorkflowGuide] {
    guard query.isEmpty else {
      return []
    }

    let targetScope =
      selectedScope == .all
      ? (recommendation?.preferredScope ?? .all)
      : selectedScope

    return recommendedWorkflowGuideIDs(for: targetScope).compactMap { guideID in
      let guide = AIPublishingWorkflowGuide.featuredGuides.first { $0.id == guideID }
      guard let guide, selectedScope == .all || selectedScope.matches(guide) else {
        return nil
      }
      return guide
    }
  }

  private static func recommendedWorkflowGuideIDs(
    for scope: AIPublishingPromptLibraryScope
  ) -> [AIPublishingWorkflowGuide.ID] {
    switch scope {
    case .editing:
      return ["selection-rewrite", "selection-to-structure", "bilingual-release-kit"]
    case .publishing:
      return ["front-matter-pack", "publish-readiness", "evidence-and-reader-review"]
    case .distribution:
      return ["distribution-pack", "multi-channel-distribution", "refresh-and-series-plan"]
    case .maintenance:
      return [
        "site-maintenance-assistant", "refresh-and-series-plan", "evidence-and-reader-review",
      ]
    case .writing:
      return ["idea-to-draft", "draft-to-finished-article", "technical-explainer-kit"]
    case .all:
      return ["idea-to-draft", "selection-rewrite", "publish-readiness", "distribution-pack"]
    }
  }

  private static func matchesWorkflowGuide(
    _ guide: AIPublishingWorkflowGuide,
    query: String
  ) -> Bool {
    guard !query.isEmpty else {
      return true
    }
    let values =
      [
        guide.id,
        guide.title,
        guide.description,
        guide.actionPreview,
      ]
      + guide.prompts.flatMap { prompt in
        [prompt.rawValue, prompt.displayName, prompt.group.displayName]
      }
    return values.contains { matches($0, query: query) }
  }

  private static func matchesPrompt(
    _ prompt: AIPublishingQuickPrompt,
    query: String
  ) -> Bool {
    guard !query.isEmpty else {
      return true
    }
    return [
      prompt.rawValue,
      prompt.displayName,
      prompt.group.displayName,
      prompt.group.detail,
    ].contains { matches($0, query: query) }
  }

  private static func matchesEditorAction(
    _ action: AIPublishingActionKind,
    query: String
  ) -> Bool {
    guard !query.isEmpty else {
      return true
    }
    return [
      action.rawValue,
      action.displayName,
      action.promptLibraryDescription,
      action.promptLibraryGroup.displayName,
      action.promptLibraryGroup.detail,
    ].contains { matches($0, query: query) }
  }

  private static func spotlightActionSections(
    selectedScope: AIPublishingPromptLibraryScope,
    query: String,
    excludedActions: Set<AIPublishingActionKind>
  ) -> [AIPublishingEditorActionSection] {
    AIPublishingWritingActionCatalog.promptLibrarySpotlightSections.compactMap { section in
      guard selectedScope.contains(section.group) else {
        return nil
      }
      let actions = section.actions.filter { action in
        selectedScope.contains(action)
          && matchesEditorAction(action, query: query)
          && !excludedActions.contains(action)
      }
      guard !actions.isEmpty else {
        return nil
      }
      return AIPublishingEditorActionSection(group: section.group, actions: actions)
    }
  }

  static func matches(_ value: String, query: String) -> Bool {
    value.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
  }
}

public enum AIPublishingActionRecommendationService {
  public static func recommendation(
    selectedText: String? = nil,
    draft: ArticleDraft
  ) -> AIPublishingActionRecommendation {
    if hasText(selectedText) {
      return AIPublishingActionRecommendation(
        title: "推荐动作",
        description: "当前选区可直接改写、压缩或翻译。",
        actions: AIPublishingWritingActionCatalog.selectedTextRecommendedEditorActions.map(\.kind)
      )
    }

    if hasText(draft.bodyMarkdown) {
      return AIPublishingActionRecommendation(
        title: "推荐动作",
        description: "当前正文可续写、生成元数据、引用资料并做发布检查。",
        actions: [
          .continueArticle,
          .draftFrontMatterPack,
          .publishingReadiness,
          .draftReferencesSection,
        ]
      )
    }

    if hasText(draft.title) || hasText(draft.summary) {
      return AIPublishingActionRecommendation(
        title: "推荐动作",
        description: "当前标题或摘要可生成元数据并进入发布检查。",
        actions: [
          .draftFrontMatterPack,
          .publishingReadiness,
        ]
      )
    }

    return AIPublishingActionRecommendation(
      title: "推荐动作",
      description: "可先自由提问，或写下标题、摘要和正文后使用默认动作。",
      actions: []
    )
  }

  private static func hasText(_ value: String?) -> Bool {
    !(value ?? "").trimmedForPublishing.isEmpty
  }
}

public enum AIPublishingWritingActionCatalog {
  public static let promptLibrarySpotlightSections: [AIPublishingEditorActionSection] = [
    AIPublishingEditorActionSection(
      group: .writing,
      actions: [
        .continueArticle,
        .draftOpening,
        .draftFullArticle,
        .compareWritingAngles,
        .expandOutlineToDraft,
        .draftArticleTLDR,
        .draftArticleFAQ,
        .draftReaderQuestions,
      ]
    ),
    AIPublishingEditorActionSection(
      group: .editing,
      actions: [
        .rewriteSelection,
        .fixSelectionGrammar,
        .translateSelectionToChinese,
        .translateSelectionToEnglish,
        .draftBilingualRewrite,
        .summarizeSelection,
      ]
    ),
    AIPublishingEditorActionSection(
      group: .publishing,
      actions: [
        .publishingReadiness,
        .reviewContentGaps,
        .reviewTechnicalAccuracy,
        .reviewSEOReadability,
        .suggestInternalLinks,
        .privacyReview,
        .auditLinkQuality,
        .reviewSSGCompatibility,
        .flagUnsupportedClaims,
        .draftSourceChecklist,
      ]
    ),
    AIPublishingEditorActionSection(
      group: .distribution,
      actions: [
        .draftImageAltCaptions,
        .draftSocialShare,
        .draftPublishAssetPack,
        .draftPullQuotes,
        .draftPublishNote,
        .draftNewsletterSummary,
        .draftCoverImagePrompt,
        .draftShortVideoScript,
      ]
    ),
    AIPublishingEditorActionSection(
      group: .maintenance,
      actions: [
        .suggestSeriesPlan,
        .draftContentRefreshPlan,
        .draftUpdateNote,
        .draftCommentReply,
      ]
    ),
  ]

  public static let selectionActions: [AIPublishingActionMenuItem] = [
    AIPublishingActionMenuItem(kind: .rewriteSelection, systemImage: "sparkles"),
    AIPublishingActionMenuItem(
      kind: .expandSelection, systemImage: "arrow.up.left.and.arrow.down.right"),
    AIPublishingActionMenuItem(kind: .continueAfterSelection, systemImage: "text.append"),
    AIPublishingActionMenuItem(
      kind: .condenseSelection, systemImage: "arrow.down.right.and.arrow.up.left"),
    AIPublishingActionMenuItem(kind: .removeRedundancySelection, systemImage: "eraser"),
    AIPublishingActionMenuItem(kind: .checklistSelection, systemImage: "checklist.checked"),
    AIPublishingActionMenuItem(kind: .comparisonTableSelection, systemImage: "tablecells"),
    AIPublishingActionMenuItem(kind: .explainSelection, systemImage: "text.bubble"),
    AIPublishingActionMenuItem(kind: .simplifySelection, systemImage: "textformat.abc"),
    AIPublishingActionMenuItem(kind: .summarizeSelection, systemImage: "text.badge.star"),
    AIPublishingActionMenuItem(
      kind: .translateSelectionToChinese, systemImage: "character.book.closed.zh"),
    AIPublishingActionMenuItem(
      kind: .translateSelectionToEnglish, systemImage: "character.book.closed"),
    AIPublishingActionMenuItem(kind: .draftBilingualRewrite, systemImage: "character.book.closed"),
    AIPublishingActionMenuItem(kind: .fixSelectionGrammar, systemImage: "checkmark.seal"),
  ]

  public static let selectedTextRecommendedEditorActions: [AIPublishingActionMenuItem] = [
    AIPublishingActionMenuItem(kind: .rewriteSelection, systemImage: "sparkles"),
    AIPublishingActionMenuItem(
      kind: .condenseSelection, systemImage: "arrow.down.right.and.arrow.up.left"),
    AIPublishingActionMenuItem(
      kind: .translateSelectionToChinese, systemImage: "character.book.closed.zh"),
    AIPublishingActionMenuItem(
      kind: .translateSelectionToEnglish, systemImage: "character.book.closed"),
  ]

  public static let writingActions: [AIPublishingActionMenuItem] = [
    AIPublishingActionMenuItem(kind: .continueArticle, systemImage: "text.append"),
    AIPublishingActionMenuItem(
      kind: .draftOpening, systemImage: "text.line.first.and.arrowtriangle.forward"),
    AIPublishingActionMenuItem(kind: .draftFullArticle, systemImage: "doc.text"),
    AIPublishingActionMenuItem(kind: .suggestArticleOutline, systemImage: "list.bullet.rectangle"),
    AIPublishingActionMenuItem(kind: .compareWritingAngles, systemImage: "arrow.triangle.branch"),
    AIPublishingActionMenuItem(kind: .expandOutlineToDraft, systemImage: "text.insert"),
    AIPublishingActionMenuItem(kind: .draftConclusion, systemImage: "flag.checkered"),
    AIPublishingActionMenuItem(kind: .draftArticleTLDR, systemImage: "text.badge.star"),
    AIPublishingActionMenuItem(kind: .draftArticleFAQ, systemImage: "questionmark.bubble"),
    AIPublishingActionMenuItem(kind: .draftReaderQuestions, systemImage: "questionmark.bubble"),
    AIPublishingActionMenuItem(
      kind: .draftTransitionSection, systemImage: "arrow.left.and.right.text.vertical"),
    AIPublishingActionMenuItem(kind: .draftExampleSection, systemImage: "lightbulb"),
    AIPublishingActionMenuItem(kind: .draftStepByStepGuide, systemImage: "list.number"),
    AIPublishingActionMenuItem(kind: .draftTutorialVersion, systemImage: "graduationcap"),
    AIPublishingActionMenuItem(kind: .draftChecklistSection, systemImage: "checklist.checked"),
    AIPublishingActionMenuItem(kind: .draftTroubleshootingSection, systemImage: "stethoscope"),
    AIPublishingActionMenuItem(
      kind: .draftCodeExample, systemImage: "chevron.left.forwardslash.chevron.right"),
    AIPublishingActionMenuItem(
      kind: .draftMermaidDiagram, systemImage: "point.3.connected.trianglepath.dotted"),
    AIPublishingActionMenuItem(kind: .draftGlossary, systemImage: "text.book.closed"),
    AIPublishingActionMenuItem(kind: .draftReferencesSection, systemImage: "books.vertical"),
    AIPublishingActionMenuItem(kind: .draftInterviewQA, systemImage: "person.2.wave.2"),
    AIPublishingActionMenuItem(kind: .reorganizeStructure, systemImage: "arrow.up.arrow.down"),
    AIPublishingActionMenuItem(
      kind: .draftCounterpointSection, systemImage: "arrow.left.arrow.right"),
    AIPublishingActionMenuItem(
      kind: .draftCaseStudySection, systemImage: "doc.text.magnifyingglass"),
    AIPublishingActionMenuItem(
      kind: .extractArticleKeyPoints, systemImage: "list.bullet.clipboard"),
    AIPublishingActionMenuItem(kind: .extractArticleActionItems, systemImage: "checklist.checked"),
  ]

  public static let publishingActions: [AIPublishingActionMenuItem] = [
    AIPublishingActionMenuItem(kind: .publishingReadiness, systemImage: "checkmark.shield"),
    AIPublishingActionMenuItem(kind: .suggestTitles, systemImage: "textformat.size"),
    AIPublishingActionMenuItem(kind: .suggestSlug, systemImage: "number"),
    AIPublishingActionMenuItem(kind: .suggestSummary, systemImage: "text.quote"),
    AIPublishingActionMenuItem(kind: .suggestTags, systemImage: "tag"),
    AIPublishingActionMenuItem(
      kind: .draftFrontMatterPack, systemImage: "list.bullet.rectangle.portrait"),
    AIPublishingActionMenuItem(kind: .draftBilingualMetadata, systemImage: "character.book.closed"),
    AIPublishingActionMenuItem(
      kind: .reviewContentGaps, systemImage: "rectangle.badge.questionmark"),
    AIPublishingActionMenuItem(kind: .flagUnsupportedClaims, systemImage: "exclamationmark.bubble"),
    AIPublishingActionMenuItem(kind: .draftSourceChecklist, systemImage: "checklist"),
    AIPublishingActionMenuItem(kind: .privacyReview, systemImage: "lock.shield"),
    AIPublishingActionMenuItem(kind: .suggestInternalLinks, systemImage: "link.badge.plus"),
    AIPublishingActionMenuItem(kind: .auditLinkQuality, systemImage: "link"),
    AIPublishingActionMenuItem(
      kind: .auditImagePrivacy, systemImage: "photo.badge.exclamationmark"),
    AIPublishingActionMenuItem(kind: .reviewSSGCompatibility, systemImage: "curlybraces"),
    AIPublishingActionMenuItem(kind: .reviewSEOReadability, systemImage: "magnifyingglass"),
    AIPublishingActionMenuItem(kind: .reviewReaderClarity, systemImage: "person.text.rectangle"),
    AIPublishingActionMenuItem(kind: .reviewTechnicalAccuracy, systemImage: "checkmark.seal"),
  ]

  public static let distributionActions: [AIPublishingActionMenuItem] = [
    AIPublishingActionMenuItem(
      kind: .draftImageAltCaptions, systemImage: "photo.on.rectangle.angled"),
    AIPublishingActionMenuItem(kind: .draftSocialShare, systemImage: "megaphone"),
    AIPublishingActionMenuItem(kind: .draftPublishAssetPack, systemImage: "shippingbox"),
    AIPublishingActionMenuItem(kind: .draftPullQuotes, systemImage: "quote.bubble"),
    AIPublishingActionMenuItem(kind: .draftPublishNote, systemImage: "arrow.up.doc"),
    AIPublishingActionMenuItem(kind: .draftNewsletterSummary, systemImage: "newspaper"),
    AIPublishingActionMenuItem(kind: .draftCoverImagePrompt, systemImage: "photo.artframe"),
    AIPublishingActionMenuItem(
      kind: .draftCrossPlatformAnnouncement, systemImage: "rectangle.3.group.bubble"),
    AIPublishingActionMenuItem(kind: .draftShortVideoScript, systemImage: "play.rectangle"),
    AIPublishingActionMenuItem(kind: .pullRequestDescription, systemImage: "doc.text"),
  ]

  public static let maintenanceActions: [AIPublishingActionMenuItem] = [
    AIPublishingActionMenuItem(kind: .suggestSeriesPlan, systemImage: "rectangle.stack.badge.plus"),
    AIPublishingActionMenuItem(
      kind: .draftContentRefreshPlan, systemImage: "arrow.triangle.2.circlepath"),
    AIPublishingActionMenuItem(kind: .draftUpdateNote, systemImage: "note.text"),
    AIPublishingActionMenuItem(
      kind: .draftCommentReply, systemImage: "bubble.left.and.bubble.right"),
  ]

  public static let articleActions: [AIPublishingActionMenuItem] =
    writingActions
    + publishingActions
    + distributionActions
    + maintenanceActions
}
