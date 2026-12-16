import Foundation

public struct SlugChangeImpact: Hashable, Sendable {
  public var targetDraftID: UUID
  public var targetTitle: String
  public var oldRoutes: [String]
  public var newRoute: String
  public var references: [SiteLinkReference]
  public var conflictingAliasRoutes: [String]
  public var hasAmbiguousLinks: Bool

  public init(
    targetDraftID: UUID,
    targetTitle: String,
    oldRoutes: [String],
    newRoute: String,
    references: [SiteLinkReference],
    conflictingAliasRoutes: [String],
    hasAmbiguousLinks: Bool = false
  ) {
    self.targetDraftID = targetDraftID
    self.targetTitle = targetTitle
    self.oldRoutes = oldRoutes
    self.newRoute = newRoute
    self.references = references
    self.conflictingAliasRoutes = conflictingAliasRoutes
    self.hasAmbiguousLinks = hasAmbiguousLinks
  }

  public var affectedDraftCount: Int {
    Set(references.map(\.sourceDraftID)).count
  }

  public var referenceCount: Int {
    references.count
  }

  /// The preview and the write must format the same token. The scanner leaves
  /// the query, fragment, Wiki caption and trailing punctuation outside it.
  package func replacementTarget(for reference: SiteLinkReference, targetSlug: String) -> String {
    if reference.syntax == .wiki {
      return targetSlug.trimmedForPublishing.nilIfEmpty
        ?? newRoute.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
    let original = reference.target
    if let separator = original.range(of: "://"),
      ["http", "https"].contains(original[..<separator.lowerBound].lowercased())
    {
      let authority = original[separator.upperBound...].prefix { !"/?#".contains($0) }
      return String(original[..<authority.endIndex]) + newRoute
    }
    return newRoute
  }
}

public struct SlugChangeApplicationResult: Hashable, Sendable {
  public var wasApplied: Bool
  public var affectedDraftCount: Int
  public var referenceCount: Int
  public var message: String
  package internal(set) var undo: SlugReferenceUndo?

  public init(
    wasApplied: Bool,
    affectedDraftCount: Int = 0,
    referenceCount: Int = 0,
    message: String
  ) {
    self.wasApplied = wasApplied
    self.affectedDraftCount = affectedDraftCount
    self.referenceCount = referenceCount
    self.message = message
  }
}

public struct SlugChangeRedirectService: Sendable {
  public init() {}

  /// Both editor and headless updates must track the actual published route.
  /// Body-only edits bypass path rendering, including the title slug formatter.
  static func recordRouteChange(
    from previous: ArticleDraft, to updated: inout ArticleDraft, profile: SiteProfile
  ) {
    guard previous.id == updated.id,
      previous.belongs(toSiteProfileID: profile.id), updated.belongs(toSiteProfileID: profile.id),
      previous.isPrivate == updated.isPrivate,
      previous.slug != updated.slug || previous.permalink != updated.permalink
        || previous.date != updated.date || previous.title != updated.title
        || previous.repositoryPath != updated.repositoryPath
        || previous.translationLink != updated.translationLink
    else { return }
    let resolver = SiteArticleURLResolver()
    func route(_ draft: ArticleDraft) -> String {
      resolver.relativeWebPath(
        from: profile.markdownPath(for: draft), profile: profile, permalink: draft.permalink)
    }
    let old = route(previous)
    let new = route(updated)
    guard old != new else { return }
    updated.recordPendingSlugRedirectPath(old)
    updated.pendingSlugRedirectPaths.removeAll { $0 == new }
  }

  public func impact(
    target: ArticleDraft,
    drafts: [ArticleDraft],
    profile: SiteProfile,
    linkAuditReport: SiteLinkAuditReport? = nil
  ) -> SlugChangeImpact? {
    let oldRoutes = target.pendingSlugRedirectPaths
      .map(normalizedRoute)
      .filter { $0 != "/" }
      .uniquedPreservingOrder()
    guard !oldRoutes.isEmpty else { return nil }
    let newRoute = normalizedRoute(
      SiteArticleURLResolver().relativeWebPath(
        from: profile.markdownPath(for: target),
        profile: profile,
        permalink: target.permalink
      )
    )
    let report =
      linkAuditReport
      ?? SiteLinkAuditService().report(drafts: drafts, profile: profile)
    let references = report.references(
      to: target.id,
      resolution: .pendingSlugRedirect
    )
    let audit = SiteLinkAuditService()
    let index = audit.routeIndex(
      drafts: drafts.filter { $0.belongs(toSiteProfileID: profile.id) }, profile: profile)
    func anotherOwner(_ key: String) -> Bool {
      index[key]?.contains(where: { $0.draftID != target.id }) == true
    }
    let conflicting = oldRoutes.filter { anotherOwner("route:" + audit.normalizedRoute($0)) }
    let oldWikiKeys = Set(
      oldRoutes.compactMap { route in
        route.split(separator: "/").last.map { audit.normalizedWikiKey(String($0)) }
      })
    let ambiguousSource = report.references.contains { reference in
      guard reference.resolution == .ambiguousInternal,
        let key = reference.normalizedTarget
      else { return false }
      return reference.syntax == .wiki
        ? oldWikiKeys.contains(key) : conflicting.contains { audit.normalizedRoute($0) == key }
    }
    let wikiDestination =
      target.slug.trimmedForPublishing.nilIfEmpty
      ?? newRoute.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let newWikiKey = "wiki:" + audit.normalizedWikiKey(wikiDestination)
    let ambiguousDestination =
      anotherOwner("route:" + audit.normalizedRoute(newRoute))
      || (references.contains { $0.syntax == .wiki }
        && (anotherOwner(newWikiKey) || index[newWikiKey] == nil))
    return SlugChangeImpact(
      targetDraftID: target.id,
      targetTitle: target.title.nilIfEmpty ?? target.slug,
      oldRoutes: oldRoutes,
      newRoute: newRoute,
      references: references,
      conflictingAliasRoutes: conflicting,
      hasAmbiguousLinks: ambiguousSource || ambiguousDestination
    )
  }

  public func replacementBodies(
    for impact: SlugChangeImpact,
    target: ArticleDraft,
    drafts: [ArticleDraft]
  ) -> [UUID: String]? {
    guard !impact.hasAmbiguousLinks, impact.targetDraftID == target.id else { return nil }
    let draftsByID = Dictionary(drafts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    guard draftsByID.count == drafts.count else { return nil }
    let grouped = Dictionary(grouping: impact.references, by: \.sourceDraftID)
    let audit = SiteLinkAuditService()
    let oldRoutes = Set(impact.oldRoutes.map { audit.normalizedRoute($0) })
    var replacements: [UUID: String] = [:]
    for (draftID, references) in grouped {
      guard let draft = draftsByID[draftID] else { return nil }
      let source = draft.bodyMarkdown as NSString
      let body = NSMutableString(string: draft.bodyMarkdown)
      var upperBound = source.length
      for reference in references.sorted(by: {
        $0.targetUTF16Range.location > $1.targetUTF16Range.location
      }) {
        let range = reference.targetUTF16Range
        guard range.location >= 0, range.length > 0, range.location <= upperBound,
          range.length <= upperBound - range.location,
          source.substring(with: range).utf8.elementsEqual(
            reference.target.prefix { $0 != "#" && $0 != "?" }.utf8),
          reference.syntax == .wiki
            || oldRoutes.contains(
              reference.normalizedTarget ?? audit.normalizedRoute(reference.target))
        else { return nil }
        body.replaceCharacters(
          in: range, with: impact.replacementTarget(for: reference, targetSlug: target.slug))
        upperBound = range.location
      }
      replacements[draftID] = body as String
    }
    return replacements
  }

  private func normalizedRoute(_ value: String) -> String {
    var path = value.trimmedForPublishing
    path = String(path.split(separator: "#", maxSplits: 1).first ?? "")
    path = String(path.split(separator: "?", maxSplits: 1).first ?? "")
    let components = path.split(separator: "/").map(String.init)
    return components.isEmpty ? "/" : "/\(components.joined(separator: "/"))/"
  }
}

extension Sequence where Element == String {
  fileprivate func uniquedPreservingOrder() -> [String] {
    var seen = Set<String>()
    return filter { seen.insert($0).inserted }
  }
}
