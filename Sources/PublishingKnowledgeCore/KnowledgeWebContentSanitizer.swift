import Foundation
import PublishingCoreSupport

package struct KnowledgeWebSanitizedContent: Sendable {
  package var title: String?
  package var authors: [String]
  package var language: String?
  package var summary: String
  package var sections: [KnowledgeExtractedSection]
  package var removedNoiseBlockCount: Int
  package var selectedMainContent: Bool
}

/// Extracts durable reading text from HTML without executing or loading page resources.
///
/// The sanitizer prefers semantic `article`/`main` roots, removes common chrome and
/// interaction blocks, and keeps headings and paragraphs as separate sections for
/// chunking. The original HTML remains untouched in the library blob store.
package struct KnowledgeWebContentSanitizer: Sendable {
  package init() {}

  package func sanitize(data: Data, sourceName: String) throws -> KnowledgeWebSanitizedContent {
    let html = decodedHTMLSource(from: data)
    guard !html.isEmpty else { throw KnowledgeLibraryError.unreadableSource(sourceName) }
    return sanitize(html: html)
  }

  package func sanitize(html: String) -> KnowledgeWebSanitizedContent {
    let title =
      metadataValue(
        in: html,
        names: ["og:title", "twitter:title"]
      )
      ?? extractFirstElementInnerHTML(named: "title", in: html)
      .map { decodeHTMLEntities(normalizedInline(linearStripTags($0))) }
      .flatMap(\.nilIfEmpty)
    let authors = metadataValues(
      in: html,
      names: ["author", "article:author", "byl"]
    )
    let summary =
      metadataValue(
        in: html,
        names: ["description", "og:description", "twitter:description"]
      ) ?? ""
    let language = firstCapture(
      in: html,
      pattern: "<html\\b[^>]*\\blang\\s*=\\s*[\\\"']([^\\\"']+)[\\\"']"
    )?.trimmedForPublishing.nilIfEmpty

    let rootSelection = selectReadingRoot(in: html)
    var body = rootSelection.html
    var removedNoiseBlockCount = 0
    body = removingHTMLComments(from: body, count: &removedNoiseBlockCount)

    let ignoredTags: Set<String> = [
      "script", "style", "noscript", "template", "svg", "canvas", "iframe",
      "object", "embed", "form", "nav", "footer", "aside", "dialog",
    ]
    body = removingTagBlocks(ignoredTags, from: body, count: &removedNoiseBlockCount)
    body = removingAttributedNoiseBlocks(from: body, count: &removedNoiseBlockCount)

    let markdown = htmlToReadingMarkdown(body)
    let cleanedText = normalizeExtractedText(markdown)
    return KnowledgeWebSanitizedContent(
      title: title,
      authors: authors,
      language: language,
      summary: summary.trimmedForPublishing,
      sections: sections(from: cleanedText),
      removedNoiseBlockCount: removedNoiseBlockCount,
      selectedMainContent: rootSelection.selectedMainContent
    )
  }

  package func sanitizeExtractedText(_ text: String) -> [KnowledgeExtractedSection] {
    sections(from: normalizeExtractedText(text))
  }

  package func sanitizeExtractedReadingText(_ text: String) -> String {
    normalizeExtractedText(text)
  }

  /// Builds a readable, non-executing view of a stored HTML/MHTML archive
  /// without applying interface or social-interaction cleanup.
  package func readableOriginalText(from data: Data) -> String? {
    var html = decodedHTMLSource(from: data)
    guard !html.isEmpty else { return nil }
    var ignoredRemovalCount = 0
    html = removingHTMLComments(from: html, count: &ignoredRemovalCount)
    html = removingTagBlocks(
      ["script", "style", "noscript", "template", "svg", "canvas"],
      from: html,
      count: &ignoredRemovalCount
    )
    return normalizeOriginalReadingText(htmlToReadingMarkdown(html)).nilIfEmpty
  }

  private func selectReadingRoot(in html: String) -> (html: String, selectedMainContent: Bool) {
    let candidates = extractElementBlocks(in: html) { name, attrs in
      if name == "article" || name == "main" { return true }
      return (name == "div" || name == "section") && attrs["role"]?.lowercased() == "main"
    }

    if let best = candidates.max(by: { visibleCharacterCount($0) < visibleCharacterCount($1) }),
       visibleCharacterCount(best) >= 40 {
      return (best, true)
    }
    if let body = extractFirstElementInnerHTML(named: "body", in: html) {
      return (body, false)
    }
    return (html, false)
  }

  private func decodedHTMLSource(from data: Data) -> String {
    let source = String(data: data, encoding: .utf8)
      ?? String(data: data, encoding: .isoLatin1)
      ?? ""
    let loweredPrefix = source.prefix(2_048).lowercased()
    guard loweredPrefix.contains("content-type: multipart/related"),
          let payload = htmlPayloadFromMHTML(source) else {
      return source
    }
    return payload
  }

  private func htmlPayloadFromMHTML(_ source: String) -> String? {
    let normalized = source
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    guard let headerEnd = normalized.range(of: "\n\n") else { return nil }
    let headers = String(normalized[..<headerEnd.lowerBound])
    guard let boundary = firstCapture(
      in: headers,
      pattern: "boundary\\s*=\\s*(?:[\\\"']([^\\\"']+)[\\\"']|([^;\\s]+))"
    )?.nilIfEmpty else { return nil }

    for part in normalized[headerEnd.upperBound...].components(separatedBy: "--\(boundary)") {
      let trimmedPart = part.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let partHeaderEnd = trimmedPart.range(of: "\n\n") else { continue }
      let partHeaders = String(trimmedPart[..<partHeaderEnd.lowerBound]).lowercased()
      guard partHeaders.contains("content-type: text/html") else { continue }
      var body = String(trimmedPart[partHeaderEnd.upperBound...])
      if body.hasSuffix("--") { body.removeLast(2) }
      if partHeaders.contains("content-transfer-encoding: base64"),
         let decoded = Data(base64Encoded: body, options: [.ignoreUnknownCharacters]) {
        return String(data: decoded, encoding: .utf8)
          ?? String(data: decoded, encoding: .isoLatin1)
      }
      if partHeaders.contains("content-transfer-encoding: quoted-printable") {
        let decoded = decodeQuotedPrintable(body)
        return String(data: decoded, encoding: .utf8)
          ?? String(data: decoded, encoding: .isoLatin1)
      }
      return body
    }
    return nil
  }

  private func decodeQuotedPrintable(_ source: String) -> Data {
    let bytes = Array(source.utf8)
    var output: [UInt8] = []
    var index = 0
    while index < bytes.count {
      if bytes[index] == 61 {
        if index + 1 < bytes.count, bytes[index + 1] == 10 {
          index += 2
          continue
        }
        if index + 2 < bytes.count,
           let high = hexadecimalValue(bytes[index + 1]),
           let low = hexadecimalValue(bytes[index + 2]) {
          output.append(high * 16 + low)
          index += 3
          continue
        }
      }
      output.append(bytes[index])
      index += 1
    }
    return Data(output)
  }

  private func hexadecimalValue(_ byte: UInt8) -> UInt8? {
    switch byte {
    case 48...57: byte - 48
    case 65...70: byte - 55
    case 97...102: byte - 87
    default: nil
    }
  }

  private func metadataValue(in html: String, names: [String]) -> String? {
    metadataValues(in: html, names: names).first
  }

  private func metadataValues(in html: String, names: [String]) -> [String] {
    extractMetaTags(in: html).compactMap { tag in
      let attributes = parsedAttributes(tag)
      guard let name = (attributes["name"] ?? attributes["property"])?.lowercased(),
            names.contains(name),
            let content = attributes["content"]?.nilIfEmpty else { return nil }
      return decodeHTMLEntities(content).trimmedForPublishing.nilIfEmpty
    }
  }

  private func htmlToReadingMarkdown(_ source: String) -> String {
    let tokenNonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    var tokens: [String] = []
    func storeToken(_ value: String) -> String {
      let placeholder = "RPTOK_\(tokenNonce)_\(tokens.count)_END"
      tokens.append(value)
      return placeholder
    }

    var text = source
    text = transformElementBlocks(in: text, matchingNames: ["pre"]) { _, openTag, inner in
      let code = decodeHTMLEntities(linearStripTags(inner))
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let lang =
        firstCapture(
          in: "\(openTag) \(inner)",
          pattern:
            "(?:class|data-language|lang)\\s*=\\s*[\\\"'][^\\\"']*(?:lang(?:uage)?-|highlight-)(\\w+)[^\\\"']*[\\\"']"
        )?.lowercased() ?? ""
      return code.isEmpty ? "" : storeToken("\n\n```\(lang)\n\(code)\n```\n\n")
    }
    text = transformElementBlocks(in: text, matchingNames: ["code"]) { _, _, inner in
      let inlineCode = decodeHTMLEntities(linearStripTags(inner))
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !inlineCode.isEmpty else { return "" }
      return storeToken(inlineCode.contains("`") ? "``\(inlineCode)``" : "`\(inlineCode)`")
    }
    text = transformElementBlocks(in: text, matchingNames: ["strong", "b"]) { _, _, inner in
      let bold = decodeHTMLEntities(normalizedInline(linearStripTags(inner)))
      return bold.isEmpty ? "" : storeToken("**\(bold)**")
    }
    text = transformElementBlocks(in: text, matchingNames: ["del", "s", "strike"]) { _, _, inner in
      let struck = decodeHTMLEntities(normalizedInline(linearStripTags(inner)))
      return struck.isEmpty ? "" : storeToken("~~\(struck)~~")
    }
    let headingTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    text = transformElementBlocks(in: text, matchingNames: headingTags) { name, _, inner in
      let level = Int(String(name.dropFirst())) ?? 2
      let heading = decodeHTMLEntities(normalizedInline(linearStripTags(inner)))
      guard !heading.isEmpty else { return "" }
      return storeToken("\n\n\(String(repeating: "#", count: level)) \(heading)\n\n")
    }
    text = transformElementBlocks(in: text, matchingNames: ["a"]) { _, openTag, inner in
      let label = decodeHTMLEntities(normalizedInline(linearStripTags(inner)))
      guard !label.isEmpty else { return "" }
      guard let rawHref = parsedAttributes(openTag)["href"],
        let destination = sanitizedLinkDestination(rawHref)
      else {
        return storeToken(label)
      }
      return storeToken("[\(label)](\(destination))")
    }
    text = transformVoidTags(in: text, named: "img") { rawTag in
      let attributes = parsedAttributes(rawTag)
      let alt = decodeHTMLEntities(normalizedInline(attributes["alt"] ?? ""))
      guard let rawSource = (attributes["src"] ?? attributes["data-src"])?.nilIfEmpty,
        let destination = sanitizedLinkDestination(rawSource)
      else { return "" }
      return storeToken("\n\n![\(alt)](\(destination))\n\n")
    }
    text = transformElementBlocks(in: text, matchingNames: ["blockquote"]) { _, _, inner in
      let quote = decodeHTMLEntities(normalizeExtractedText(linearStripTags(inner)))
      guard !quote.isEmpty else { return "" }
      let quoted = quote.split(separator: "\n", omittingEmptySubsequences: false)
        .map { "> \($0)" }
        .joined(separator: "\n")
      return storeToken("\n\n\(quoted)\n\n")
    }
    text = transformElementBlocks(in: text, matchingNames: ["li"]) { _, _, inner in
      let item = decodeHTMLEntities(normalizedInline(linearStripTags(inner)))
      return item.isEmpty ? "" : storeToken("\n- \(item)")
    }
    text = replacingLineAndBlockBoundaries(in: text)
    text = decodeHTMLEntities(linearStripTags(text))
    guard !tokens.isEmpty else { return text }
    let tokenPrefix = "RPTOK_\(tokenNonce)_"
    func restoreTokens(in value: String, before limit: Int) -> String {
      var output = ""
      var cursor = value.startIndex
      while let prefix = value.range(of: tokenPrefix, options: .literal, range: cursor..<value.endIndex) {
        output += value[cursor..<prefix.lowerBound]
        let digits = value[prefix.upperBound...].prefix(while: { $0.isASCII && $0.isNumber })
        if let index = Int(digits), index >= 0, index < limit,
          value[digits.endIndex...].hasPrefix("_END")
        {
          output += restoreTokens(in: tokens[index], before: index)
          cursor = value.index(digits.endIndex, offsetBy: 4)
        } else {
          output += value[prefix]
          cursor = prefix.upperBound
        }
      }
      output += value[cursor...]
      return output
    }
    return restoreTokens(in: text, before: tokens.count)
  }

  private func normalizeExtractedText(_ value: String) -> String {
    let normalizedNewlines = value
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .replacingOccurrences(of: "\u{00a0}", with: " ")
    let rawLines = normalizedNewlines.components(separatedBy: "\n")
    let socialNoiseClassifier = KnowledgeSocialInteractionNoiseClassifier()
    let normalizedLines = rawLines.map {
      $0.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
    }
    let socialChromeLineIndexes = socialChromeLineIndexes(
      in: normalizedLines,
      classifier: socialNoiseClassifier
    )
    var output: [String] = []
    var previousNonEmpty: String?
    var pendingBlankLine = false
    var isInsideFencedCodeBlock = false

    for (lineIndex, normalizedLine) in normalizedLines.enumerated() {
      let isFence = normalizedLine.hasPrefix("```")
      let line = isInsideFencedCodeBlock
        ? normalizedLine
        : trimmingTrailingBloggerInterfaceNoise(from: normalizedLine)
      if line.isEmpty {
        pendingBlankLine = !output.isEmpty
        continue
      }
      if !isInsideFencedCodeBlock,
         !isFence,
         (isInterfaceNoiseLine(line)
           || socialNoiseClassifier.isNoiseLine(line)
           || socialChromeLineIndexes.contains(lineIndex)) {
        continue
      }
      guard line != previousNonEmpty else { continue }
      if pendingBlankLine, !output.isEmpty, output.last != "" { output.append("") }
      output.append(line)
      previousNonEmpty = line
      pendingBlankLine = false
      if isFence { isInsideFencedCodeBlock.toggle() }
    }
    return output.joined(separator: "\n").trimmedForPublishing
  }

  private func normalizeOriginalReadingText(_ value: String) -> String {
    let lines = value
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .replacingOccurrences(of: "\u{00a0}", with: " ")
      .components(separatedBy: "\n")
      .map {
        $0.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
          .trimmingCharacters(in: .whitespaces)
      }

    var output: [String] = []
    var previousNonEmpty: String?
    var pendingBlankLine = false
    for line in lines {
      if line.isEmpty {
        pendingBlankLine = !output.isEmpty
        continue
      }
      guard line != previousNonEmpty else { continue }
      if pendingBlankLine, output.last != "" { output.append("") }
      output.append(line)
      previousNonEmpty = line
      pendingBlankLine = false
    }
    return output.joined(separator: "\n").trimmedForPublishing
  }

  private func socialChromeLineIndexes(
    in lines: [String],
    classifier: KnowledgeSocialInteractionNoiseClassifier
  ) -> Set<Int> {
    var fencedLineIndexes = Set<Int>()
    var isInsideFence = false
    for (index, line) in lines.enumerated() {
      if line.hasPrefix("```") {
        fencedLineIndexes.insert(index)
        isInsideFence.toggle()
      } else if isInsideFence {
        fencedLineIndexes.insert(index)
      }
    }

    let explicitNoiseIndexes = Set(lines.indices.filter { index in
      !fencedLineIndexes.contains(index) && classifier.isNoiseLine(lines[index])
    })
    let standaloneCountIndexes = Set(lines.indices.filter { index in
      !fencedLineIndexes.contains(index)
        && classifier.isStandaloneInteractionCount(lines[index])
    })
    guard !standaloneCountIndexes.isEmpty else { return [] }

    var removable = Set<Int>()
    for index in standaloneCountIndexes {
      let neighboringIndexes = nearestNonEmptyLineIndexes(around: index, in: lines)
      let touchesExplicitChrome = neighboringIndexes.contains { explicitNoiseIndexes.contains($0) }
      if touchesExplicitChrome {
        removable.insert(index)
      }
    }
    var uncheckedCountIndexes = standaloneCountIndexes.subtracting(removable)
    while let start = uncheckedCountIndexes.first {
      var component: Set<Int> = [start]
      var frontier = [start]
      uncheckedCountIndexes.remove(start)
      while let index = frontier.popLast() {
        for neighbor in nearestNonEmptyLineIndexes(around: index, in: lines)
          where uncheckedCountIndexes.contains(neighbor) {
          uncheckedCountIndexes.remove(neighbor)
          component.insert(neighbor)
          frontier.append(neighbor)
        }
      }
      if component.count >= 3 {
        removable.formUnion(component)
      }
    }
    return removable
  }

  private func nearestNonEmptyLineIndexes(around index: Int, in lines: [String]) -> [Int] {
    var output: [Int] = []
    if index > 0,
       let previous = stride(from: index - 1, through: 0, by: -1)
        .first(where: { !lines[$0].isEmpty }) {
      output.append(previous)
    }
    if index + 1 < lines.count,
       let next = (index + 1..<lines.count).first(where: { !lines[$0].isEmpty }) {
      output.append(next)
    }
    return output
  }

  private func isInterfaceNoiseLine(_ line: String) -> Bool {
    let lowered = line.lowercased()
    let bloggerURLSignals = [
      "resources.blogblog.com/",
      "blogger.com/comment/frame/",
      "blogger.com/share-post",
    ]
    if bloggerURLSignals.contains(where: lowered.contains) || lowered.contains("blogthis!") {
      return true
    }
    guard line.count <= 180 else { return false }
    let exactPattern = "^(?:\\[|\\]|首页|主页|登录|注册|订阅|分享|打印|返回顶部|上一篇|下一篇|目录|菜单|搜索|关闭|同意|接受全部|拒绝|广告|没有评论[：:]?|发表评论|较新的博文|较早的博文|搜索此博客|博客归档|供稿人|博文评论(?:\\s*\\(Atom\\))?|近30天最高点击率|advertisement|sign in|log in|subscribe|share|print|back to top|menu|search|close|email this|post a comment|newer post|older post|blog archive|contributors)$"
    if line.range(of: exactPattern, options: [.regularExpression, .caseInsensitive]) != nil {
      return true
    }
    if ["隐私设置", "接受所有", "同意并继续"].contains(where: lowered.contains) {
      return true
    }
    let mentionsCookie = lowered.contains("cookie")
    let consentSignals = ["accept", "consent", "privacy settings", "manage", "we use"]
    return mentionsCookie && consentSignals.contains(where: lowered.contains)
  }

  private func trimmingTrailingBloggerInterfaceNoise(from line: String) -> String {
    guard !line.isEmpty else { return "" }
    let markers = [
      "![](https://resources.blogblog.com/",
      "通过电子邮件发送blogthis!",
      "通过电子邮件发送 blogthis!",
      "没有评论:",
      "没有评论：",
      "https://www.blogger.com/comment/frame/",
      "https://www.blogger.com/share-post",
      "较新的博文",
      "较早的博文",
      "订阅：帖子评论",
      "订阅: 帖子评论",
      "[主页](",
      "[首页](",
      "博文评论 (atom)",
      "博文评论(atom)",
      "订阅：博文评论",
      "订阅: 博文评论",
      "email thisblogthis!",
      "email this blogthis!",
      "post a comment",
      "newer post",
      "older post",
    ]
    var earliestIndex: String.Index?
    for marker in markers {
      guard let range = line.range(of: marker, options: [.caseInsensitive]) else { continue }
      if let currentEarliest = earliestIndex {
        if range.lowerBound < currentEarliest {
          earliestIndex = range.lowerBound
        }
      } else {
        earliestIndex = range.lowerBound
      }
    }
    guard let earliestIndex else { return line }
    return String(line[..<earliestIndex]).trimmedForPublishing
  }

  private func sections(from text: String) -> [KnowledgeExtractedSection] {
    guard !text.isEmpty else { return [] }
    var sections: [KnowledgeExtractedSection] = []
    var headingStack: [String] = []
    var currentHeadingPath: String?
    var buffer: [String] = []

    func flush() {
      let body = buffer.joined(separator: "\n").trimmedForPublishing
      if !body.isEmpty {
        sections.append(KnowledgeExtractedSection(headingPath: currentHeadingPath, text: body))
      }
      buffer.removeAll(keepingCapacity: true)
    }

    for line in text.components(separatedBy: "\n") {
      let headingPrefix = line.prefix { $0 == "#" }
      let remainder = line.dropFirst(headingPrefix.count)
      if (1...6).contains(headingPrefix.count),
         remainder.first?.isWhitespace == true {
        flush()
        let level = headingPrefix.count
        let heading = String(remainder).trimmedForPublishing
        if headingStack.count >= level {
          headingStack.removeSubrange((level - 1)..<headingStack.count)
        }
        while headingStack.count < level - 1 { headingStack.append("") }
        headingStack.append(heading)
        currentHeadingPath = headingStack.filter { !$0.isEmpty }.joined(separator: " › ")
      } else {
        buffer.append(line)
      }
    }
    flush()
    return sections
  }

  private func firstCapture(in source: String, pattern: String) -> String? {
    captures(in: source, pattern: pattern, captureIndex: 1).first
  }

  private func captures(in source: String, pattern: String, captureIndex: Int) -> [String] {
    guard let expression = try? NSRegularExpression(
      pattern: pattern,
      options: [.caseInsensitive]
    ) else { return [] }
    let range = NSRange(source.startIndex..<source.endIndex, in: source)
    return expression.matches(in: source, range: range).compactMap { match in
      guard captureIndex < match.numberOfRanges,
            let captureRange = Range(match.range(at: captureIndex), in: source) else { return nil }
      return String(source[captureRange])
    }
  }

  private func visibleCharacterCount(_ html: String) -> Int {
    normalizedInline(decodeHTMLEntities(linearStripTags(html))).count
  }

  private func normalizedInline(_ value: String) -> String {
    value
      .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
      .trimmedForPublishing
  }
}
