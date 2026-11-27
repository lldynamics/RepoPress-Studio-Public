import Foundation

extension MarkdownCursorCompletionService {
  /// Completes Hugo `{{< ref "..." >}}`, `{{< relref "..." >}}`,
  /// `{{% ref "..." %}}`, and `{{% relref "..." %}}` internal references
  /// with optional `#heading` anchors.
  func hugoShortcodeLinkCompletion(
    in markdown: String,
    cursor: Int,
    articles: [MarkdownCompletionArticle],
    candidateLimit: Int?
  ) -> MarkdownCompletionContext? {
    guard !articles.isEmpty else { return nil }
    let source = markdown as NSString
    let lineRange = source.lineRange(for: NSRange(location: cursor, length: 0))
    let prefixRange = NSRange(location: lineRange.location, length: cursor - lineRange.location)
    let prefix = source.substring(with: prefixRange)

    guard let match = Self.parseHugoRefTrigger(in: prefix) else { return nil }

    let lineEnd = contentsEnd(in: source, lineRange: lineRange)
    var replaceEnd = cursor
    let closingMarker = match.usesPercent ? "%}}" : ">}}"
    let tail = source.substring(
      with: NSRange(location: cursor, length: max(0, lineEnd - cursor))
    )
    if let closingRange = Self.existingHugoRefClosingLength(
      in: tail,
      closingMarker: closingMarker
    ) {
      replaceEnd = cursor + closingRange
    }

    let triggerStart = lineRange.location + match.utf16Start
    let triggerRange = NSRange(location: triggerStart, length: replaceEnd - triggerStart)
    let expected = source.substring(with: triggerRange)
    let limit = max(1, candidateLimit ?? 20)

    let hashIndex = match.query.firstIndex(of: "#")
    let pathFilter = MarkdownCompletionCache.normalized(
      hashIndex.map { String(match.query[..<$0]) } ?? match.query
    )
    let headingFilter = hashIndex.map {
      MarkdownCompletionCache.normalized(String(match.query[match.query.index(after: $0)...]))
    }

    let openDelim = match.usesPercent ? "{{%" : "{{<"
    let closeDelim = match.usesPercent ? "%}}" : ">}}"
    var candidates: [MarkdownCompletionCandidate] = []
    var totalCount = 0

    for entry in completionCache.articleIndex(for: articles) {
      let targetPath = Self.hugoReferencePath(for: entry.article)
      let normalizedPath = MarkdownCompletionCache.normalized(targetPath)
      guard
        pathFilter.isEmpty
          || normalizedPath.contains(pathFilter)
          || entry.title.contains(pathFilter)
          || entry.slug.contains(pathFilter)
          || entry.destination.contains(pathFilter)
      else { continue }

      if let headingFilter {
        for heading in entry.article.headings {
          guard
            headingFilter.isEmpty
              || MarkdownCompletionCache.normalized(heading.title).contains(headingFilter)
              || MarkdownCompletionCache.normalized(heading.anchor).contains(headingFilter)
          else { continue }
          totalCount += 1
          guard candidates.count < limit else { continue }
          let fullTarget = "\(targetPath)#\(heading.anchor)"
          let replacement =
            "\(openDelim) \(match.shortcodeName) \"\(fullTarget)\" \(closeDelim)"
          candidates.append(
            MarkdownCompletionCandidate(
              id: "hugo-\(match.shortcodeName)-\(entry.article.id.uuidString)-\(heading.anchor)",
              kind: .internalLink,
              title: "\(entry.article.title) · \(heading.title)",
              detail: "\(match.shortcodeName): \(fullTarget)",
              replacementRange: triggerRange,
              expectedText: expected,
              replacement: replacement,
              selectedRangeAfterApplying: NSRange(
                location: triggerRange.location + (replacement as NSString).length,
                length: 0
              )
            )
          )
        }
      } else {
        totalCount += 1
        guard candidates.count < limit else { continue }
        let replacement =
          "\(openDelim) \(match.shortcodeName) \"\(targetPath)\" \(closeDelim)"
        candidates.append(
          MarkdownCompletionCandidate(
            id: "hugo-\(match.shortcodeName)-\(entry.article.id.uuidString)",
            kind: .internalLink,
            title: entry.article.title,
            detail: "\(match.shortcodeName): \(targetPath)",
            replacementRange: triggerRange,
            expectedText: expected,
            replacement: replacement,
            selectedRangeAfterApplying: NSRange(
              location: triggerRange.location + (replacement as NSString).length,
              length: 0
            )
          )
        )
      }
    }

    guard totalCount > 0 else { return nil }
    completionCache.recordLinkCandidates(candidates.count)
    return MarkdownCompletionContext(
      kind: .internalLink,
      query: match.query,
      triggerRange: triggerRange,
      candidates: candidates,
      totalCandidateCount: totalCount
    )
  }

  private struct HugoRefTrigger {
    let utf16Start: Int
    let shortcodeName: String
    let usesPercent: Bool
    let query: String
  }

  private static func parseHugoRefTrigger(in prefix: String) -> HugoRefTrigger? {
    let ns = prefix as NSString
    let angleRange = ns.range(of: "{{<", options: .backwards)
    let percentRange = ns.range(of: "{{%", options: .backwards)

    let openLocation: Int
    let usesPercent: Bool
    switch (angleRange.location == NSNotFound, percentRange.location == NSNotFound) {
    case (true, true):
      return nil
    case (false, true):
      openLocation = angleRange.location
      usesPercent = false
    case (true, false):
      openLocation = percentRange.location
      usesPercent = true
    case (false, false):
      if percentRange.location > angleRange.location {
        openLocation = percentRange.location
        usesPercent = true
      } else {
        openLocation = angleRange.location
        usesPercent = false
      }
    }

    let afterOpen = ns.substring(from: openLocation + 3)
    if afterOpen.contains(">}}") || afterOpen.contains("%}}")
      || afterOpen.contains(where: \.isNewline)
    {
      return nil
    }

    let trimmedStart = afterOpen.drop(while: { $0 == " " || $0 == "\t" })
    let shortcodeName: String
    let afterName: Substring
    if trimmedStart.hasPrefix("relref") {
      shortcodeName = "relref"
      afterName = trimmedStart.dropFirst(6)
    } else if trimmedStart.hasPrefix("ref") {
      shortcodeName = "ref"
      afterName = trimmedStart.dropFirst(3)
    } else {
      return nil
    }

    guard let firstAfterName = afterName.first, firstAfterName == " " || firstAfterName == "\t"
    else { return nil }

    let argPart = afterName.drop(while: { $0 == " " || $0 == "\t" })
    let query: String
    if argPart.first == "\"" || argPart.first == "'" {
      let quote = argPart.first
      let inner = argPart.dropFirst()
      if let quote, inner.contains(quote) { return nil }
      query = String(inner)
    } else {
      if argPart.contains(where: \.isWhitespace) { return nil }
      query = String(argPart)
    }

    return HugoRefTrigger(
      utf16Start: openLocation,
      shortcodeName: shortcodeName,
      usesPercent: usesPercent,
      query: query
    )
  }

  private static func existingHugoRefClosingLength(
    in tail: String,
    closingMarker: String
  ) -> Int? {
    guard let markerRange = tail.range(of: closingMarker) else { return nil }
    let beforeMarker = tail[..<markerRange.lowerBound]
    guard !beforeMarker.contains("{{"), !beforeMarker.contains(where: \.isNewline) else {
      return nil
    }
    return (String(tail[..<markerRange.upperBound]) as NSString).length
  }

  private static func hugoReferencePath(for article: MarkdownCompletionArticle) -> String {
    if let sourceRef = article.sourceReference?.trimmingCharacters(in: .whitespacesAndNewlines),
      !sourceRef.isEmpty
    {
      if sourceRef.hasPrefix("@/") {
        return String(sourceRef.dropFirst(2))
      }
      return sourceRef
    }
    let trimmed = article.destination.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if !trimmed.isEmpty {
      return trimmed
    }
    return article.slug
  }
}
