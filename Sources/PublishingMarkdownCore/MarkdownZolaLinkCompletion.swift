import Foundation

extension MarkdownCursorCompletionService {
  /// Completes Zola/Jinfang `@/posts/...md` and `@/posts/...md#heading` internal
  /// source references both inside `[label](@/...` and as standalone `@/...` tokens.
  func zolaInternalLinkCompletion(
    in markdown: String,
    cursor: Int,
    articles: [MarkdownCompletionArticle],
    candidateLimit: Int?
  ) -> MarkdownCompletionContext? {
    guard !articles.isEmpty else { return nil }
    let source = markdown as NSString
    let lineRange = source.lineRange(for: NSRange(location: cursor, length: 0))
    let prefixRange = NSRange(location: lineRange.location, length: cursor - lineRange.location)
    let prefix = source.substring(with: prefixRange) as NSString
    let atSlashRange = prefix.range(of: "@/", options: .backwards)
    guard atSlashRange.location != NSNotFound else { return nil }

    var tokenStartInLine = atSlashRange.location
    var insideMarkdownLinkDest = false
    var openedWithAngleBracket = false

    if tokenStartInLine > 0, prefix.character(at: tokenStartInLine - 1) == 60 {  // '<'
      tokenStartInLine -= 1
      openedWithAngleBracket = true
    }

    if tokenStartInLine >= 2,
      prefix.substring(with: NSRange(location: tokenStartInLine - 2, length: 2)) == "]("
    {
      insideMarkdownLinkDest = true
    } else if tokenStartInLine > 0 {
      let prev = prefix.character(at: tokenStartInLine - 1)
      if let scalar = UnicodeScalar(prev),
        CharacterSet.alphanumerics.contains(scalar) || prev == 46 || prev == 95 || prev == 45
      {
        return nil
      }
    }

    let rawQuery = prefix.substring(from: NSMaxRange(atSlashRange))
    guard !rawQuery.contains(")"), !rawQuery.contains(">"), !rawQuery.contains(where: \.isNewline)
    else {
      return nil
    }
    if !openedWithAngleBracket && !insideMarkdownLinkDest && rawQuery.contains(" ") {
      return nil
    }

    let lineEnd = contentsEnd(in: source, lineRange: lineRange)
    var replaceEnd = cursor
    var consumesClosingAngle = false
    var consumesClosingParen = false
    while replaceEnd < lineEnd {
      let ch = source.character(at: replaceEnd)
      if ch == 62 && openedWithAngleBracket {  // '>'
        replaceEnd += 1
        consumesClosingAngle = true
        if insideMarkdownLinkDest, replaceEnd < lineEnd, source.character(at: replaceEnd) == 41 {
          replaceEnd += 1
          consumesClosingParen = true
        }
        break
      }
      if ch == 41 && insideMarkdownLinkDest {  // ')'
        replaceEnd += 1
        consumesClosingParen = true
        break
      }
      if ch == 32 || ch == 9 { break }
      replaceEnd += 1
    }

    let triggerStart = lineRange.location + tokenStartInLine
    let triggerRange = NSRange(location: triggerStart, length: replaceEnd - triggerStart)
    let expected = source.substring(with: triggerRange)
    let limit = max(1, candidateLimit ?? 20)

    let hashIndex = rawQuery.firstIndex(of: "#")
    let pathFilter = MarkdownCompletionCache.normalized(
      hashIndex.map { String(rawQuery[..<$0]) } ?? rawQuery
    )
    let headingFilter = hashIndex.map {
      MarkdownCompletionCache.normalized(String(rawQuery[rawQuery.index(after: $0)...]))
    }

    var candidates: [MarkdownCompletionCandidate] = []
    var totalCount = 0

    for entry in completionCache.articleIndex(for: articles) {
      let rawRef = entry.article.sourceReference ?? entry.article.destination
      guard rawRef.hasPrefix("@/") else { continue }
      let refWithoutPrefix = String(rawRef.dropFirst(2))
      let normalizedRef = MarkdownCompletionCache.normalized(refWithoutPrefix)

      guard
        pathFilter.isEmpty
          || normalizedRef.contains(pathFilter)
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
          let fullTarget = "\(rawRef)#\(heading.anchor)"
          let formattedDest = Self.formatZolaDestination(
            fullTarget,
            openedWithAngleBracket: openedWithAngleBracket,
            consumesClosingAngle: consumesClosingAngle
          )
          let replacement: String
          if insideMarkdownLinkDest {
            replacement = consumesClosingParen ? "\(formattedDest))" : formattedDest
          } else {
            let linkDest = fullTarget.contains(" ") ? "<\(fullTarget)>" : fullTarget
            let label = MarkdownCompletionCache.escapedLinkLabel(
              "\(entry.article.title) · \(heading.title)")
            replacement = "[\(label)](\(linkDest))"
          }
          candidates.append(
            MarkdownCompletionCandidate(
              id: "zola-heading-\(entry.article.id.uuidString)-\(heading.anchor)",
              kind: .internalLink,
              title: "\(entry.article.title) · \(heading.title)",
              detail: fullTarget,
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
        let formattedDest = Self.formatZolaDestination(
          rawRef,
          openedWithAngleBracket: openedWithAngleBracket,
          consumesClosingAngle: consumesClosingAngle
        )
        let replacement: String
        if insideMarkdownLinkDest {
          replacement = consumesClosingParen ? "\(formattedDest))" : formattedDest
        } else {
          let linkDest = rawRef.contains(" ") ? "<\(rawRef)>" : rawRef
          let title = MarkdownCompletionCache.escapedLinkLabel(entry.article.title)
          replacement = "[\(title)](\(linkDest))"
        }
        candidates.append(
          MarkdownCompletionCandidate(
            id: "zola-\(entry.article.id.uuidString)",
            kind: .internalLink,
            title: entry.article.title,
            detail: rawRef,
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
      query: rawQuery,
      triggerRange: triggerRange,
      candidates: candidates,
      totalCandidateCount: totalCount
    )
  }

  private static func formatZolaDestination(
    _ target: String,
    openedWithAngleBracket: Bool,
    consumesClosingAngle: Bool
  ) -> String {
    if target.contains(" ") || openedWithAngleBracket {
      return "<\(target)>"
    }
    _ = consumesClosingAngle
    return target
  }
}
