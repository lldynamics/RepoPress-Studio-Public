/// The destination determines which editor results may be written to the article body.
public enum AIPublishingResultDestination: String, Hashable, Sendable {
  case bodyEdit
  case articleInfo
  case report
  case externalCopy
}

extension AIPublishingActionKind {
  /// Classifies the result according to the action's instructions.
  public var resultDestination: AIPublishingResultDestination {
    switch self {
    case .suggestTitles, .suggestSlug, .suggestSummary, .suggestTags, .titleSummaryTags,
      .draftFrontMatterPack, .draftBilingualMetadata:
      return .articleInfo
    case .publishingReadiness, .privacyReview, .flagUnsupportedClaims, .auditLinkQuality,
      .auditImagePrivacy, .reviewSSGCompatibility, .reviewReaderClarity,
      .reviewTechnicalAccuracy, .reviewContentGaps, .reviewSEOReadability,
      .draftSourceChecklist, .compareWritingAngles, .draftOpeningHooks, .reorganizeStructure,
      .suggestInternalLinks, .suggestSeriesPlan, .draftContentRefreshPlan:
      return .report
    case .pullRequestDescription, .draftUpdateNote, .draftSocialShare, .draftPublishAssetPack,
      .draftPullQuotes, .draftPublishNote, .draftNewsletterSummary, .draftCoverImagePrompt,
      .draftCrossPlatformAnnouncement, .draftShortVideoScript, .draftCommentReply,
      .draftImageAltCaptions:
      return .externalCopy
    case .continueArticle, .draftOpening, .sharpenOpeningSelection, .draftFullArticle,
      .suggestArticleOutline, .expandOutlineToDraft, .draftConclusion, .draftArticleTLDR,
      .draftArticleFAQ, .draftReaderQuestions, .draftTransitionSection, .draftExampleSection,
      .draftStepByStepGuide, .draftTutorialVersion, .draftChecklistSection,
      .draftTroubleshootingSection, .draftCodeExample, .draftMermaidDiagram, .draftGlossary,
      .draftReferencesSection, .draftInterviewQA, .draftCounterpointSection,
      .draftCaseStudySection, .extractArticleKeyPoints, .extractArticleActionItems,
      .rewriteSelection, .polishSelection, .expandSelection, .continueAfterSelection,
      .condenseSelection, .removeRedundancySelection, .checklistSelection,
      .comparisonTableSelection, .explainSelection, .simplifySelection, .summarizeSelection,
      .translateSelectionToChinese, .translateSelectionToEnglish, .draftBilingualRewrite,
      .fixSelectionGrammar, .rewriteSelectionReaderFriendly, .rewriteSelectionFormal,
      .rewriteSelectionCasual, .rewriteSelectionTechnical:
      return .bodyEdit
    }
  }
}
