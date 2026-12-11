import Foundation

public enum MarkdownCompletionKind: Equatable, Sendable {
  case slashCommand
  case internalLink
  case codeLanguage
  case knowledgeReference
  case assetPath
}

public struct MarkdownCompletionArticle: Equatable, Sendable {
  public var id: UUID
  public var title: String
  public var slug: String
  public var destination: String
  public var sourceReference: String?
  public var headings: [MarkdownCompletionHeading]

  public init(
    id: UUID,
    title: String,
    slug: String,
    destination: String,
    sourceReference: String? = nil,
    headings: [MarkdownCompletionHeading] = []
  ) {
    self.id = id
    self.title = title
    self.slug = slug
    self.destination = destination
    self.sourceReference = sourceReference
    self.headings = headings
  }
}

public struct MarkdownCodeLanguageCompletion: Equatable, Sendable {
  public var identifier: String
  public var displayName: String
  public var aliases: [String]

  public init(identifier: String, displayName: String, aliases: [String] = []) {
    self.identifier = identifier
    self.displayName = displayName
    self.aliases = aliases
  }
}

public struct MarkdownCompletionCandidate: Equatable, Sendable, Identifiable {
  public var id: String
  public var kind: MarkdownCompletionKind
  public var title: String
  public var detail: String
  public var replacementRange: NSRange
  public var expectedText: String
  public var replacement: String
  public var selectedRangeAfterApplying: NSRange
  public var knowledgeReference: MarkdownCompletionKnowledgeReference?

  public init(
    id: String,
    kind: MarkdownCompletionKind,
    title: String,
    detail: String,
    replacementRange: NSRange,
    expectedText: String,
    replacement: String,
    selectedRangeAfterApplying: NSRange,
    knowledgeReference: MarkdownCompletionKnowledgeReference? = nil
  ) {
    self.id = id
    self.kind = kind
    self.title = title
    self.detail = detail
    self.replacementRange = replacementRange
    self.expectedText = expectedText
    self.replacement = replacement
    self.selectedRangeAfterApplying = selectedRangeAfterApplying
    self.knowledgeReference = knowledgeReference
  }

  public var edit: MarkdownSmartEdit {
    MarkdownSmartEdit(
      replacedRange: replacementRange,
      replacement: replacement,
      selectedRange: selectedRangeAfterApplying
    )
  }
}

public struct MarkdownCompletionContext: Equatable, Sendable {
  public var kind: MarkdownCompletionKind
  public var query: String
  public var triggerRange: NSRange
  public var candidates: [MarkdownCompletionCandidate]
  /// Total matches before the display limit for this completion kind.
  public var totalCandidateCount: Int

  public init(
    kind: MarkdownCompletionKind,
    query: String,
    triggerRange: NSRange,
    candidates: [MarkdownCompletionCandidate],
    totalCandidateCount: Int? = nil
  ) {
    self.kind = kind
    self.query = query
    self.triggerRange = triggerRange
    self.candidates = candidates
    self.totalCandidateCount = totalCandidateCount ?? candidates.count
  }
}

public struct MarkdownCursorCompletionService: Sendable {
  let completionCache = MarkdownCompletionCache()

  var debugSourceValidationCount: Int { completionCache.sourceValidationCount }
  var debugCodeRangeScanCount: Int { completionCache.codeRangeScanCount }
  var debugArticleIndexBuildCount: Int { completionCache.articleIndexBuildCount }
  var debugLinkCandidateBuildCount: Int { completionCache.linkCandidateBuildCount }
  public static let defaultCodeLanguages: [MarkdownCodeLanguageCompletion] = [
    MarkdownCodeLanguageCompletion(identifier: "swift", displayName: "Swift"),
    MarkdownCodeLanguageCompletion(
      identifier: "javascript", displayName: "JavaScript", aliases: ["js"]),
    MarkdownCodeLanguageCompletion(
      identifier: "typescript", displayName: "TypeScript", aliases: ["ts"]),
    MarkdownCodeLanguageCompletion(identifier: "python", displayName: "Python", aliases: ["py"]),
    MarkdownCodeLanguageCompletion(identifier: "json", displayName: "JSON"),
    MarkdownCodeLanguageCompletion(identifier: "yaml", displayName: "YAML", aliases: ["yml"]),
    MarkdownCodeLanguageCompletion(
      identifier: "bash", displayName: "Bash", aliases: ["sh", "shell"]),
    MarkdownCodeLanguageCompletion(identifier: "html", displayName: "HTML"),
    MarkdownCodeLanguageCompletion(identifier: "css", displayName: "CSS"),
    MarkdownCodeLanguageCompletion(
      identifier: "markdown", displayName: "Markdown", aliases: ["md"]),
    MarkdownCodeLanguageCompletion(identifier: "sql", displayName: "SQL"),
    MarkdownCodeLanguageCompletion(identifier: "rust", displayName: "Rust"),
    MarkdownCodeLanguageCompletion(identifier: "go", displayName: "Go"),
    MarkdownCodeLanguageCompletion(identifier: "kotlin", displayName: "Kotlin", aliases: ["kt"]),
    MarkdownCodeLanguageCompletion(identifier: "java", displayName: "Java"),
    MarkdownCodeLanguageCompletion(identifier: "ruby", displayName: "Ruby", aliases: ["rb"]),
    MarkdownCodeLanguageCompletion(identifier: "php", displayName: "PHP"),
    MarkdownCodeLanguageCompletion(identifier: "c", displayName: "C"),
    MarkdownCodeLanguageCompletion(identifier: "cpp", displayName: "C++", aliases: ["c++"]),
    MarkdownCodeLanguageCompletion(
      identifier: "objective-c", displayName: "Objective-C", aliases: ["objc"]),
  ]

  public init() {}

  /// Returns whether the current line can contain a completion trigger.  The
  /// check intentionally stays line-local; the expensive code-range scan is
  /// deferred until `completion` is actually requested.
  public func shouldBuildCompletion(
    in markdown: String,
    selectedRange: NSRange
  ) -> Bool {
    let source = markdown as NSString
    guard selectedRange.length == 0,
      selectedRange.location > 0,
      selectedRange.location <= source.length
    else {
      return false
    }

    let lineRange = source.lineRange(
      for: NSRange(location: selectedRange.location, length: 0)
    )
    let prefixRange = NSRange(
      location: lineRange.location,
      length: selectedRange.location - lineRange.location
    )
    let prefix = source.substring(with: prefixRange)
    if prefix.contains("[[") || prefix.contains("](") || prefix.contains("@")
      || prefix.contains("{{<") || prefix.contains("{{%")
    {
      return true
    }
    if let slashOffset = Self.slashTriggerOffsetInLine(prefix) {
      let afterSlash = (prefix as NSString).substring(from: slashOffset + 1)
      if !afterSlash.contains(where: \.isWhitespace) {
        return true
      }
    }
    let indentation = prefix.prefix { $0 == " " || $0 == "\t" }
    let content = String(prefix.dropFirst(indentation.count))
    guard content.count >= 3,
      let marker = content.first,
      marker == "`" || marker == "~",
      content.prefix(while: { $0 == marker }).count >= 3
    else {
      return false
    }
    return true
  }

  /// Current-document anchors resolve from the editor buffer. Article links and
  /// site-generator source references use the visible site catalog.
  public static func needsArticleCatalog(linePrefix: String) -> Bool {
    if linePrefix.contains("@/") || linePrefix.contains("{{<") || linePrefix.contains("{{%") {
      return true
    }
    guard let opening = linePrefix.range(of: "[[", options: .backwards) else { return false }
    return !linePrefix[opening.upperBound...].hasPrefix("#")
  }

  /// Knowledge and asset suggestions default to 12. Internal links are
  /// unlimited unless a display limit is supplied.
  public func completion(
    in markdown: String,
    selectedRange: NSRange,
    articles: [MarkdownCompletionArticle] = [],
    codeLanguages: [MarkdownCodeLanguageCompletion] = Self.defaultCodeLanguages,
    snippets: [MarkdownSnippet] = [],
    knowledgeItems: [MarkdownCompletionKnowledgeItem] = [],
    assets: [MarkdownCompletionAsset] = [],
    internalLinkCandidateLimit: Int? = nil,
    documentVersion: MarkdownCompletionDocumentVersion? = nil
  ) -> MarkdownCompletionContext? {
    completion(
      in: markdown,
      selectedRange: selectedRange,
      context: nil,
      articles: articles,
      codeLanguages: codeLanguages,
      snippets: snippets,
      knowledgeItems: knowledgeItems,
      assets: assets,
      internalLinkCandidateLimit: internalLinkCandidateLimit,
      documentVersion: documentVersion
    )
  }

  /// Computes completion only when the caller's cached cursor snapshot still
  /// describes this selection. Expensive code-range scanning remains behind
  /// the caller's trigger gate rather than running for ordinary cursor moves.
  /// A library lookup, when supplied, is used only after a valid `@` trigger.
  public func completion(
    in markdown: String,
    selectedRange: NSRange,
    context: MarkdownCursorContextSnapshot?,
    articles: [MarkdownCompletionArticle] = [],
    codeLanguages: [MarkdownCodeLanguageCompletion] = Self.defaultCodeLanguages,
    snippets: [MarkdownSnippet] = [],
    knowledgeItems: [MarkdownCompletionKnowledgeItem] = [],
    knowledgeLookup: ((String, Int) -> MarkdownCompletionKnowledgeMatches)? = nil,
    assets: [MarkdownCompletionAsset] = [],
    internalLinkCandidateLimit: Int? = nil,
    documentVersion: MarkdownCompletionDocumentVersion? = nil
  ) -> MarkdownCompletionContext? {
    if let context, context.selectedRange != selectedRange {
      return nil
    }
    let source = markdown as NSString
    guard selectedRange.length == 0,
      selectedRange.location >= 0,
      selectedRange.location <= source.length
    else {
      return nil
    }

    let codeRanges = completionCache.codeRanges(in: markdown, version: documentVersion)
    if let language = codeLanguageCompletion(
      in: markdown,
      cursor: selectedRange.location,
      languages: codeLanguages,
      blockRanges: codeRanges.blockRanges
    ) {
      return language
    }

    guard
      !codeRanges.allRanges.contains(where: { range in
        selectedRange.location >= range.location
          && selectedRange.location < NSMaxRange(range)
      })
    else {
      return nil
    }
    if let asset = assetPathCompletion(
      in: markdown,
      cursor: selectedRange.location,
      assets: assets,
      limit: internalLinkCandidateLimit
    ) {
      return asset
    }
    if let link = internalLinkCompletion(
      in: markdown,
      cursor: selectedRange.location,
      articles: articles,
      candidateLimit: internalLinkCandidateLimit
    ) {
      return link
    }
    if let zolaLink = zolaInternalLinkCompletion(
      in: markdown,
      cursor: selectedRange.location,
      articles: articles,
      candidateLimit: internalLinkCandidateLimit
    ) {
      return zolaLink
    }
    if let hugoLink = hugoShortcodeLinkCompletion(
      in: markdown,
      cursor: selectedRange.location,
      articles: articles,
      candidateLimit: internalLinkCandidateLimit
    ) {
      return hugoLink
    }
    if knowledgeLookup != nil || !knowledgeItems.isEmpty,
      let knowledge = knowledgeReferenceCompletion(
        in: markdown,
        cursor: selectedRange.location,
        limit: internalLinkCandidateLimit,
        lookup: { query, limit in
          if let knowledgeLookup { return knowledgeLookup(query, limit) }
          return MarkdownCompletionKnowledgeMatches(
            in: knowledgeItems, query: query, limit: limit,
            title: { $0.title }, source: \.subtitle, makeItem: { $0 })
        })
    {
      return knowledge
    }
    return slashCommandCompletion(
      in: markdown,
      cursor: selectedRange.location,
      snippets: snippets
    )
  }

  public func edit(
    applying candidate: MarkdownCompletionCandidate,
    in markdown: String
  ) -> MarkdownSmartEdit? {
    let source = markdown as NSString
    guard candidate.replacementRange.location >= 0,
      NSMaxRange(candidate.replacementRange) <= source.length,
      source.substring(with: candidate.replacementRange) == candidate.expectedText
    else {
      return nil
    }
    return candidate.edit
  }

  public func automaticShortcutCandidate(
    in markdown: String,
    selectedRange: NSRange,
    snippets: [MarkdownSnippet]
  ) -> MarkdownCompletionCandidate? {
    guard !snippets.isEmpty else { return nil }
    let source = markdown as NSString
    guard selectedRange.length == 0,
      selectedRange.location >= 0,
      selectedRange.location <= source.length,
      let query = automaticSlashCommandQuery(
        in: source,
        cursor: selectedRange.location
      ),
      let normalizedQuery = MarkdownSnippetLibraryService.normalizedShortcut(query),
      !query.hasPrefix("/"),
      let snippet = snippets.first(where: {
        MarkdownSnippetLibraryService.normalizedShortcut($0.shortcut) == normalizedQuery
      }),
      !isInsideCode(in: markdown, cursor: selectedRange.location),
      let context = slashCommandCompletion(
        in: markdown,
        cursor: selectedRange.location,
        snippets: snippets
      )
    else {
      return nil
    }
    return context.candidates.first(where: { $0.id == "snippet-\(snippet.id)" })
  }

  private func automaticSlashCommandQuery(
    in source: NSString,
    cursor: Int
  ) -> String? {
    let lineRange = source.lineRange(for: NSRange(location: cursor, length: 0))
    let prefix = source.substring(
      with: NSRange(location: lineRange.location, length: cursor - lineRange.location)
    )
    guard let slashOffset = Self.slashTriggerOffsetInLine(prefix) else { return nil }
    let location = lineRange.location + slashOffset
    let range = NSRange(location: location, length: cursor - location)
    let expectedText = source.substring(with: range)
    let query = String(expectedText.dropFirst())
    guard !query.contains(where: \.isWhitespace) else { return nil }
    return query
  }

  private func slashCommandCompletion(
    in markdown: String,
    cursor: Int,
    snippets: [MarkdownSnippet]
  ) -> MarkdownCompletionContext? {
    let source = markdown as NSString
    let lineRange = source.lineRange(for: NSRange(location: cursor, length: 0))
    let prefixRange = NSRange(location: lineRange.location, length: cursor - lineRange.location)
    let prefix = source.substring(with: prefixRange)
    guard let slashOffset = Self.slashTriggerOffsetInLine(prefix) else {
      return nil
    }
    let commandStart = lineRange.location + slashOffset
    guard commandStart < cursor else { return nil }

    let commandRange = NSRange(location: commandStart, length: cursor - commandStart)
    let expected = source.substring(with: commandRange)
    let query = String(expected.dropFirst())
    guard !query.contains(where: \.isWhitespace) else { return nil }

    let definitions = slashCommandDefinitions(in: markdown, snippets: snippets)
    let normalizedQuery = query.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
      locale: .current
    )
    let candidates = definitions.compactMap { definition -> MarkdownCompletionCandidate? in
      let searchable = ([definition.command, definition.title] + definition.aliases)
        .map {
          $0.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: .current
          )
        }
      guard
        normalizedQuery.isEmpty
          || searchable.contains(where: { $0.contains(normalizedQuery) })
      else {
        return nil
      }

      let selection = definition.selectionRange(in: definition.replacement)
      return MarkdownCompletionCandidate(
        id: definition.sourceSnippetID.map { "snippet-\($0)" } ?? "slash-\(definition.id)",
        kind: .slashCommand,
        title: definition.title,
        detail: definition.sourceSnippetID == nil
          ? "/\(definition.command)"
          : "/\(definition.command) · 组件/片段",
        replacementRange: commandRange,
        expectedText: expected,
        replacement: definition.replacement,
        selectedRangeAfterApplying: NSRange(
          location: commandRange.location + selection.location,
          length: selection.length
        )
      )
    }
    guard !candidates.isEmpty else { return nil }
    return MarkdownCompletionContext(
      kind: .slashCommand,
      query: query,
      triggerRange: commandRange,
      candidates: candidates
    )
  }

  private func codeLanguageCompletion(
    in markdown: String,
    cursor: Int,
    languages: [MarkdownCodeLanguageCompletion],
    blockRanges: [NSRange]? = nil
  ) -> MarkdownCompletionContext? {
    let source = markdown as NSString
    let lineRange = source.lineRange(for: NSRange(location: cursor, length: 0))
    guard
      (blockRanges ?? MarkdownCodeRangeScanner.scan(markdown).blockRanges).contains(where: {
        $0.location == lineRange.location
      })
    else {
      return nil
    }

    let prefixRange = NSRange(location: lineRange.location, length: cursor - lineRange.location)
    let prefix = source.substring(with: prefixRange) as NSString
    var localCursor = 0
    var indentation = 0
    while localCursor < prefix.length,
      prefix.character(at: localCursor) == 32,
      indentation < 4
    {
      indentation += 1
      localCursor += 1
    }
    guard indentation <= 3, localCursor < prefix.length else { return nil }
    let marker = prefix.character(at: localCursor)
    guard marker == 96 || marker == 126 else { return nil }
    while localCursor < prefix.length, prefix.character(at: localCursor) == marker {
      localCursor += 1
    }
    guard localCursor - indentation >= 3 else { return nil }
    while localCursor < prefix.length,
      prefix.character(at: localCursor) == 32
        || prefix.character(at: localCursor) == 9
    {
      localCursor += 1
    }

    let queryStart = lineRange.location + localCursor
    let queryRange = NSRange(location: queryStart, length: cursor - queryStart)
    let query = source.substring(with: queryRange)
    guard query.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
      return nil
    }

    let lineContentsEnd = contentsEnd(in: source, lineRange: lineRange)
    var replacementEnd = cursor
    while replacementEnd < lineContentsEnd {
      let character = source.character(at: replacementEnd)
      let scalar = UnicodeScalar(character)
      guard let scalar,
        CharacterSet.alphanumerics.contains(scalar)
          || character == 45
          || character == 95
          || character == 43
      else {
        break
      }
      replacementEnd += 1
    }
    let replacementRange = NSRange(
      location: queryRange.location,
      length: replacementEnd - queryRange.location
    )
    let expected = source.substring(with: replacementRange)
    let normalizedQuery = normalizedSearchValue(query)
    let candidates =
      languages
      .filter { language in
        normalizedQuery.isEmpty
          || ([language.identifier, language.displayName] + language.aliases)
            .map(normalizedSearchValue)
            .contains(where: { $0.hasPrefix(normalizedQuery) })
      }
      .map { language in
        MarkdownCompletionCandidate(
          id: "language-\(language.identifier)",
          kind: .codeLanguage,
          title: language.displayName,
          detail: language.identifier,
          replacementRange: replacementRange,
          expectedText: expected,
          replacement: language.identifier,
          selectedRangeAfterApplying: NSRange(
            location: replacementRange.location + (language.identifier as NSString).length,
            length: 0
          )
        )
      }
    guard !candidates.isEmpty else { return nil }
    return MarkdownCompletionContext(
      kind: .codeLanguage,
      query: query,
      triggerRange: replacementRange,
      candidates: candidates
    )
  }
}
