import Foundation
import PublishingCoreSupport

public struct AIPublishingArticleInfoConfiguration: Hashable, Sendable {
  static let maximumCandidatesPerField = 3

  public var fields: Set<AIPublishingMetadataField>

  public init(fields: Set<AIPublishingMetadataField>) {
    self.fields = fields
  }

  public var normalizedFields: [AIPublishingMetadataField] {
    AIPublishingMetadataField.allCases.filter { fields.contains($0) }
  }

  public static func defaultFields(for draft: ArticleDraft) -> Set<AIPublishingMetadataField> {
    Set(AIPublishingMetadataField.allCases.filter { isEmpty($0, in: draft) })
  }

  public static func isEmpty(_ field: AIPublishingMetadataField, in draft: ArticleDraft) -> Bool {
    switch field {
    case .title: return draft.title.trimmedForPublishing.isEmpty
    case .slug: return draft.slug.trimmedForPublishing.isEmpty
    case .summary: return draft.summary.trimmedForPublishing.isEmpty
    case .tags: return draft.tags.allSatisfy { $0.trimmedForPublishing.isEmpty }
    }
  }

  public func filtered(
    _ suggestion: AIPublishingMetadataSuggestion
  ) -> AIPublishingMetadataSuggestion {
    AIPublishingMetadataSuggestion(
      titles: fields.contains(.title)
        ? Array(suggestion.titles.prefix(Self.maximumCandidatesPerField)) : [],
      slugs: fields.contains(.slug)
        ? Array(suggestion.slugs.prefix(Self.maximumCandidatesPerField)) : [],
      summary: fields.contains(.summary) ? suggestion.summary : nil,
      tags: fields.contains(.tags) ? suggestion.tags : [],
      rawContent: suggestion.rawContent
    )
  }
}

extension AIPublishingActionKind {
  public var articleInfoFields: Set<AIPublishingMetadataField>? {
    switch self {
    case .suggestTitles: return [.title]
    case .suggestSlug: return [.slug]
    case .suggestSummary: return [.summary]
    case .suggestTags: return [.tags]
    case .titleSummaryTags: return [.title, .summary, .tags]
    case .draftFrontMatterPack: return Set(AIPublishingMetadataField.allCases)
    default: return nil
    }
  }
}
