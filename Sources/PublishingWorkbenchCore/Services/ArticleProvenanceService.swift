import Foundation
import PublishingDomainContracts

/// Reads existing provenance tags and managed declarations without changing the article.
public struct ArticleProvenanceService: Sendable {
  public static let managedDisclosureStart = "<!-- repopress:provenance:start -->"
  public static let managedDisclosureEnd = "<!-- repopress:provenance:end -->"

  public init() {}

  public func provenance(for draft: ArticleDraft) -> ArticleProvenance {
    for tag in draft.tags {
      if let provenance = ArticleProvenance.allCases.first(where: { $0.tag == tag }) {
        return provenance
      }
    }

    let hasManagedBoundary =
      draft.bodyMarkdown.contains(Self.managedDisclosureStart)
      && draft.bodyMarkdown.contains(Self.managedDisclosureEnd)
    if hasManagedBoundary {
      for provenance in ArticleProvenance.allCases {
        guard let disclosureText = provenance.disclosureText else { continue }
        if draft.bodyMarkdown.contains("> 创作说明：\(disclosureText)") {
          return provenance
        }
      }
    }
    return .humanOriginal
  }
}
