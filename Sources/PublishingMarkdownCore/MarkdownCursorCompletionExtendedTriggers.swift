import Foundation

public struct MarkdownCompletionHeading: Equatable, Sendable {
  public var title: String
  public var anchor: String
  public var level: Int

  public init(title: String, anchor: String, level: Int = 2) {
    self.title = title
    self.anchor = anchor
    self.level = level
  }
}

/// The library version used to render a suggestion and any text it actually quotes.
public struct MarkdownCompletionKnowledgeReference: Equatable, Sendable {
  public let documentID: UUID
  public let revisionID: UUID
  public let quotedExcerpt: String?
}

public struct MarkdownCompletionKnowledgeItem: Equatable, Sendable {
  public var id: UUID
  public var title: String
  public var subtitle: String
  public var replacement: String

  private let revisionID: UUID?
  private let quotedExcerpt: String?

  public init(
    id: UUID, title: String, subtitle: String, replacement: String,
    revisionID: UUID? = nil, quotedExcerpt: String? = nil
  ) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.replacement = replacement
    self.revisionID = revisionID
    self.quotedExcerpt = quotedExcerpt
  }

  var reference: MarkdownCompletionKnowledgeReference? {
    revisionID.map { revisionID in
      MarkdownCompletionKnowledgeReference(
        documentID: id, revisionID: revisionID, quotedExcerpt: quotedExcerpt)
    }
  }
}

public struct MarkdownCompletionKnowledgeMatches {
  let items: [MarkdownCompletionKnowledgeItem]
  let totalCount: Int

  /// A nil title excludes a document. Ties preserve input order, and only
  /// visible matches need a formatted citation.
  public init<Document>(
    in documents: [Document], query: String, limit: Int,
    title: (Document) -> String?, source: (Document) -> String,
    isMoreRecent: (Document, Document) -> Bool = { _, _ in false },
    makeItem: (Document) -> MarkdownCompletionKnowledgeItem
  ) {
    let query = MarkdownCompletionCache.normalized(query)
    var exactTitles: [Document] = []
    var otherMatches: [Document] = []
    var count = 0

    func keepMostRecent(_ document: Document, in matches: inout [Document]) {
      if let last = matches.last, isMoreRecent(document, last) {
        if matches.count == limit { matches.removeLast() }
        let index = matches.firstIndex { isMoreRecent(document, $0) } ?? matches.endIndex
        matches.insert(document, at: index)
      } else if matches.count < limit {
        matches.append(document)
      }
    }

    for document in documents {
      guard let title = title(document) else { continue }
      let normalizedTitle = query.isEmpty ? "" : MarkdownCompletionCache.normalized(title)
      if !query.isEmpty && normalizedTitle == query {
        keepMostRecent(document, in: &exactTitles)
      } else if query.isEmpty || normalizedTitle.contains(query)
        || MarkdownCompletionCache.normalized(source(document)).contains(query)
      {
        keepMostRecent(document, in: &otherMatches)
      } else {
        continue
      }
      count += 1
    }
    totalCount = count
    items = (exactTitles + otherMatches).prefix(max(0, limit)).map(makeItem)
  }
}

public struct MarkdownCompletionAsset: Equatable, Sendable {
  public var path: String
  public var displayName: String
  public var altText: String

  public init(path: String, displayName: String, altText: String = "") {
    self.path = path
    self.displayName = displayName
    self.altText = altText
  }
}

extension MarkdownCursorCompletionService {
  /// Extracts ATX headings (`#` .. `######`) outside fenced code blocks with GitHub/Hugo-style anchor slugs.
  public static func extractHeadings(in markdown: String) -> [MarkdownCompletionHeading] {
    guard !markdown.isEmpty else { return [] }
    let lines = markdown.components(separatedBy: .newlines)
    var results: [MarkdownCompletionHeading] = []
    var activeFence: (marker: Character, count: Int)?
    var anchorCounts: [String: Int] = [:]

    for rawLine in lines {
      var spaceCount = 0
      var idx = rawLine.startIndex
      while idx < rawLine.endIndex, rawLine[idx] == " ", spaceCount < 4 {
        spaceCount += 1
        idx = rawLine.index(after: idx)
      }
      if spaceCount < 4, idx < rawLine.endIndex {
        let ch = rawLine[idx]
        if ch == "`" || ch == "~" {
          var count = 0
          var scan = idx
          while scan < rawLine.endIndex, rawLine[scan] == ch {
            count += 1
            scan = rawLine.index(after: scan)
          }
          if count >= 3 {
            let rest = rawLine[scan...]
            if let current = activeFence {
              if current.marker == ch, count >= current.count,
                rest.allSatisfy({ $0 == " " || $0 == "\t" })
              {
                activeFence = nil
                continue
              }
            } else if ch != "`" || !rest.contains("`") {
              activeFence = (ch, count)
              continue
            }
          }
        }
      }
      guard activeFence == nil else { continue }

      guard spaceCount < 4, idx < rawLine.endIndex, rawLine[idx] == "#" else { continue }
      var level = 0
      while idx < rawLine.endIndex, rawLine[idx] == "#", level < 7 {
        level += 1
        idx = rawLine.index(after: idx)
      }
      guard (1...6).contains(level), idx < rawLine.endIndex,
        rawLine[idx] == " " || rawLine[idx] == "\t"
      else {
        continue
      }
      let title = String(rawLine[idx...]).trimmingCharacters(in: .whitespaces)
        .replacingOccurrences(of: #"[ \t]+#+[ \t]*$"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
      guard !title.isEmpty else { continue }
      let baseSlug = headingAnchorSlug(for: title)
      guard !baseSlug.isEmpty else { continue }
      let occurrence = anchorCounts[baseSlug, default: 0]
      anchorCounts[baseSlug] = occurrence + 1
      let finalSlug = occurrence == 0 ? baseSlug : "\(baseSlug)-\(occurrence)"
      results.append(MarkdownCompletionHeading(title: title, anchor: finalSlug, level: level))
    }
    return results
  }

  public static func headingAnchorSlug(for title: String) -> String {
    let lowered = title.lowercased()
    var slug = ""
    var previousWasHyphen = false
    for scalar in lowered.unicodeScalars {
      if CharacterSet.alphanumerics.contains(scalar) || scalar.properties.isIdeographic {
        slug.unicodeScalars.append(scalar)
        previousWasHyphen = false
      } else if scalar == "-" || scalar == "_" || CharacterSet.whitespaces.contains(scalar) {
        if !slug.isEmpty, !previousWasHyphen {
          slug.append("-")
          previousWasHyphen = true
        }
      }
    }
    while slug.last == "-" {
      slug.removeLast()
    }
    return slug
  }

  /// Resolves structural prefix length (indentation, blockquotes `>`, list/task markers) before `/`.
  public static func slashTriggerOffsetInLine(_ linePrefix: String) -> Int? {
    let ns = linePrefix as NSString
    var cursor = 0
    while cursor < ns.length {
      while cursor < ns.length, ns.character(at: cursor) == 32 || ns.character(at: cursor) == 9 {
        cursor += 1
      }
      guard cursor < ns.length else { return nil }
      let ch = ns.character(at: cursor)
      if ch == 47 {  // '/'
        return cursor
      }
      if ch == 62 {  // '>' blockquote marker
        cursor += 1
        continue
      }
      // Unordered list `- `, `* `, `+ ` (and task list `- [ ] ` / `- [x] `)
      if ch == 45 || ch == 42 || ch == 43,
        cursor + 1 < ns.length,
        ns.character(at: cursor + 1) == 32 || ns.character(at: cursor + 1) == 9
      {
        cursor += 2
        while cursor < ns.length, ns.character(at: cursor) == 32 || ns.character(at: cursor) == 9 {
          cursor += 1
        }
        if cursor + 3 < ns.length,
          ns.character(at: cursor) == 91,
          ns.character(at: cursor + 1) == 32 || ns.character(at: cursor + 1) == 120
            || ns.character(at: cursor + 1) == 88,
          ns.character(at: cursor + 2) == 93,
          ns.character(at: cursor + 3) == 32 || ns.character(at: cursor + 3) == 9
        {
          cursor += 4
        }
        while cursor < ns.length, ns.character(at: cursor) == 32 || ns.character(at: cursor) == 9 {
          cursor += 1
        }
        return cursor < ns.length && ns.character(at: cursor) == 47 ? cursor : nil
      }
      // Ordered list `1. ` or `1) `
      if ch >= 48, ch <= 57 {
        var digitEnd = cursor + 1
        while digitEnd < ns.length, ns.character(at: digitEnd) >= 48,
          ns.character(at: digitEnd) <= 57
        {
          digitEnd += 1
        }
        if digitEnd + 1 < ns.length,
          ns.character(at: digitEnd) == 46 || ns.character(at: digitEnd) == 41,
          ns.character(at: digitEnd + 1) == 32 || ns.character(at: digitEnd + 1) == 9
        {
          cursor = digitEnd + 2
          while cursor < ns.length, ns.character(at: cursor) == 32 || ns.character(at: cursor) == 9
          {
            cursor += 1
          }
          return cursor < ns.length && ns.character(at: cursor) == 47 ? cursor : nil
        }
      }
      return nil
    }
    return nil
  }

  func knowledgeReferenceCompletion(
    in markdown: String,
    cursor: Int,
    limit: Int?,
    lookup: (String, Int) -> MarkdownCompletionKnowledgeMatches
  ) -> MarkdownCompletionContext? {
    let source = markdown as NSString
    let lineRange = source.lineRange(for: NSRange(location: cursor, length: 0))
    let prefix =
      source.substring(
        with: NSRange(location: lineRange.location, length: cursor - lineRange.location)
      ) as NSString
    let atRange = prefix.range(of: "@", options: .backwards)
    guard atRange.location != NSNotFound else { return nil }

    // Reject email-like tokens such as `name@example.com`.
    if atRange.location > 0 {
      let prev = prefix.character(at: atRange.location - 1)
      if let scalar = UnicodeScalar(prev),
        CharacterSet.alphanumerics.contains(scalar) || prev == 46 || prev == 95 || prev == 45
      {
        return nil
      }
    }

    let query = prefix.substring(from: NSMaxRange(atRange))
    guard !query.contains(where: \.isWhitespace) else { return nil }
    let triggerRange = NSRange(
      location: lineRange.location + atRange.location,
      length: cursor - (lineRange.location + atRange.location)
    )
    let expected = source.substring(with: triggerRange)
    let matches = lookup(query, max(1, limit ?? 12))
    guard !matches.items.isEmpty else { return nil }

    let candidates = matches.items.map { item in
      MarkdownCompletionCandidate(
        id: "knowledge-\(item.id.uuidString)",
        kind: .knowledgeReference,
        title: item.title,
        detail: item.subtitle,
        replacementRange: triggerRange,
        expectedText: expected,
        replacement: item.replacement,
        selectedRangeAfterApplying: NSRange(
          location: triggerRange.location + (item.replacement as NSString).length,
          length: 0
        ),
        knowledgeReference: item.reference
      )
    }
    return MarkdownCompletionContext(
      kind: .knowledgeReference,
      query: query,
      triggerRange: triggerRange,
      candidates: candidates,
      totalCandidateCount: matches.totalCount
    )
  }

  func assetPathCompletion(
    in markdown: String,
    cursor: Int,
    assets: [MarkdownCompletionAsset],
    limit: Int?
  ) -> MarkdownCompletionContext? {
    guard !assets.isEmpty else { return nil }
    let source = markdown as NSString
    let lineRange = source.lineRange(for: NSRange(location: cursor, length: 0))
    let prefix =
      source.substring(
        with: NSRange(location: lineRange.location, length: cursor - lineRange.location)
      ) as NSString
    let openParen = prefix.range(of: "](", options: .backwards)
    guard openParen.location != NSNotFound else { return nil }

    let beforeCloseBracket = prefix.substring(to: openParen.location)
    guard let openBracketIndex = beforeCloseBracket.lastIndex(of: "[") else { return nil }
    let isImageSyntax =
      openBracketIndex > beforeCloseBracket.startIndex
      && beforeCloseBracket[beforeCloseBracket.index(before: openBracketIndex)] == "!"

    let query = prefix.substring(from: NSMaxRange(openParen))
    guard !query.contains(")"), !query.contains(where: \.isNewline) else { return nil }

    // For plain `[label](...)` links, only trigger when typing a relative/local asset path.
    if !isImageSyntax {
      let localPrefixes = ["./", "../", "images/", "assets/", "media/", "/images/", "/assets/"]
      guard localPrefixes.contains(where: { query.lowercased().hasPrefix($0) }) else {
        return nil
      }
    } else {
      let lowered = query.lowercased()
      if lowered.hasPrefix("http://") || lowered.hasPrefix("https://")
        || lowered.hasPrefix("mailto:")
      {
        return nil
      }
    }

    let pathStart = lineRange.location + NSMaxRange(openParen)
    let lineEnd = contentsEnd(in: source, lineRange: lineRange)
    var replaceEnd = cursor
    var consumesClosingParen = false
    while replaceEnd < lineEnd {
      let ch = source.character(at: replaceEnd)
      if ch == 41 {  // ')'
        replaceEnd += 1
        consumesClosingParen = true
        break
      }
      if ch == 32 || ch == 9 { break }
      replaceEnd += 1
    }

    let replacementRange = NSRange(location: pathStart, length: replaceEnd - pathStart)
    let expected = source.substring(with: replacementRange)
    let normalizedQuery = normalizedSearchValue(query.replacingOccurrences(of: "./", with: ""))
    let maxItems = max(1, limit ?? 12)

    let matched = assets.filter { asset in
      normalizedQuery.isEmpty
        || normalizedSearchValue(asset.path).contains(normalizedQuery)
        || normalizedSearchValue(asset.displayName).contains(normalizedQuery)
        || normalizedSearchValue(asset.altText).contains(normalizedQuery)
    }
    guard !matched.isEmpty else { return nil }

    let candidates = matched.prefix(maxItems).map { asset in
      let formattedPath =
        asset.path.contains(" ") ? "<\(asset.path)>" : asset.path
      let replacement = consumesClosingParen ? "\(formattedPath))" : formattedPath
      return MarkdownCompletionCandidate(
        id: "asset-\(asset.path)",
        kind: .assetPath,
        title: asset.displayName,
        detail: asset.path,
        replacementRange: replacementRange,
        expectedText: expected,
        replacement: replacement,
        selectedRangeAfterApplying: NSRange(
          location: replacementRange.location + (replacement as NSString).length,
          length: 0
        )
      )
    }
    return MarkdownCompletionContext(
      kind: .assetPath,
      query: query,
      triggerRange: replacementRange,
      candidates: candidates,
      totalCandidateCount: matched.count
    )
  }

  func slashCommandDefinitions(
    in markdown: String,
    snippets: [MarkdownSnippet]
  ) -> [SlashCommandDefinition] {
    let footnoteID = nextFootnoteIdentifier(in: markdown)
    let builtInDefinitions: [SlashCommandDefinition] = [
      SlashCommandDefinition(
        id: "table",
        command: "表格",
        title: "插入表格",
        aliases: ["table"],
        replacement: "| 列 1 | 列 2 |\n| --- | --- |\n| 内容 | 内容 |",
        selectionToken: "列 1"
      ),
      SlashCommandDefinition(
        id: "code",
        command: "代码",
        title: "插入代码块",
        aliases: ["code"],
        replacement: "```\n\n```",
        caretUTF16Offset: 4
      ),
      SlashCommandDefinition(
        id: "image",
        command: "图片",
        title: "插入图片",
        aliases: ["image"],
        replacement: "![图片说明](images/)",
        selectionToken: "图片说明"
      ),
      SlashCommandDefinition(
        id: "footnote",
        command: "脚注",
        title: "插入脚注",
        aliases: ["footnote"],
        replacement: "[^\(footnoteID)]\n\n[^\(footnoteID)]: ",
        caretUTF16Offset: nil
      ),
    ]

    let snippetDefinitions = snippets.compactMap { snippet -> SlashCommandDefinition? in
      guard let shortcut = MarkdownSnippetLibraryService.normalizedShortcut(snippet.shortcut) else {
        return nil
      }
      return SlashCommandDefinition(
        id: snippet.id,
        command: shortcut,
        title: snippet.title,
        aliases: [],
        replacement: snippet.markdown,
        selectionToken: snippet.selectionToken,
        sourceSnippetID: snippet.id
      )
    }

    var seenCommands = Set<String>()
    return (snippetDefinitions + builtInDefinitions).filter { definition in
      seenCommands.insert(definition.command.lowercased()).inserted
    }
  }

  func nextFootnoteIdentifier(in markdown: String) -> Int {
    let expression: NSRegularExpression
    do {
      expression = try NSRegularExpression(pattern: #"\[\^([0-9]+)\]"#)
    } catch {
      return 1
    }
    let source = markdown as NSString
    let matches = expression.matches(
      in: markdown,
      range: NSRange(location: 0, length: source.length)
    )
    let maximum =
      matches.compactMap { match -> Int? in
        let range = match.range(at: 1)
        guard range.location != NSNotFound else { return nil }
        return Int(source.substring(with: range))
      }
      .max() ?? 0
    let (next, overflow) = maximum.addingReportingOverflow(1)
    return overflow ? 1 : next
  }

  func normalizedSearchValue(_ value: String) -> String {
    value
      .folding(
        options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
        locale: .current
      )
      .lowercased()
  }

  func isInsideCode(in markdown: String, cursor: Int) -> Bool {
    completionCache.codeRanges(in: markdown).allRanges.contains { range in
      cursor >= range.location && cursor < NSMaxRange(range)
    }
  }

  func contentsEnd(in source: NSString, lineRange: NSRange) -> Int {
    var lineStart = 0
    var lineEnd = 0
    var contentsEnd = 0
    source.getLineStart(
      &lineStart,
      end: &lineEnd,
      contentsEnd: &contentsEnd,
      for: lineRange
    )
    return contentsEnd
  }

  struct SlashCommandDefinition {
    var id: String
    var command: String
    var title: String
    var aliases: [String]
    var replacement: String
    var selectionToken: String?
    var caretUTF16Offset: Int?
    var sourceSnippetID: String?

    init(
      id: String,
      command: String,
      title: String,
      aliases: [String],
      replacement: String,
      selectionToken: String? = nil,
      caretUTF16Offset: Int? = nil,
      sourceSnippetID: String? = nil
    ) {
      self.id = id
      self.command = command
      self.title = title
      self.aliases = aliases
      self.replacement = replacement
      self.selectionToken = selectionToken
      self.caretUTF16Offset = caretUTF16Offset
      self.sourceSnippetID = sourceSnippetID
    }

    func selectionRange(in replacement: String) -> NSRange {
      if let selectionToken {
        let range = (replacement as NSString).range(of: selectionToken)
        if range.location != NSNotFound { return range }
      }
      let length = (replacement as NSString).length
      return NSRange(
        location: min(max(0, caretUTF16Offset ?? length), length),
        length: 0
      )
    }
  }
}
