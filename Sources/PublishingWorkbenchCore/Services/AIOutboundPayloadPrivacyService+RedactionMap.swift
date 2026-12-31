import Foundation
import PublishingAICore

public struct AIOutboundRedactionSpanMapping: Hashable, Sendable {
  public let originalRange: NSRange
  public let redactedRange: NSRange
  public let placeholder: String
  public let originalValue: String

  public init(
    originalRange: NSRange,
    redactedRange: NSRange,
    placeholder: String,
    originalValue: String
  ) {
    self.originalRange = originalRange
    self.redactedRange = redactedRange
    self.placeholder = placeholder
    self.originalValue = originalValue
  }
}

public struct AIOutboundRedactionMap: Hashable, Sendable {
  private static let placeholderPattern = #"\[\[RP_REDACTED_\d+\]\]"#

  public private(set) var entriesByPlaceholder: [String: String] = [:]
  public private(set) var nextIndex: Int = 1

  public init() {}

  public var isEmpty: Bool { entriesByPlaceholder.isEmpty }

  public mutating func allocatePlaceholder(for originalValue: String) -> String {
    let placeholder = "[[RP_REDACTED_\(nextIndex)]]"
    nextIndex += 1
    entriesByPlaceholder[placeholder] = originalValue
    return placeholder
  }

  /// Only a token from the exact field (or reviewed range) may restore its value.
  /// A disallowed token remains visible to the final placeholder rejection check.
  func rehydrate(_ text: String, from redacted: String, original: String) -> String {
    replacingPlaceholders(in: text) { token, value in
      redacted.contains(token) && original.contains(value) && !original.contains(token)
    }
  }

  public func rehydrate(_ text: String) -> String {
    replacingPlaceholders(in: text) { _, _ in true }
  }

  private func replacingPlaceholders(
    in text: String, allowed: (String, String) -> Bool
  ) -> String {
    guard !entriesByPlaceholder.isEmpty else { return text }
    let regex: NSRegularExpression
    do {
      regex = try NSRegularExpression(pattern: Self.placeholderPattern)
    } catch {
      return text
    }
    let source = text as NSString
    let mutable = NSMutableString(string: text)
    let matches = regex.matches(
      in: text,
      range: NSRange(location: 0, length: source.length)
    )
    for match in matches.reversed() {
      let token = source.substring(with: match.range)
      guard let original = entriesByPlaceholder[token], allowed(token, original) else { continue }
      mutable.replaceCharacters(in: match.range, with: original)
    }
    return mutable as String
  }

  public func containsUnmappedPlaceholder(in text: String, relativeTo source: String = "") -> Bool {
    let regex: NSRegularExpression
    do {
      regex = try NSRegularExpression(pattern: Self.placeholderPattern)
    } catch {
      return false
    }
    let nsText = text as NSString
    let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
    for match in matches {
      let token = nsText.substring(with: match.range)
      if entriesByPlaceholder[token] == nil && !source.contains(token) {
        return true
      }
    }
    return false
  }

  func originalValues(referencedIn text: String) -> [String] {
    guard !isEmpty, let regex = try? NSRegularExpression(pattern: Self.placeholderPattern) else {
      return []
    }
    let source = text as NSString
    let range = NSRange(location: 0, length: source.length)
    let placeholders = Set(
      regex.matches(in: text, range: range).map {
        source.substring(with: $0.range)
      })
    return placeholders.compactMap { entriesByPlaceholder[$0] }
  }
}

public struct AIOutboundRedactionState: Hashable, Sendable {
  public var map: AIOutboundRedactionMap
  public var bodyMappings: [AIOutboundRedactionSpanMapping]

  public init(
    map: AIOutboundRedactionMap = AIOutboundRedactionMap(),
    bodyMappings: [AIOutboundRedactionSpanMapping] = []
  ) {
    self.map = map
    self.bodyMappings = bodyMappings
  }

  public func mapOriginalBodyRangeToRedacted(_ originalRange: NSRange) -> NSRange? {
    AIOutboundRedactionSpanMapper.mapOriginalRangeToRedacted(originalRange, mappings: bodyMappings)
  }

  public func mapRedactedBodyRangeToOriginal(_ redactedRange: NSRange) -> NSRange? {
    AIOutboundRedactionSpanMapper.mapRedactedRangeToOriginal(redactedRange, mappings: bodyMappings)
  }
}

public enum AIOutboundRedactionSpanMapper {
  public static func mapOriginalRangeToRedacted(
    _ range: NSRange,
    mappings: [AIOutboundRedactionSpanMapping]
  ) -> NSRange? {
    guard range.location >= 0, range.length >= 0 else { return nil }
    let origStart = range.location
    let origEnd = range.location + range.length
    let redStart = mapOriginalOffset(origStart, mappings: mappings, snapToEnd: false)
    let redEnd = mapOriginalOffset(origEnd, mappings: mappings, snapToEnd: true)
    guard redEnd >= redStart else { return nil }
    return NSRange(location: redStart, length: redEnd - redStart)
  }

  public static func mapRedactedRangeToOriginal(
    _ range: NSRange,
    mappings: [AIOutboundRedactionSpanMapping]
  ) -> NSRange? {
    guard range.location >= 0, range.length >= 0 else { return nil }
    let redStart = range.location
    let redEnd = range.location + range.length
    guard let origStart = mapRedactedOffset(redStart, mappings: mappings),
      let origEnd = mapRedactedOffset(redEnd, mappings: mappings),
      origEnd >= origStart
    else { return nil }
    return NSRange(location: origStart, length: origEnd - origStart)
  }

  private static func mapOriginalOffset(
    _ offset: Int,
    mappings: [AIOutboundRedactionSpanMapping],
    snapToEnd: Bool
  ) -> Int {
    var delta = 0
    for mapping in mappings {
      let start = mapping.originalRange.location
      let end = NSMaxRange(mapping.originalRange)
      if offset < start {
        return offset + delta
      }
      if offset > start && offset < end {
        return snapToEnd ? NSMaxRange(mapping.redactedRange) : mapping.redactedRange.location
      }
      if offset == start {
        return mapping.redactedRange.location
      }
      delta += mapping.redactedRange.length - mapping.originalRange.length
      if offset == end {
        return NSMaxRange(mapping.redactedRange)
      }
    }
    return offset + delta
  }

  private static func mapRedactedOffset(
    _ offset: Int,
    mappings: [AIOutboundRedactionSpanMapping]
  ) -> Int? {
    var delta = 0
    for mapping in mappings {
      let start = mapping.redactedRange.location
      let end = NSMaxRange(mapping.redactedRange)
      if offset < start {
        return offset - delta
      }
      if offset > start && offset < end {
        return nil
      }
      if offset == start {
        return mapping.originalRange.location
      }
      delta += mapping.redactedRange.length - mapping.originalRange.length
      if offset == end {
        return NSMaxRange(mapping.originalRange)
      }
    }
    return offset - delta
  }
}

extension AIOutboundPayloadPrivacyService {
  private struct RedactionCandidate {
    let range: NSRange
    let stripped: Set<AIOutboundPayloadStrippedField>
    let sensitive: Set<AIOutboundPayloadSensitiveCategory>
  }

  public func redactWithMap(
    _ text: String,
    map: inout AIOutboundRedactionMap
  ) -> (
    result: AIOutboundPayloadSanitizationResult,
    mappings: [AIOutboundRedactionSpanMapping]
  ) {
    let candidates = collectRedactionCandidates(in: text)
    guard !candidates.isEmpty else {
      return (
        AIOutboundPayloadSanitizationResult(
          text: text, strippedFields: [], sensitiveCategories: []),
        []
      )
    }

    let source = text as NSString
    var output = ""
    var mappings: [AIOutboundRedactionSpanMapping] = []
    var stripped = Set<AIOutboundPayloadStrippedField>()
    var sensitive = Set<AIOutboundPayloadSensitiveCategory>()
    var originalCursor = 0
    var redactedCursor = 0

    for candidate in candidates {
      if candidate.range.location > originalCursor {
        let prefix = source.substring(
          with: NSRange(
            location: originalCursor,
            length: candidate.range.location - originalCursor
          )
        )
        output += prefix
        redactedCursor += (prefix as NSString).length
      }
      let originalValue = source.substring(with: candidate.range)
      let placeholder = map.allocatePlaceholder(for: originalValue)
      let placeholderLength = (placeholder as NSString).length
      output += placeholder
      mappings.append(
        AIOutboundRedactionSpanMapping(
          originalRange: candidate.range,
          redactedRange: NSRange(location: redactedCursor, length: placeholderLength),
          placeholder: placeholder,
          originalValue: originalValue
        )
      )
      stripped.formUnion(candidate.stripped)
      sensitive.formUnion(candidate.sensitive)
      originalCursor = NSMaxRange(candidate.range)
      redactedCursor += placeholderLength
    }

    if originalCursor < source.length {
      output += source.substring(from: originalCursor)
    }

    return (
      AIOutboundPayloadSanitizationResult(
        text: output,
        strippedFields: stripped,
        sensitiveCategories: sensitive
      ),
      mappings
    )
  }

  public func redactedDraft(
    _ draft: ArticleDraft,
    map: inout AIOutboundRedactionMap
  ) -> (draft: ArticleDraft, bodyMappings: [AIOutboundRedactionSpanMapping]) {
    var updated = draft
    updated.title = redactWithMap(draft.title, map: &map).result.text
    updated.slug = redactWithMap(draft.slug, map: &map).result.text
    updated.summary = redactWithMap(draft.summary, map: &map).result.text
    updated.tags = draft.tags.map { redactWithMap($0, map: &map).result.text }
    updated.categories = draft.categories.map { redactWithMap($0, map: &map).result.text }
    let bodyResult = redactWithMap(draft.bodyMarkdown, map: &map)
    updated.bodyMarkdown = bodyResult.result.text
    return (updated, bodyResult.mappings)
  }

  public func redactedEditorSelection(
    _ selection: ActiveEditorSelection?,
    bodyMappings: [AIOutboundRedactionSpanMapping],
    redactedBody: String
  ) -> ActiveEditorSelection? {
    guard var selection else { return nil }
    guard
      let mappedRange = AIOutboundRedactionSpanMapper.mapOriginalRangeToRedacted(
        selection.range,
        mappings: bodyMappings
      )
    else { return nil }
    let nsBody = redactedBody as NSString
    guard mappedRange.location >= 0,
      NSMaxRange(mappedRange) <= nsBody.length
    else { return nil }
    selection.range = mappedRange
    selection.selectedText = nsBody.substring(with: mappedRange)
    selection.bodyUTF16Count = nsBody.length
    return selection
  }

  func redactedChatMessages(
    _ messages: [AIPublishingChatMessage],
    map: inout AIOutboundRedactionMap
  ) -> [AIPublishingChatMessage] {
    messages.map { message in
      var updated = message
      updated.content = redactWithMap(message.content, map: &map).result.text
      return updated
    }
  }

  func redactedKnowledgeContext(
    _ context: KnowledgeContextSnapshot?,
    map: inout AIOutboundRedactionMap
  ) -> KnowledgeContextSnapshot? {
    guard let context else { return nil }
    return KnowledgeContextSnapshot(
      query: redactWithMap(context.query, map: &map).result.text,
      citations: context.citations.map { citation in
        var updated = citation
        updated.title = redactWithMap(citation.title, map: &map).result.text
        updated.authors = citation.authors.map { redactWithMap($0, map: &map).result.text }
        updated.locator = citation.locator.map { redactWithMap($0, map: &map).result.text }
        updated.excerpt = redactWithMap(citation.excerpt, map: &map).result.text
        return updated
      },
      authorizationBindings: context.authorizationBindings
    )
  }

  func makeRedactedChatRequest(
    draft: ArticleDraft,
    profile: SiteProfile,
    messages: [AIPublishingChatMessage],
    contextMode: AIPublishingChatContextMode,
    knowledgePolicy: KnowledgeRetrievalPolicy,
    knowledgeContext: KnowledgeContextSnapshot?,
    modelGrade: AIChatModelGrade,
    reasoningLevel: AIChatReasoningLevel,
    selectedModel: String?,
    preflightIssues: [PreflightIssue],
    publishPackage: PublishPackage?,
    remoteReviewDraft: RemoteReviewDraft?,
    workflowContext: AIPublishingWorkflowContext?,
    focusedParagraph: AIPublishingChatDraftParagraph?,
    editorSelection: ActiveEditorSelection?,
    explicitContextReferences: [AIContextReference],
    explicitContextPrompt: String?,
    relatedSuggestions: [SiteRelationSuggestion],
    automationDraftVersions: [UUID: Date]
  ) -> AIPublishingChatRequest {
    var redactionMap = AIOutboundRedactionMap()
    let (sanitizedDraft, bodyMappings) = redactedDraft(draft, map: &redactionMap)
    let sanitizedSelection = redactedEditorSelection(
      editorSelection,
      bodyMappings: bodyMappings,
      redactedBody: sanitizedDraft.bodyMarkdown
    )
    let sanitizedFocusedParagraph = focusedParagraph.map { paragraph in
      var updated = paragraph
      updated.title = redactWithMap(paragraph.title, map: &redactionMap).result.text
      updated.text = redactWithMap(paragraph.text, map: &redactionMap).result.text
      return updated
    }
    let sanitizedSuggestions = relatedSuggestions.map { suggestion in
      var updated = suggestion
      updated.sourceTitle = redactWithMap(suggestion.sourceTitle, map: &redactionMap).result.text
      updated.targetTitle = redactWithMap(suggestion.targetTitle, map: &redactionMap).result.text
      updated.targetPath = redactWithMap(suggestion.targetPath, map: &redactionMap).result.text
      updated.reason = redactWithMap(suggestion.reason, map: &redactionMap).result.text
      updated.sharedLabels = suggestion.sharedLabels.map {
        redactWithMap($0, map: &redactionMap).result.text
      }
      return updated
    }
    let sanitizedMessages = redactedChatMessages(messages, map: &redactionMap)
    let sanitizedKnowledgeContext = redactedKnowledgeContext(knowledgeContext, map: &redactionMap)
    let sanitizedExplicitPrompt = explicitContextPrompt.map {
      redactWithMap($0, map: &redactionMap).result.text
    }
    return AIPublishingChatRequest(
      draft: sanitizedDraft,
      profile: profile,
      messages: sanitizedMessages,
      contextMode: contextMode,
      knowledgePolicy: knowledgePolicy,
      knowledgeContext: sanitizedKnowledgeContext,
      modelGrade: modelGrade,
      reasoningLevel: reasoningLevel,
      selectedModel: selectedModel,
      preflightIssues: preflightIssues,
      publishPackage: publishPackage,
      remoteReviewDraft: remoteReviewDraft,
      workflowContext: workflowContext,
      focusedParagraph: sanitizedFocusedParagraph,
      editorSelection: sanitizedSelection,
      unredactedBaselineDraft: draft,
      unredactedEditorSelection: editorSelection,
      outboundRedactionState: AIOutboundRedactionState(
        map: redactionMap,
        bodyMappings: bodyMappings
      ),
      explicitContextReferences: explicitContextReferences,
      explicitContextPrompt: sanitizedExplicitPrompt,
      relatedSuggestions: sanitizedSuggestions,
      automationDraftVersions: automationDraftVersions
    )
  }

  private func collectRedactionCandidates(in text: String) -> [RedactionCandidate] {
    var raw: [RedactionCandidate] = []
    let rules:
      [(
        pattern: String,
        group: Int,
        stripped: Set<AIOutboundPayloadStrippedField>,
        sensitive: Set<AIOutboundPayloadSensitiveCategory>
      )] = [
        (
          #"(?<![A-Za-z0-9._-])/(?:Users|home)/[^\s<>\"']*"#,
          0,
          [.absoluteLocalPath, .homeUsername],
          [.absoluteLocalPath, .homeUsername]
        ),
        (
          #"(?<![A-Za-z0-9._-])/(?:Volumes|private|tmp|var|Applications|Library|System|opt|usr|etc|workspace|root|mnt)/[^\s<>\"']*"#,
          0,
          [.absoluteLocalPath],
          [.absoluteLocalPath]
        ),
        (
          #"(?i)(?:file://(?:localhost)?|[A-Z]:\\|\\\\)[^\s<>\"']+"#,
          0,
          [.absoluteLocalPath],
          [.absoluteLocalPath]
        ),
        (
          #"(?im)^\s*(?:Proxy-)?Authorization\s*[:=]\s*.*$"#,
          0,
          [.credentialLikeSecret],
          [.credentialLikeSecret]
        ),
        (
          Self.secretAssignmentPattern,
          0,
          [.credentialLikeSecret],
          [.credentialLikeSecret]
        ),
        (
          #"(?i)\bBearer\s+(?:\"[^\"\r\n]+\"|'[^'\r\n]+'|[A-Za-z0-9._~+/=-]+)"#,
          0,
          [.credentialLikeSecret],
          [.credentialLikeSecret]
        ),
        (
          Self.basicAuthURLPattern,
          1,
          [.credentialLikeSecret],
          [.credentialLikeSecret]
        ),
        (
          #"(?im)^\s*(?:[-*]\s*)?(?:command|shell|preview command|build command|命令|预览命令|构建命令)\s*[:：].*$"#,
          0,
          [.shellCommand],
          [.shellCommand]
        ),
        (
          #"(?im)^\s*(?:\$\s*)?(?:cd|pwd|open|xcodebuild|swift\s+(?:build|run|test)|npm\s+(?:run|start)|zola\s+(?:serve|build)|make|cmake)\b.*$"#,
          0,
          [.shellCommand],
          [.shellCommand]
        ),
      ]

    let source = text as NSString
    let fullRange = NSRange(location: 0, length: source.length)
    for rule in rules {
      let regex: NSRegularExpression
      do {
        regex = try NSRegularExpression(pattern: rule.pattern)
      } catch {
        continue
      }
      for match in regex.matches(in: text, range: fullRange) {
        let range = rule.group == 0 ? match.range : match.range(at: rule.group)
        guard range.location != NSNotFound, range.length > 0 else { continue }
        raw.append(
          RedactionCandidate(range: range, stripped: rule.stripped, sensitive: rule.sensitive)
        )
      }
    }
    for pattern in Self.standaloneSecretPatterns {
      let regex: NSRegularExpression
      do {
        regex = try NSRegularExpression(pattern: pattern)
      } catch {
        continue
      }
      for match in regex.matches(in: text, range: fullRange) where match.range.length > 0 {
        raw.append(
          RedactionCandidate(
            range: match.range,
            stripped: [.credentialLikeSecret],
            sensitive: [.credentialLikeSecret]
          )
        )
      }
    }

    let sorted = raw.sorted { lhs, rhs in
      if lhs.range.location != rhs.range.location {
        return lhs.range.location < rhs.range.location
      }
      return lhs.range.length > rhs.range.length
    }
    var accepted: [RedactionCandidate] = []
    for candidate in sorted {
      if let last = accepted.last, NSMaxRange(last.range) > candidate.range.location {
        continue
      }
      accepted.append(candidate)
    }
    return accepted
  }
}
