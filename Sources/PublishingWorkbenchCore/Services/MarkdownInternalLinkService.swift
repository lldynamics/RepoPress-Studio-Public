import Foundation

public struct MarkdownInternalLinkSuggestion: Identifiable, Hashable, Sendable {
  public var id: ArticleDraft.ID { draftID }
  public var draftID: ArticleDraft.ID
  public var title: String
  public var slug: String
  public var destination: String
  public var summary: String

  public init(
    draftID: ArticleDraft.ID,
    title: String,
    slug: String,
    destination: String,
    summary: String
  ) {
    self.draftID = draftID
    self.title = title
    self.slug = slug
    self.destination = destination
    self.summary = summary
  }
}

public struct MarkdownBacklink: Identifiable, Hashable, Sendable {
  public var id: ArticleDraft.ID { sourceDraftID }
  public var sourceDraftID: ArticleDraft.ID
  public var sourceTitle: String
  public var matchedDestination: String

  public init(sourceDraftID: ArticleDraft.ID, sourceTitle: String, matchedDestination: String) {
    self.sourceDraftID = sourceDraftID
    self.sourceTitle = sourceTitle
    self.matchedDestination = matchedDestination
  }
}

public enum MarkdownInternalLinkService {
  public static func suggestions(
    for currentDraft: ArticleDraft,
    among drafts: [ArticleDraft],
    profile: SiteProfile,
    query: String = ""
  ) -> [MarkdownInternalLinkSuggestion] {
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)

    return
      drafts
      .filter {
        $0.id != currentDraft.id
          && !currentDraft.isGeneralDraft
          && (!$0.isPrivate || currentDraft.isPrivate)
          && $0.belongs(toSiteProfileID: currentDraft.siteProfileID)
      }
      .compactMap { draft in
        let title = draft.title.trimmedForPublishing
        let slug = draft.slug.trimmedForPublishing
        guard !title.isEmpty || !slug.isEmpty else { return nil }
        let searchable = [title, slug, draft.summary, draft.tags.joined(separator: " ")]
          .joined(separator: " ")
          .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        guard normalizedQuery.isEmpty || searchable.localizedStandardContains(normalizedQuery)
        else {
          return nil
        }
        return MarkdownInternalLinkSuggestion(
          draftID: draft.id,
          title: title.nilIfEmpty ?? slug,
          slug: slug,
          destination: destination(for: draft, profile: profile),
          summary: draft.summary
        )
      }
      .sorted {
        $0.title.localizedStandardCompare($1.title) == .orderedAscending
      }
  }

  public static func destination(for draft: ArticleDraft, profile: SiteProfile) -> String {
    let repositoryPath = draft.repositoryPath?.trimmedForPublishing.nilIfEmpty
    guard repositoryPath != nil || !draft.slug.trimmedForPublishing.isEmpty else {
      return "/"
    }

    let markdownPath = repositoryPath ?? profile.markdownPath(for: draft)
    return SiteArticleURLResolver().relativeWebPath(
      from: markdownPath,
      profile: profile,
      permalink: draft.permalink
    )
  }

  public static func sourceReference(for draft: ArticleDraft, profile: SiteProfile) -> String? {
    guard !draft.isPrivate else { return nil }
    let repositoryPath = draft.repositoryPath?.trimmedForPublishing.nilIfEmpty
    guard repositoryPath != nil || !draft.slug.trimmedForPublishing.isEmpty else {
      return nil
    }
    let markdownPath = (repositoryPath ?? profile.markdownPath(for: draft)).normalizedRelativePath()
    guard profile.siteKind.usesZolaFrontMatter,
      markdownPath.hasPrefix("content/")
    else {
      return nil
    }
    let relativeSource = String(markdownPath.dropFirst("content/".count))
    return relativeSource.isEmpty ? nil : "@/" + relativeSource
  }

  public static func markdownLink(
    to suggestion: MarkdownInternalLinkSuggestion,
    selectedText: String = ""
  ) -> String {
    let label = selectedText.trimmedForPublishing.nilIfEmpty ?? suggestion.title
    return "[\(label)](\(suggestion.destination))"
  }

  public static func backlinks(
    to target: ArticleDraft,
    among drafts: [ArticleDraft],
    profile: SiteProfile
  ) -> [MarkdownBacklink] {
    let destination = destination(for: target, profile: profile)
    let normalizedTargetDestination = normalizedWebDestination(destination)
    let targetSourceRef = sourceReference(for: target, profile: profile)
      .flatMap(normalizedZolaSourceReference)
    let targetWikiKeys = wikilinkLookupKeys(for: target, profile: profile)

    return drafts.compactMap { source in
      guard source.id != target.id,
        !source.isGeneralDraft,
        target.belongs(toSiteProfileID: source.siteProfileID)
      else { return nil }
      let body = source.bodyMarkdown
      let linkDestinations = markdownLinkDestinations(in: body)
      let matchedDestination = linkDestinations.first { candidate in
        if let normalizedTargetDestination,
          normalizedWebDestination(candidate) == normalizedTargetDestination
        {
          return true
        }
        if let targetSourceRef,
          normalizedZolaSourceReference(candidate) == targetSourceRef
        {
          return true
        }
        return false
      }
      let matchedWikilink = wikilinkExpressions(in: body).first { expr in
        targetWikiKeys.contains(expr.normalizedTarget)
      }
      guard matchedDestination != nil || matchedWikilink != nil else { return nil }
      return MarkdownBacklink(
        sourceDraftID: source.id,
        sourceTitle: source.title,
        matchedDestination: matchedDestination ?? matchedWikilink?.rawToken ?? ""
      )
    }
    .sorted { $0.sourceTitle.localizedStandardCompare($1.sourceTitle) == .orderedAscending }
  }

  private static let markdownLinkDestinationExpression = try? NSRegularExpression(
    pattern: #"(?<!!)\[[^\]\n]*\]\(\s*(?:<([^>\n]+)>|([^\s)>]+))"#
  )

  private static let wikilinkExpression = try? NSRegularExpression(
    pattern: #"(?<!!)\[\[([^\s\[\]\n](?:[^\[\]\n]*[^\s\[\]\n])?)\]\]"#
  )

  private static func markdownLinkDestinations(in markdown: String) -> [String] {
    guard let markdownLinkDestinationExpression else { return [] }
    let source = markdown as NSString
    let matches = markdownLinkDestinationExpression.matches(
      in: markdown,
      range: NSRange(location: 0, length: source.length)
    )
    return matches.compactMap { match in
      if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
        return source.substring(with: match.range(at: 1))
      }
      if match.numberOfRanges > 2, match.range(at: 2).location != NSNotFound {
        return source.substring(with: match.range(at: 2))
      }
      return nil
    }
  }

  private static func wikilinkExpressions(
    in markdown: String
  ) -> [(rawToken: String, normalizedTarget: String)] {
    guard let wikilinkExpression else { return [] }
    let source = markdown as NSString
    let matches = wikilinkExpression.matches(
      in: markdown,
      range: NSRange(location: 0, length: source.length)
    )
    return matches.compactMap { match in
      guard match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound else { return nil }
      let rawToken = source.substring(with: match.range(at: 0))
      let inner = source.substring(with: match.range(at: 1))
      let beforePipe =
        inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        .first.map(String.init) ?? inner
      let beforeHash =
        beforePipe.split(
          separator: "#", maxSplits: 1, omittingEmptySubsequences: false
        ).first.map(String.init) ?? beforePipe
      let normalized = normalizeWikilinkKey(beforeHash)
      return normalized.isEmpty ? nil : (rawToken, normalized)
    }
  }

  private static func wikilinkLookupKeys(
    for draft: ArticleDraft, profile: SiteProfile
  ) -> Set<String> {
    var keys = Set<String>()
    let title = normalizeWikilinkKey(draft.title)
    if !title.isEmpty { keys.insert(title) }
    let slug = normalizeWikilinkKey(draft.slug)
    if !slug.isEmpty { keys.insert(slug) }
    let mdPath =
      (draft.repositoryPath?.trimmedForPublishing.nilIfEmpty
      ?? profile.markdownPath(for: draft)).normalizedRelativePath()
    if !mdPath.isEmpty {
      let strippedContent =
        mdPath.hasPrefix("content/")
        ? String(mdPath.dropFirst("content/".count))
        : mdPath
      let withoutExt =
        strippedContent.hasSuffix(".md")
        ? String(strippedContent.dropLast(3))
        : strippedContent
      keys.insert(normalizeWikilinkKey(withoutExt))
      let lastComp = (withoutExt as NSString).lastPathComponent
      if lastComp.lowercased() == "index" {
        let parent = ((withoutExt as NSString).deletingLastPathComponent as NSString)
          .lastPathComponent
        if !parent.isEmpty { keys.insert(normalizeWikilinkKey(parent)) }
      } else if !lastComp.isEmpty {
        keys.insert(normalizeWikilinkKey(lastComp))
      }
    }
    keys.remove("")
    return keys
  }

  private static func normalizeWikilinkKey(_ raw: String) -> String {
    var cleaned = raw.precomposedStringWithCompatibilityMapping
      .trimmingCharacters(in: .whitespacesAndNewlines)
    while cleaned.hasPrefix("/") { cleaned.removeFirst() }
    if cleaned.lowercased().hasSuffix(".md") {
      cleaned = String(cleaned.dropLast(3))
    }
    return cleaned.lowercased()
  }

  private static func normalizedZolaSourceReference(_ raw: String) -> String? {
    var trimmed = raw.trimmedForPublishing
    if trimmed.hasPrefix("<"), trimmed.hasSuffix(">"), trimmed.count >= 2 {
      trimmed = String(trimmed.dropFirst().dropLast()).trimmedForPublishing
    }
    guard trimmed.hasPrefix("@/") else { return nil }
    let withoutPrefix = String(trimmed.dropFirst(2))
    let beforeHash =
      withoutPrefix.split(
        separator: "#", maxSplits: 1, omittingEmptySubsequences: false
      ).first.map(String.init) ?? withoutPrefix
    let decoded = beforeHash.removingPercentEncoding ?? beforeHash
    let normalized = decoded.precomposedStringWithCanonicalMapping.normalizedRelativePath()
    return normalized.isEmpty ? nil : normalized.lowercased()
  }

  private static func normalizedWebDestination(_ destination: String) -> String? {
    let trimmed = destination.trimmedForPublishing
    guard !trimmed.isEmpty else { return nil }

    guard let components = URLComponents(string: trimmed) else { return nil }
    if let scheme = components.scheme?.lowercased(), !["http", "https"].contains(scheme) {
      return nil
    }

    let encodedPath = components.percentEncodedPath
    guard !encodedPath.isEmpty else { return nil }
    let decodedPath = encodedPath.removingPercentEncoding ?? encodedPath
    let normalizedPath = decodedPath.normalizedRelativePath()
    return normalizedPath.isEmpty ? "/" : "/\(normalizedPath)/"
  }
}
