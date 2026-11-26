import Foundation
import PublishingAICore
import PublishingCoreSupport

/// The context an editor action can send, ordered by how much context it uses.
public enum AIPublishingActionContextRecipe: Int, Comparable, Sendable {
  case selection
  case articleBody
  case publishingReview

  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.rawValue < rhs.rawValue
  }

  public var requiresPublishingArtifacts: Bool {
    self == .publishingReview
  }

  public var sendsArticleBody: Bool {
    self != .selection
  }

  public var sendsKnowledgeContext: Bool {
    self != .selection
  }
}

extension AIModelTaskKind {
  var actionContextRecipe: AIPublishingActionContextRecipe {
    switch self {
    case .textEditing:
      return .selection
    case .prePublishReview:
      return .publishingReview
    case .chat, .articleContextChat, .metadataRepair, .titleRewrite, .articleStructure,
      .articleRelations, .imageAltCaption, .publishCopy, .batchMetadataRepair:
      return .articleBody
    }
  }
}

enum AIArticleBodyWindowFocus: Equatable, Sendable {
  case outline
  case tail
}

extension AIPublishingActionKind {
  public var contextRecipe: AIPublishingActionContextRecipe {
    contextRecipe(selectedText: nil)
  }

  public func contextRecipe(selectedText: String?) -> AIPublishingActionContextRecipe {
    switch self {
    case .pullRequestDescription:
      return .publishingReview
    case .titleSummaryTags, .privacyReview:
      if selectedText?.nilIfEmpty != nil { return .selection }
    default:
      break
    }
    return aiModelTaskKind.actionContextRecipe
  }

  var bodyWindowFocus: AIArticleBodyWindowFocus {
    switch self {
    case .continueArticle, .draftConclusion:
      return .tail
    default:
      return .outline
    }
  }

  var choosesOutputLanguage: Bool {
    switch self {
    case .translateSelectionToChinese, .translateSelectionToEnglish, .draftBilingualRewrite,
      .draftBilingualMetadata:
      return true
    default:
      return false
    }
  }
}

extension AIPublishingActionRequest {
  public var contextRecipe: AIPublishingActionContextRecipe {
    if let convergence {
      return convergence.canonicalActionKind.contextRecipe
    }
    return kind.contextRecipe(selectedText: selectedText)
  }
}
