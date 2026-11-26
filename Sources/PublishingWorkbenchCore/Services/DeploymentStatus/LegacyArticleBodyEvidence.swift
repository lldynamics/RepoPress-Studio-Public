import Foundation

/// Conservative body evidence for pages created before source-digest markers existed.
///
/// This only recognizes the legacy site's exact article/body structure and plain-text
/// Markdown paragraphs. A match proves body equality, not source-document identity.
enum LegacyArticleBodyEvidence {
  static func verifies(html: String, markdownBody: String) -> Bool {
    guard let expectedParagraphs = plainTextParagraphs(in: markdownBody),
      let document = LegacyHTMLDocument(html: html),
      let observedParagraphs = document.articleBodyParagraphs()
    else { return false }

    return observedParagraphs == expectedParagraphs
  }

  private static func plainTextParagraphs(in markdown: String) -> [String]? {
    let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
    guard !normalized.contains("\r") else { return nil }

    var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    while lines.first == "" { lines.removeFirst() }
    while lines.last == "" { lines.removeLast() }
    guard !lines.isEmpty else { return nil }

    var paragraphs: [String] = []
    var separatorSeen = true
    for line in lines {
      if line.isEmpty {
        separatorSeen = true
        continue
      }
      guard separatorSeen, isPlainText(line) else { return nil }
      paragraphs.append(line)
      separatorSeen = false
    }
    return paragraphs.isEmpty ? nil : paragraphs
  }

  private static func isPlainText(_ line: String) -> Bool {
    guard line == line.trimmingCharacters(in: .whitespaces), !line.contains("\t") else {
      return false
    }

    // These delimiters can create inline Markdown or raw HTML. Rejecting literal uses
    // is intentional: unsupported input must remain unverified.
    let unsupportedInlineDelimiters = ["\\", "`", "*", "_", "~", "[", "]", "<", ">", "|"]
    guard !unsupportedInlineDelimiters.contains(where: line.contains) else { return false }

    let unsupportedPrefixes = ["#", "- ", "+ ", ">", "!", "    "]
    guard !unsupportedPrefixes.contains(where: line.hasPrefix) else { return false }
    if line.count >= 3, line.allSatisfy({ $0 == "-" }) { return false }

    if let firstSpace = line.firstIndex(of: " ") {
      let prefix = line[..<firstSpace]
      if let delimiter = prefix.last, delimiter == "." || delimiter == ")",
        !prefix.dropLast().isEmpty,
        prefix.dropLast().allSatisfy(\.isNumber)
      {
        return false
      }
    }
    return true
  }
}

private struct LegacyHTMLDocument {
  private struct Tag {
    struct Attribute {
      let name: String
      let value: String?
    }

    let name: String
    let isClosing: Bool
    let isSelfClosing: Bool
    let attributes: [Attribute]
    let range: Range<Int>
  }

  private let bytes: [UInt8]
  private let tags: [Tag]

  init?(html: String) {
    bytes = Array(html.utf8)
    guard let tags = Self.scanTags(in: bytes) else { return nil }
    self.tags = tags
  }

  func articleBodyParagraphs() -> [String]? {
    let articleOpenings = tags.indices.filter { index in
      let tag = tags[index]
      return tag.name == "article" && !tag.isClosing
    }
    let articleClosings = tags.indices.filter { index in
      let tag = tags[index]
      return tag.name == "article" && tag.isClosing
    }
    guard articleOpenings.count == 1, articleClosings.count == 1,
      let articleStart = articleOpenings.first,
      let articleEnd = articleClosings.first,
      articleStart < articleEnd,
      isLegacyArticleStart(tags[articleStart]),
      tags[articleEnd].attributes.isEmpty,
      !tags[articleEnd].isSelfClosing,
      !hasHiddenAncestor(before: articleStart)
    else { return nil }

    let insideArticle = tags.index(after: articleStart)..<articleEnd
    let headerOpenings = insideArticle.filter { index in
      tags[index].name == "header" && !tags[index].isClosing
    }
    let headerClosings = insideArticle.filter { index in
      tags[index].name == "header" && tags[index].isClosing
    }
    guard headerOpenings.count == 1, headerClosings.count == 1,
      let headerStart = headerOpenings.first,
      let headerEnd = headerClosings.first,
      headerStart == tags.index(after: articleStart),
      headerStart < headerEnd,
      tags[headerStart].attributes.isEmpty,
      !tags[headerStart].isSelfClosing,
      tags[headerEnd].attributes.isEmpty,
      !tags[headerEnd].isSelfClosing,
      whitespaceOnly(tags[articleStart].range.upperBound..<tags[headerStart].range.lowerBound)
    else { return nil }

    let shareBoundaries = insideArticle.filter { isPostShareBoundary(tags[$0]) }
    guard shareBoundaries.count == 1, let shareStart = shareBoundaries.first,
      headerEnd < shareStart,
      !insideArticle.contains(where: { index in
        index > shareStart && tags[index].name == "p"
      })
    else { return nil }

    let bodyRange = tags[headerEnd].range.upperBound..<tags[shareStart].range.lowerBound
    let bodyTags = tags.indices.filter { index in
      let location = tags[index].range.lowerBound
      return bodyRange.contains(location)
    }
    return paragraphs(in: bodyRange, tagsAt: bodyTags)
  }

  private func isLegacyArticleStart(_ tag: Tag) -> Bool {
    guard !tag.isClosing, !tag.isSelfClosing, tag.attributes.count == 1 else { return false }
    return tag.attributes[0].name == "data-reading-progress-article"
      && tag.attributes[0].value == nil
  }

  private func isPostShareBoundary(_ tag: Tag) -> Bool {
    guard tag.name == "div", !tag.isClosing, !tag.isSelfClosing,
      tag.attributes.count == 1,
      tag.attributes[0].name == "class",
      let value = tag.attributes[0].value
    else { return false }
    return value.split(whereSeparator: \Character.isWhitespace).map(String.init)
      == ["post-share", "s"]
  }

  private func hasHiddenAncestor(before articleIndex: Int) -> Bool {
    var ancestors: [Tag] = []
    for tag in tags[..<articleIndex] {
      if tag.isClosing {
        guard let matching = ancestors.lastIndex(where: { $0.name == tag.name }) else { continue }
        ancestors.removeSubrange(matching...)
      } else if !tag.isSelfClosing, !Self.voidElements.contains(tag.name) {
        ancestors.append(tag)
      }
    }
    return ancestors.contains { tag in
      tag.attributes.contains { attribute in
        switch attribute.name {
        case "hidden", "inert", "style":
          return true
        case "aria-hidden":
          return attribute.value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            != "false"
        default:
          return false
        }
      }
    }
  }

  private func paragraphs(in range: Range<Int>, tagsAt indices: [Int]) -> [String]? {
    var cursor = range.lowerBound
    var paragraphStart: Int?
    var paragraphs: [String] = []

    for index in indices {
      let tag = tags[index]
      guard tag.name == "p", tag.attributes.isEmpty, !tag.isSelfClosing else { return nil }

      if let start = paragraphStart {
        guard !tag.isClosing else {
          guard let paragraph = paragraphText(in: start..<tag.range.lowerBound) else { return nil }
          paragraphs.append(paragraph)
          paragraphStart = nil
          cursor = tag.range.upperBound
          continue
        }
        guard let paragraph = paragraphText(in: start..<tag.range.lowerBound) else { return nil }
        paragraphs.append(paragraph)
        paragraphStart = tag.range.upperBound
        cursor = tag.range.upperBound
      } else {
        guard !tag.isClosing, whitespaceOnly(cursor..<tag.range.lowerBound) else { return nil }
        paragraphStart = tag.range.upperBound
        cursor = tag.range.upperBound
      }
    }

    if let start = paragraphStart {
      guard let paragraph = paragraphText(in: start..<range.upperBound) else { return nil }
      paragraphs.append(paragraph)
    } else if !whitespaceOnly(cursor..<range.upperBound) {
      return nil
    }
    return paragraphs.isEmpty ? nil : paragraphs
  }

  private func paragraphText(in range: Range<Int>) -> String? {
    let raw = String(decoding: bytes[range], as: UTF8.self)
    guard !raw.isEmpty, !raw.contains("<"), !raw.contains(">") else { return nil }
    return HTMLMetadataScanner.decodeEntities(raw)
  }

  private func whitespaceOnly(_ range: Range<Int>) -> Bool {
    bytes[range].allSatisfy(Self.isSpace)
  }

  private static func scanTags(in bytes: [UInt8]) -> [Tag]? {
    var cursor = 0
    var tags: [Tag] = []
    var templateDepth = 0

    while cursor < bytes.count {
      guard bytes[cursor] == 60 else {
        cursor += 1
        continue
      }
      if bytes[cursor...].starts(with: [60, 33, 45, 45]) {
        guard let end = endOfComment(in: bytes, from: cursor + 4) else { return nil }
        cursor = end
        continue
      }
      if cursor + 1 < bytes.count, [33, 63].contains(bytes[cursor + 1]) {
        guard let end = bytes[(cursor + 2)...].firstIndex(of: 62) else { return nil }
        cursor = end + 1
        continue
      }
      guard let tag = parseTag(in: bytes, from: cursor) else {
        cursor += 1
        continue
      }
      cursor = tag.range.upperBound

      if tag.name == "template" {
        if tag.isClosing {
          guard templateDepth > 0 else {
            tags.append(tag)
            continue
          }
          templateDepth -= 1
          if templateDepth == 0 { tags.append(tag) }
        } else if !tag.isSelfClosing {
          if templateDepth == 0 { tags.append(tag) }
          templateDepth += 1
        }
        continue
      }

      if !tag.isClosing, !tag.isSelfClosing,
        ["script", "style", "textarea", "title", "noscript"].contains(tag.name)
      {
        if templateDepth == 0 { tags.append(tag) }
        guard
          let closingStart = rawTextClosingTag(
            in: bytes, from: cursor, named: tag.name),
          let closing = parseTag(in: bytes, from: closingStart),
          closing.isClosing, closing.name == tag.name
        else { return nil }
        if templateDepth == 0 { tags.append(closing) }
        cursor = closing.range.upperBound
        continue
      }

      if templateDepth == 0 { tags.append(tag) }
    }
    guard templateDepth == 0 else { return nil }
    return tags
  }

  private static func parseTag(in bytes: [UInt8], from start: Int) -> Tag? {
    guard start < bytes.count, bytes[start] == 60 else { return nil }
    var cursor = start + 1
    let isClosing = cursor < bytes.count && bytes[cursor] == 47
    if isClosing { cursor += 1 }

    let nameStart = cursor
    while cursor < bytes.count, isName(bytes[cursor]) { cursor += 1 }
    guard cursor > nameStart,
      cursor < bytes.count,
      isSpace(bytes[cursor]) || bytes[cursor] == 47 || bytes[cursor] == 62
    else { return nil }
    let name = String(decoding: bytes[nameStart..<cursor], as: UTF8.self).lowercased()

    var attributes: [Tag.Attribute] = []
    var names: Set<String> = []
    var isSelfClosing = false
    var foundEnd = false
    while cursor < bytes.count {
      while cursor < bytes.count, isSpace(bytes[cursor]) { cursor += 1 }
      guard cursor < bytes.count else { return nil }
      if bytes[cursor] == 62 {
        cursor += 1
        foundEnd = true
        break
      }
      if bytes[cursor] == 47 {
        isSelfClosing = true
        cursor += 1
        while cursor < bytes.count, isSpace(bytes[cursor]) { cursor += 1 }
        guard cursor < bytes.count, bytes[cursor] == 62 else { return nil }
        cursor += 1
        foundEnd = true
        break
      }
      guard !isClosing else { return nil }

      let attributeStart = cursor
      while cursor < bytes.count, isAttributeName(bytes[cursor]) { cursor += 1 }
      guard cursor > attributeStart else { return nil }
      let attributeName = String(decoding: bytes[attributeStart..<cursor], as: UTF8.self)
        .lowercased()
      guard names.insert(attributeName).inserted else { return nil }
      while cursor < bytes.count, isSpace(bytes[cursor]) { cursor += 1 }

      var value: String?
      if cursor < bytes.count, bytes[cursor] == 61 {
        cursor += 1
        while cursor < bytes.count, isSpace(bytes[cursor]) { cursor += 1 }
        guard cursor < bytes.count else { return nil }
        let valueStart: Int
        let valueEnd: Int
        if bytes[cursor] == 34 || bytes[cursor] == 39 {
          let quote = bytes[cursor]
          cursor += 1
          valueStart = cursor
          guard let end = bytes[cursor...].firstIndex(of: quote) else { return nil }
          valueEnd = end
          cursor = end + 1
        } else {
          valueStart = cursor
          while cursor < bytes.count, !isSpace(bytes[cursor]), bytes[cursor] != 62 {
            cursor += 1
          }
          valueEnd = cursor
          guard valueEnd > valueStart else { return nil }
        }
        value = HTMLMetadataScanner.decodeEntities(
          String(decoding: bytes[valueStart..<valueEnd], as: UTF8.self))
      }
      attributes.append(Tag.Attribute(name: attributeName, value: value))
    }
    guard foundEnd else { return nil }

    return Tag(
      name: name, isClosing: isClosing, isSelfClosing: isSelfClosing, attributes: attributes,
      range: start..<cursor)
  }

  private static func rawTextClosingTag(in bytes: [UInt8], from start: Int, named name: String)
    -> Int?
  {
    let ending = Array(("</" + name).utf8)
    var cursor = start
    while cursor + ending.count < bytes.count {
      if bytes[cursor] == 60,
        ending.indices.allSatisfy({ index in
          let byte = bytes[cursor + index]
          return ((65...90).contains(byte) ? byte + 32 : byte) == ending[index]
        })
      {
        let delimiter = bytes[cursor + ending.count]
        if isSpace(delimiter) || delimiter == 47 || delimiter == 62 { return cursor }
      }
      cursor += 1
    }
    return nil
  }

  private static func endOfComment(in bytes: [UInt8], from start: Int) -> Int? {
    var cursor = start
    while cursor + 2 < bytes.count {
      if bytes[cursor...].starts(with: [45, 45, 62]) { return cursor + 3 }
      cursor += 1
    }
    return nil
  }

  private static func isSpace(_ byte: UInt8) -> Bool {
    [9, 10, 12, 13, 32].contains(byte)
  }

  private static func isName(_ byte: UInt8) -> Bool {
    (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45
      || byte == 58
  }

  private static func isAttributeName(_ byte: UInt8) -> Bool {
    !isSpace(byte) && ![0, 34, 39, 47, 60, 61, 62].contains(byte)
  }

  private static let voidElements: Set<String> = [
    "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param",
    "source", "track", "wbr",
  ]
}
