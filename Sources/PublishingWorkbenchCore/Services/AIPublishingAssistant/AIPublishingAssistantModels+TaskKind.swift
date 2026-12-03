import Foundation
import PublishingAICore

extension AIPublishingActionKind {
  public var aiModelTaskKind: AIModelTaskKind {
    switch self {
    case .publishingReadiness, .privacyReview, .flagUnsupportedClaims, .auditLinkQuality,
      .auditImagePrivacy, .reviewSSGCompatibility, .reviewReaderClarity, .reviewTechnicalAccuracy:
      return .prePublishReview
    case .pullRequestDescription, .draftUpdateNote:
      return .publishCopy
    case .titleSummaryTags, .suggestTitles, .suggestSlug, .suggestSummary, .suggestTags,
      .draftFrontMatterPack, .draftBilingualMetadata:
      return .metadataRepair
    case .continueArticle, .draftOpening, .draftOpeningHooks, .draftFullArticle,
      .suggestArticleOutline,
      .compareWritingAngles, .expandOutlineToDraft, .draftConclusion, .draftArticleTLDR,
      .draftArticleFAQ, .draftReaderQuestions, .draftTransitionSection, .draftExampleSection,
      .draftStepByStepGuide, .draftTutorialVersion, .draftChecklistSection,
      .draftTroubleshootingSection, .draftCodeExample, .draftMermaidDiagram, .draftGlossary,
      .draftReferencesSection, .draftInterviewQA, .reorganizeStructure,
      .draftCounterpointSection, .draftCaseStudySection,
      .extractArticleKeyPoints, .extractArticleActionItems,
      .reviewContentGaps, .draftSourceChecklist, .reviewSEOReadability:
      return .articleStructure
    case .suggestInternalLinks, .suggestSeriesPlan, .draftContentRefreshPlan:
      return .articleRelations
    case .draftImageAltCaptions:
      return .imageAltCaption
    case .draftSocialShare, .draftPublishAssetPack, .draftPullQuotes,
      .draftPublishNote, .draftNewsletterSummary, .draftCoverImagePrompt,
      .draftCrossPlatformAnnouncement, .draftShortVideoScript, .draftCommentReply:
      return .publishCopy
    case .rewriteSelection, .polishSelection, .expandSelection, .continueAfterSelection,
      .condenseSelection, .removeRedundancySelection, .checklistSelection,
      .comparisonTableSelection, .explainSelection, .simplifySelection, .summarizeSelection,
      .sharpenOpeningSelection, .translateSelectionToChinese, .translateSelectionToEnglish,
      .draftBilingualRewrite, .fixSelectionGrammar,
      .rewriteSelectionReaderFriendly, .rewriteSelectionFormal, .rewriteSelectionCasual,
      .rewriteSelectionTechnical:
      return .textEditing
    }
  }
}
