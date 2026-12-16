import Foundation
import PublishingDomainContracts

/// One local suggestion for an article in the writing inspector. Keep the
/// matching evidence separate so the UI can translate it without parsing text.
public struct ArticleLinkRecommendation: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let title: String
  public let destination: String
  public internal(set) var sharedLabels: [String] = []
  public internal(set) var mentionedName: String?

  public var markdownLink: String {
    // Encode label delimiters as entities so both Markdown renderers and the
    // link audit can read the pasted link, even when the title contains ']'.
    let label = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      .replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "[", with: "&#91;")
      .replacingOccurrences(of: "]", with: "&#93;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
      .replacingOccurrences(of: "\\", with: "&#92;")
    return "[\(label)](\(destination))"
  }

  public static func supports(_ draft: ArticleDraft, in profile: SiteProfile) -> Bool {
    guard draft.belongs(toSiteProfileID: profile.id), !draft.isPrivate,
      draft.softwareGuideID == nil,
      draft.workspaceExchangeMetadata?.editingActivity?.privateHistory != true
    else { return false }
    return ![
      draft.repositoryPath, draft.repositoryBinding?.repositoryPath,
      draft.reusedFromSourceSnapshot?.repositoryPath, profile.markdownPath(for: draft),
    ].compactMap { $0 }.contains { profile.isPrivateContentPath($0.lowercased()) }
  }

  init?(target: ArticleDraft, profile: SiteProfile) {
    guard target.status == .published, !target.draft, Self.supports(target, in: profile),
      let label = target.title.trimmedForPublishing.nilIfEmpty
        ?? target.slug.trimmedForPublishing.nilIfEmpty
    else { return nil }
    let path =
      target.repositoryPath?.trimmedForPublishing.nilIfEmpty
      ?? profile.markdownPath(for: target)
    guard !path.hasPrefix("/"), Self.isUsablePath(path, profile: profile),
      ArticleRepositoryPathPolicy(profile: profile).accepts(path)
        || profile.preservedZolaLeafBundlePath(for: target) == path
    else { return nil }
    if profile.siteKind != .jinfang,
      let permalink = target.permalink?.trimmedForPublishing.nilIfEmpty,
      !Self.isUsablePath(permalink, profile: profile)
    {
      return nil
    }
    let route = MarkdownInternalLinkService.destination(for: target, profile: profile)
    guard route.hasPrefix("/"), route != "/", Self.isUsablePath(route, profile: profile),
      let encoded = URLComponents(string: route)?.percentEncodedPath
    else { return nil }
    id = target.id
    title = label
    destination = encoded.replacingOccurrences(of: "(", with: "%28")
      .replacingOccurrences(of: ")", with: "%29")
  }

  private static func isUsablePath(_ path: String, profile: SiteProfile) -> Bool {
    guard let decoded = path.removingPercentEncoding, !decoded.contains("//"),
      !decoded.contains(where: { "\\:#?".contains($0) }),
      decoded.rangeOfCharacter(from: .controlCharacters) == nil,
      !profile.isPrivateContentPath(decoded.lowercased())
    else { return false }
    return !decoded.split(separator: "/").contains { $0 == "." || $0 == ".." }
  }
}
