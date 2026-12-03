import Foundation

/// A lossless projection of the standalone figures understood by Jinfang's
/// engine/markdown.mjs. Images occupy source slots; prose never moves with them.
public struct JinfangGalleryDocument: Sendable {
  public enum EditError: Error, Equatable {
    case sourceChanged
    case invalidOrder
    case unsupportedCaption
    case unsupportedImage
  }

  public struct Image: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let source: String
    public let alt: String
    public var caption: String
    private let originalCaption: String
    private let line: String
    private let captionRange: NSRange?
    private let insertionOffset: Int
    private let quote: String
    private let isShortcode: Bool

    fileprivate init(
      source: String, alt: String, caption: String, line: String,
      captionRange: NSRange?, insertionOffset: Int, quote: String, isShortcode: Bool
    ) {
      id = UUID()
      self.source = source
      self.alt = alt
      self.caption = caption
      originalCaption = caption
      self.line = line
      self.captionRange = captionRange
      self.insertionOffset = insertionOffset
      self.quote = quote
      self.isShortcode = isShortcode
    }

    fileprivate func rendered() throws -> String {
      if caption.utf8.elementsEqual(originalCaption.utf8) { return line }
      guard !caption.contains(where: { $0.isNewline || $0 == "\0" }),
        !caption.contains(quote), !(isShortcode && caption.contains(")")),
        // An empty shortcode caption falls back to alt in the site engine.
        !(isShortcode && caption.isEmpty && !alt.isEmpty)
      else { throw EditError.unsupportedCaption }
      let raw = line as NSString
      if let captionRange {
        return raw.replacingCharacters(in: captionRange, with: caption)
      }
      guard !caption.isEmpty else { return line }
      let attribute = isShortcode ? ", caption=\"\(caption)\"" : " \"\(caption)\""
      return raw.replacingCharacters(
        in: NSRange(location: insertionOffset, length: 0), with: attribute)
    }
  }

  public let source: String
  public let images: [Image]
  private let slots: [NSRange]
  private let newline: String

  private static let fenceRegex = compiledRegex(#"^ {0,3}(`{3,}|~{3,})"#)
  private static let markdownImageRegex = compiledRegex(
    #"^\s*!\[([^\]]*)\]\((<[^>\n]+>|[^\s)]+)(?:\s+"([^"]*)")?\)\s*$"#
  )
  private static let shortcodeRegex = compiledRegex(#"^\s*\{\{\s*image\(([^)]*)\)\s*\}\}\s*$"#)
  private static let shortcodeAttributeRegex = compiledRegex(
    #"([A-Za-z_][A-Za-z0-9_-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')"#
  )

  private static func compiledRegex(_ pattern: String) -> NSRegularExpression? {
    do {
      return try NSRegularExpression(pattern: pattern)
    } catch {
      return nil
    }
  }

  public init(source: String) {
    self.source = source
    newline = source.contains("\r\n") ? "\r\n" : "\n"
    let scanned = Self.scanImages(in: source, limit: nil)
    self.images = scanned.images
    self.slots = scanned.slots
  }

  public static func hasMinimumImages(_ minimum: Int = 2, in source: String) -> Bool {
    guard minimum > 0 else { return true }
    return scanImages(in: source, limit: minimum).images.count >= minimum
  }

  private static func scanImages(
    in source: String,
    limit: Int?
  ) -> (images: [Image], slots: [NSRange]) {
    let raw = source as NSString
    var images: [Image] = []
    var slots: [NSRange] = []
    var offset = 0
    var fence: (Character, Int)?
    var frontMatter: String?
    var comment = false
    var math = false
    var html = false
    while offset < raw.length {
      var start = 0
      var end = 0
      var contentsEnd = 0
      raw.getLineStart(
        &start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
      let range = NSRange(location: start, length: contentsEnd - start)
      let line = raw.substring(with: range)
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      defer { offset = end }
      if start == 0,
        ["+++", "---"].contains(trimmed.replacingOccurrences(of: "\u{FEFF}", with: ""))
      {
        frontMatter = trimmed.replacingOccurrences(of: "\u{FEFF}", with: "")
        continue
      }
      if let delimiter = frontMatter {
        if trimmed == delimiter { frontMatter = nil }
        continue
      }
      if let current = fence {
        if trimmed.allSatisfy({ $0 == current.0 }), trimmed.count >= current.1 { fence = nil }
        continue
      }
      if let match = match(fenceRegex, in: line) {
        let marker = (line as NSString).substring(with: match.range(at: 1))
        let info = (line as NSString).substring(from: NSMaxRange(match.range))
        if let character = marker.first, character != "`" || !info.contains("`") {
          fence = (character, marker.count)
        }
        continue
      }
      if comment || trimmed.contains("<!--") {
        comment = !trimmed.contains("-->")
        continue
      }
      if trimmed == "$$" {
        math.toggle()
        continue
      }
      if math { continue }
      if html {
        if trimmed.isEmpty { html = false }
        continue
      }
      if trimmed.hasPrefix("<"), !trimmed.hasPrefix("<http") {
        html = true
        continue
      }
      guard let image = parse(line) else { continue }
      images.append(image)
      slots.append(range)
      if let limit, images.count >= limit { break }
    }
    return (images, slots)
  }

  /// Imported images use the same standalone Markdown form as the normal editor.
  public static func importedImage(source: String, alt: String = "") throws -> Image {
    guard !source.isEmpty,
      !source.contains(where: { $0.isWhitespace || $0 == ")" || $0 == "<" || $0 == ">" }),
      !alt.contains(where: { $0.isNewline || $0 == "]" })
    else { throw EditError.unsupportedImage }
    guard let image = parse("![\(alt)](\(source))") else { throw EditError.unsupportedImage }
    return image
  }

  public func replacing(images ordered: [Image], currentSource: String) throws -> String {
    guard source.utf8.elementsEqual(currentSource.utf8) else { throw EditError.sourceChanged }
    let originalIDs = Set(images.map(\.id))
    let orderedIDs = ordered.map(\.id)
    guard ordered.count >= images.count, Set(orderedIDs).count == ordered.count,
      originalIDs.isSubset(of: Set(orderedIDs))
    else { throw EditError.invalidOrder }
    let lines = try ordered.map { try $0.rendered() }
    guard !slots.isEmpty else {
      guard !lines.isEmpty else { return source }
      return source + (source.isEmpty || source.last?.isNewline == true ? "" : newline)
        + lines.joined(separator: newline) + newline
    }
    let result = NSMutableString(string: source)
    for index in slots.indices.reversed() {
      var replacement = lines[index]
      if index == slots.count - 1, lines.count > slots.count {
        replacement += newline + lines.dropFirst(slots.count).joined(separator: newline)
      }
      result.replaceCharacters(in: slots[index], with: replacement)
    }
    return result as String
  }

  private static func parse(_ line: String) -> Image? {
    let raw = line as NSString
    if let match = match(markdownImageRegex, in: line) {
      var source = raw.substring(with: match.range(at: 2))
      if source.hasPrefix("<"), source.hasSuffix(">") {
        source = String(source.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
      }
      let captionRange = match.range(at: 3)
      return Image(
        source: source, alt: raw.substring(with: match.range(at: 1)),
        caption: captionRange.location == NSNotFound ? "" : raw.substring(with: captionRange),
        line: line, captionRange: captionRange.location == NSNotFound ? nil : captionRange,
        insertionOffset: NSMaxRange(match.range(at: 2)), quote: "\"", isShortcode: false
      )
    }
    guard let shortcode = match(shortcodeRegex, in: line),
      let attributes = shortcodeAttributeRegex
    else {
      return nil
    }
    let parameters = shortcode.range(at: 1)
    var values: [String: (String, NSRange, String)] = [:]
    for attribute in attributes.matches(in: line, range: parameters) {
      let valueRange =
        attribute.range(at: 2).location == NSNotFound
        ? attribute.range(at: 3) : attribute.range(at: 2)
      values[raw.substring(with: attribute.range(at: 1))] = (
        raw.substring(with: valueRange), valueRange,
        attribute.range(at: 2).location == NSNotFound ? "'" : "\""
      )
    }
    guard let source = values["src"]?.0, !source.isEmpty else { return nil }
    let alt = values["alt"]?.0 ?? ""
    let caption = values["caption"]
    return Image(
      source: source, alt: alt, caption: caption.flatMap { $0.0.isEmpty ? nil : $0.0 } ?? alt,
      line: line, captionRange: caption?.1, insertionOffset: NSMaxRange(parameters),
      quote: caption?.2 ?? "\"", isShortcode: true
    )
  }

  private static func match(
    _ regex: NSRegularExpression?, in value: String
  ) -> NSTextCheckingResult? {
    regex?.firstMatch(in: value, range: NSRange(location: 0, length: (value as NSString).length))
  }
}
