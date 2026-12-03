import Foundation
import PublishingCoreSupport

extension KnowledgeWebContentSanitizer {
  private static let rawTextIgnoredTags: Set<String> = [
    "script", "style", "noscript", "template", "svg", "canvas",
    "iframe", "object", "embed",
  ]

  private static let noiseAttributeTokens: [String] = [
    "nav", "menu", "sidebar", "footer", "advertisement", "advert", "ads", "ad", "promo",
    "cookie", "consent", "share", "social", "related", "recommended", "recommendation",
    "recommend", "comment", "popup", "modal", "newsletter", "subscribe", "paywall",
    "breadcrumb", "toolbar", "engagement", "interaction", "reaction", "action-bar",
    "action_bar", "action bar", "view-count", "view_count", "view count", "reply-count",
    "reply_count", "reply count", "like-count", "like_count", "like count", "repost-count",
    "repost_count", "repost count", "retweet-count", "retweet_count", "retweet count",
    "post-action", "post_action", "post action", "post-stat", "post_stat", "post stat",
    "tweet-action", "tweet_action", "tweet action", "tweet-stat", "tweet_stat", "tweet stat",
  ]

  private static let socialTestIDTokens: [String] = [
    "reply", "retweet", "like", "bookmark", "view-count", "view_count", "view count",
    "social-context", "social_context", "social context",
  ]

  private static let blockBoundaryTags: Set<String> = [
    "p", "div", "section", "article", "main", "header", "figure", "figcaption",
    "ul", "ol", "dl", "table", "tr",
  ]

  func removingHTMLComments(from source: String, count: inout Int) -> String {
    guard source.contains("<!--") else { return source }
    var output = ""
    output.reserveCapacity(source.count)
    var cursor = source.startIndex
    while cursor < source.endIndex {
      guard let start = source.range(of: "<!--", range: cursor..<source.endIndex) else {
        output += source[cursor...]
        break
      }
      output += source[cursor..<start.lowerBound]
      count += 1
      output.append(" ")
      if let end = source.range(of: "-->", range: start.upperBound..<source.endIndex) {
        cursor = end.upperBound
      } else {
        break
      }
    }
    return output
  }

  func removingTagBlocks(
    _ tags: Set<String>,
    from source: String,
    count: inout Int
  ) -> String {
    guard source.contains("<") else { return source }
    var output = ""
    output.reserveCapacity(source.count)
    var cursor = source.startIndex

    while cursor < source.endIndex {
      guard let lt = source[cursor...].firstIndex(of: "<") else {
        output += source[cursor...]
        break
      }
      output += source[cursor..<lt]
      if let openTag = parseOpeningTag(in: source, at: lt),
        tags.contains(openTag.name)
      {
        count += 1
        output.append(" ")
        if openTag.isSelfClosing || openTag.end == source.endIndex {
          cursor = openTag.end
          continue
        }
        let closeEnd =
          findClosingTagRange(
            named: openTag.name,
            in: source,
            from: openTag.end,
            isRawText: Self.rawTextIgnoredTags.contains(openTag.name)
          )?.upperBound ?? source.endIndex
        cursor = closeEnd
        continue
      }
      output.append("<")
      cursor = source.index(after: lt)
    }
    return output
  }

  func removingAttributedNoiseBlocks(
    from source: String,
    count: inout Int
  ) -> String {
    let targetTags: Set<String> = ["div", "section", "ul", "ol", "p", "button", "a"]
    var output = ""
    output.reserveCapacity(source.count)
    var cursor = source.startIndex

    while cursor < source.endIndex {
      guard let lt = source[cursor...].firstIndex(of: "<") else {
        output += source[cursor...]
        break
      }
      output += source[cursor..<lt]
      if let openTag = parseOpeningTag(in: source, at: lt),
        targetTags.contains(openTag.name),
        isNoiseElement(name: openTag.name, rawTag: String(source[lt..<openTag.end]))
      {
        count += 1
        output.append(" ")
        if openTag.isSelfClosing || openTag.end == source.endIndex {
          cursor = openTag.end
          continue
        }
        cursor =
          findClosingTagRange(
            named: openTag.name,
            in: source,
            from: openTag.end,
            isRawText: false
          )?.upperBound ?? source.endIndex
        continue
      }
      output.append("<")
      cursor = source.index(after: lt)
    }
    return output
  }

  private func isNoiseElement(name: String, rawTag: String) -> Bool {
    let attrs = parsedAttributes(rawTag)
    let divLike: Set<String> = ["div", "section", "ul", "ol", "p"]
    if divLike.contains(name) || name == "button" {
      for key in ["id", "class", "role", "aria-label"] {
        if let value = attrs[key]?.lowercased(), containsNoiseToken(value) {
          return true
        }
      }
    }
    if divLike.contains(name) {
      if attrs["hidden"] != nil || attrs["aria-hidden"]?.lowercased() == "true" {
        return true
      }
    }
    if ["div", "section", "button", "a"].contains(name),
      let testID = attrs["data-testid"]?.lowercased(),
      Self.socialTestIDTokens.contains(where: { testID.contains($0) })
    {
      return true
    }
    return false
  }

  private func containsNoiseToken(_ value: String) -> Bool {
    let lowered = value.lowercased()
    for token in Self.noiseAttributeTokens {
      if token == "ad" || token == "ads" {
        if hasWordBoundaryMatch(token, in: lowered) { return true }
      } else if lowered.contains(token) {
        return true
      }
    }
    return false
  }

  private func hasWordBoundaryMatch(_ word: String, in text: String) -> Bool {
    var searchStart = text.startIndex
    while let range = text.range(of: word, range: searchStart..<text.endIndex) {
      let beforeOK =
        range.lowerBound == text.startIndex
        || !(text[text.index(before: range.lowerBound)].isLetter
          || text[text.index(before: range.lowerBound)].isNumber)
      let afterOK =
        range.upperBound == text.endIndex
        || !(text[range.upperBound].isLetter || text[range.upperBound].isNumber)
      if beforeOK && afterOK { return true }
      searchStart = range.upperBound
    }
    return false
  }

  func extractElementBlocks(
    in source: String,
    matching predicate: (String, [String: String]) -> Bool
  ) -> [String] {
    var results: [String] = []
    var cursor = source.startIndex
    while cursor < source.endIndex {
      guard let lt = source[cursor...].firstIndex(of: "<") else { break }
      guard let openTag = parseOpeningTag(in: source, at: lt) else {
        cursor = source.index(after: lt)
        continue
      }
      let attrs = parsedAttributes(String(source[lt..<openTag.end]))
      if predicate(openTag.name, attrs) {
        let closeEnd =
          openTag.isSelfClosing
          ? openTag.end
          : findClosingTagRange(
            named: openTag.name,
            in: source,
            from: openTag.end,
            isRawText: false
          )?.upperBound ?? source.endIndex
        results.append(String(source[lt..<closeEnd]))
        cursor = closeEnd
      } else {
        cursor = openTag.end
      }
    }
    return results
  }

  func replacingLineAndBlockBoundaries(in source: String) -> String {
    guard source.contains("<") else { return source }
    var output = ""
    output.reserveCapacity(source.count)
    var cursor = source.startIndex
    while cursor < source.endIndex {
      guard let lt = source[cursor...].firstIndex(of: "<") else {
        output += source[cursor...]
        break
      }
      output += source[cursor..<lt]
      if let openTag = parseOpeningTag(in: source, at: lt) {
        if openTag.name == "br" || openTag.name == "hr" {
          output.append("\n")
          cursor = openTag.end
          continue
        }
        if Self.blockBoundaryTags.contains(openTag.name) {
          output += "\n\n"
          cursor = openTag.end
          continue
        }
      } else if let closing = parseClosingTagName(in: source, at: lt),
        Self.blockBoundaryTags.contains(closing.name)
      {
        output += "\n\n"
        cursor = closing.end
        continue
      }
      output.append("<")
      cursor = source.index(after: lt)
    }
    return output
  }

  func extractFirstElementInnerHTML(named targetName: String, in source: String) -> String? {
    var cursor = source.startIndex
    while cursor < source.endIndex {
      guard let lt = source[cursor...].firstIndex(of: "<") else { return nil }
      guard let openTag = parseOpeningTag(in: source, at: lt) else {
        cursor = source.index(after: lt)
        continue
      }
      if openTag.name == targetName, !openTag.isSelfClosing {
        let closeRange = findClosingTagRange(
          named: targetName,
          in: source,
          from: openTag.end,
          isRawText: false
        )
        let innerEnd = closeRange?.lowerBound ?? source.endIndex
        return String(source[openTag.end..<innerEnd])
      }
      cursor = openTag.end
    }
    return nil
  }

  func extractMetaTags(in source: String) -> [String] {
    var tags: [String] = []
    var cursor = source.startIndex
    while cursor < source.endIndex {
      guard let lt = source[cursor...].firstIndex(of: "<") else { break }
      if let openTag = parseOpeningTag(in: source, at: lt), openTag.name == "meta" {
        tags.append(String(source[lt..<openTag.end]))
        cursor = openTag.end
      } else {
        cursor = source.index(after: lt)
      }
    }
    return tags
  }

  func transformElementBlocks(
    in source: String,
    matchingNames names: Set<String>,
    transform: (_ tagName: String, _ rawOpenTag: String, _ innerHTML: String) -> String
  ) -> String {
    guard source.contains("<") else { return source }
    var closingRanges: [String.Index: Range<String.Index>] = [:]
    var openingTags: [String: [String.Index]] = [:]
    var scan = source.startIndex
    while let lt = source[scan...].firstIndex(of: "<") {
      if let closing = parseClosingTagName(in: source, at: lt) {
        if let opening = openingTags[closing.name]?.popLast() {
          closingRanges[opening] = lt..<closing.end
        }
        scan = closing.end
      } else if let opening = parseOpeningTag(in: source, at: lt) {
        if names.contains(opening.name), !opening.isSelfClosing {
          let rawText = opening.name == "pre" || opening.name == "code"
          if !rawText || openingTags[opening.name]?.isEmpty != false {
            openingTags[opening.name, default: []].append(lt)
          }
        }
        scan = opening.end
      } else {
        scan = source.index(after: lt)
      }
    }
    var output = ""
    output.reserveCapacity(source.count)
    var cursor = source.startIndex
    while cursor < source.endIndex {
      guard let lt = source[cursor...].firstIndex(of: "<") else {
        output += source[cursor...]
        break
      }
      output += source[cursor..<lt]
      if let openTag = parseOpeningTag(in: source, at: lt),
        names.contains(openTag.name),
        !openTag.isSelfClosing,
        let closeRange = closingRanges[lt]
      {
        let rawOpen = String(source[lt..<openTag.end])
        let inner = String(source[openTag.end..<closeRange.lowerBound])
        output += transform(openTag.name, rawOpen, inner)
        cursor = closeRange.upperBound
        continue
      }
      output.append("<")
      cursor = source.index(after: lt)
    }
    return output
  }

  func transformVoidTags(
    in source: String,
    named targetName: String,
    transform: (_ rawTag: String) -> String
  ) -> String {
    guard source.contains("<") else { return source }
    var output = ""
    output.reserveCapacity(source.count)
    var cursor = source.startIndex
    while cursor < source.endIndex {
      guard let lt = source[cursor...].firstIndex(of: "<") else {
        output += source[cursor...]
        break
      }
      output += source[cursor..<lt]
      if let openTag = parseOpeningTag(in: source, at: lt), openTag.name == targetName {
        output += transform(String(source[lt..<openTag.end]))
        cursor = openTag.end
        continue
      }
      output.append("<")
      cursor = source.index(after: lt)
    }
    return output
  }

  func linearStripTags(_ value: String) -> String {
    guard value.contains("<") else { return value }
    var output = ""
    output.reserveCapacity(value.count)
    var cursor = value.startIndex
    while cursor < value.endIndex {
      guard let lt = value[cursor...].firstIndex(of: "<") else {
        output += value[cursor...]
        break
      }
      output += value[cursor..<lt]
      let next = value.index(after: lt)
      guard next < value.endIndex else { break }
      let nextChar = value[next]
      if nextChar.isLetter || nextChar == "/" || nextChar == "!" || nextChar == "?" {
        let tagEnd = findTagEnd(in: value, from: next)
        output.append(" ")
        cursor = tagEnd
      } else {
        output.append("<")
        cursor = next
      }
    }
    return output
  }

  private struct ParsedOpenTag {
    let name: String
    let end: String.Index
    let isSelfClosing: Bool
  }

  private func parseOpeningTag(in source: String, at lt: String.Index) -> ParsedOpenTag? {
    var cursor = source.index(after: lt)
    while cursor < source.endIndex, source[cursor].isWhitespace {
      cursor = source.index(after: cursor)
    }
    guard cursor < source.endIndex, source[cursor].isLetter else { return nil }
    let nameStart = cursor
    while cursor < source.endIndex,
      source[cursor].isLetter || source[cursor].isNumber || source[cursor] == "-"
    {
      cursor = source.index(after: cursor)
    }
    guard cursor < source.endIndex else {
      return ParsedOpenTag(
        name: String(source[nameStart..<cursor]).lowercased(),
        end: source.endIndex,
        isSelfClosing: false
      )
    }
    let next = source[cursor]
    guard next.isWhitespace || next == ">" || next == "/" else { return nil }
    let tagEnd = findTagEnd(in: source, from: cursor)
    var selfClosing = false
    if tagEnd > lt {
      let beforeGT = source.index(before: tagEnd)
      if source[beforeGT] == ">", beforeGT > lt, source[source.index(before: beforeGT)] == "/" {
        selfClosing = true
      }
    }
    return ParsedOpenTag(
      name: String(source[nameStart..<cursor]).lowercased(),
      end: tagEnd,
      isSelfClosing: selfClosing
    )
  }

  private func findTagEnd(in source: String, from start: String.Index) -> String.Index {
    var cursor = start
    var quote: Character?
    while cursor < source.endIndex {
      let ch = source[cursor]
      if ch == "<" {
        return cursor
      } else if let activeQuote = quote {
        if ch == activeQuote { quote = nil }
      } else if ch == "\"" || ch == "'" {
        quote = ch
      } else if ch == ">" {
        return source.index(after: cursor)
      }
      cursor = source.index(after: cursor)
    }
    return source.endIndex
  }

  private func parseClosingTagName(
    in source: String,
    at lt: String.Index
  ) -> (name: String, end: String.Index)? {
    let afterLT = source.index(after: lt)
    guard afterLT < source.endIndex, source[afterLT] == "/" else { return nil }
    var nameCursor = source.index(after: afterLT)
    while nameCursor < source.endIndex, source[nameCursor].isWhitespace {
      nameCursor = source.index(after: nameCursor)
    }
    let nameStart = nameCursor
    while nameCursor < source.endIndex,
      source[nameCursor].isLetter || source[nameCursor].isNumber || source[nameCursor] == "-"
    {
      nameCursor = source.index(after: nameCursor)
    }
    guard nameCursor > nameStart else { return nil }
    var closeCursor = nameCursor
    while closeCursor < source.endIndex, source[closeCursor].isWhitespace {
      closeCursor = source.index(after: closeCursor)
    }
    guard closeCursor < source.endIndex, source[closeCursor] == ">" else { return nil }
    return (
      String(source[nameStart..<nameCursor]).lowercased(),
      source.index(after: closeCursor)
    )
  }

  private func findClosingTagRange(
    named tagName: String,
    in source: String,
    from start: String.Index,
    isRawText: Bool
  ) -> Range<String.Index>? {
    var cursor = start
    var depth = 1
    while cursor < source.endIndex {
      guard let lt = source[cursor...].firstIndex(of: "<") else { return nil }
      if let closing = parseClosingTagName(in: source, at: lt), closing.name == tagName {
        depth -= 1
        if isRawText || depth == 0 {
          return lt..<closing.end
        }
        cursor = closing.end
        continue
      }
      if !isRawText, let openTag = parseOpeningTag(in: source, at: lt), openTag.name == tagName {
        if !openTag.isSelfClosing { depth += 1 }
        cursor = openTag.end
        continue
      }
      cursor = source.index(after: lt)
    }
    return nil
  }
}
