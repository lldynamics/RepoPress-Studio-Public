import Foundation
import PublishingDomainContracts

public struct ArticlePublicationImpact: Sendable {
  public let files: [String]
  public let redirects: [String]
  public let backlinks: [MarkdownBacklink]
  public let sharedImages: [String]

  public static func make(
    for draft: ArticleDraft, among drafts: [ArticleDraft],
    profile: SiteProfile
  ) -> Self? {
    guard ArticleLinkRecommendation.supports(draft, in: profile) else { return nil }
    let visible = drafts.filter {
      $0.id != draft.id && ArticleLinkRecommendation.supports($0, in: profile)
    }
    let files = [profile.markdownPath(for: draft)] + draft.attachments.map(\.repositoryPath)
    let otherFiles = Set(visible.flatMap { $0.attachments.map(\.repositoryPath) })
    let shared = draft.attachments.filter { attachment in
      otherFiles.contains(attachment.repositoryPath)
        || (!attachment.relativePublishPath.isEmpty
          && visible.contains {
            $0.bodyMarkdown.contains(attachment.relativePublishPath)
          })
    }.map(\.repositoryPath)
    return Self(
      files: files, redirects: draft.pendingSlugRedirectPaths,
      backlinks: MarkdownInternalLinkService.backlinks(to: draft, among: visible, profile: profile),
      sharedImages: shared)
  }
}
