import Foundation
import PublishingMarkdownCore

/// Aho-Corasick over UTF-8 bytes. Historical path scans keep their exact
/// non-ASCII fallback, while normalized article names can use the full trie.
struct SiteRelationPathMatcher {
  private struct Node {
    var next: [UInt8: Int] = [:]
    var fail = 0
    var outputs: [Int] = []
  }

  private var nodes: [Node] = [Node()]
  private let indexedPatterns: [Bool]
  private let patternCount: Int

  init(patterns: [String], includeUnicode: Bool = false) {
    var indexed = [Bool](repeating: false, count: patterns.count)
    for (patternIndex, pattern) in patterns.enumerated() {
      let bytes = Array(pattern.utf8)
      guard !bytes.isEmpty, includeUnicode || bytes.allSatisfy({ $0 < 0x80 }) else { continue }
      indexed[patternIndex] = true
      var state = 0
      for byte in bytes {
        if let child = nodes[state].next[byte] {
          state = child
        } else {
          let nextState = nodes.count
          nodes.append(Node())
          nodes[state].next[byte] = nextState
          state = nextState
        }
      }
      nodes[state].outputs.append(patternIndex)
    }
    self.indexedPatterns = indexed
    self.patternCount = patterns.count

    var queue: [Int] = []
    for child in nodes[0].next.values {
      queue.append(child)
    }
    var head = 0
    while head < queue.count {
      let state = queue[head]
      head += 1
      for (byte, child) in nodes[state].next {
        var failState = nodes[state].fail
        while failState != 0 && nodes[failState].next[byte] == nil {
          failState = nodes[failState].fail
        }
        if let fallback = nodes[failState].next[byte] {
          failState = fallback
        }
        nodes[child].fail = failState
        if !nodes[failState].outputs.isEmpty {
          nodes[child].outputs.append(contentsOf: nodes[failState].outputs)
        }
        queue.append(child)
      }
    }
  }

  func matchedPatternFlags(in body: String, cancellationCheck: () throws -> Void) rethrows -> [Bool]
  {
    var matched = [Bool](repeating: false, count: patternCount)
    var state = 0
    var byteCount = 0
    for byte in body.utf8 {
      byteCount += 1
      if (byteCount & 0x0FFF) == 0 {
        try cancellationCheck()
      }
      while state != 0 && nodes[state].next[byte] == nil {
        state = nodes[state].fail
      }
      if let nextState = nodes[state].next[byte] {
        state = nextState
      }
      if !nodes[state].outputs.isEmpty {
        for index in nodes[state].outputs {
          matched[index] = true
        }
      }
    }
    return matched
  }

  func requiresExactFallback(patternIndex: Int) -> Bool {
    !indexedPatterns[patternIndex]
  }
}

extension SiteMaintenanceService {
  /// Evaluate only the open article. The maintenance report intentionally
  /// omits drafts and has no access to the uncommitted editor buffer.
  func articleLinkRecommendations(
    sourceID: UUID, body: String, drafts: [ArticleDraft], profile: SiteProfile
  ) throws -> [ArticleLinkRecommendation] {
    try Task.checkCancellation()
    let siteDrafts = drafts.filter { $0.belongs(toSiteProfileID: profile.id) }
    guard let source = siteDrafts.first(where: { $0.id == sourceID }),
      ArticleLinkRecommendation.supports(source, in: profile)
    else { return [] }

    let labels = taxonomyLabels(for: source)
    var candidates: [ArticleLinkRecommendation] = []
    var names: [(candidate: Int, name: String)] = []
    var seen: Set<UUID> = [sourceID]
    for draft in siteDrafts where seen.insert(draft.id).inserted {
      try Task.checkCancellation()
      guard var item = ArticleLinkRecommendation(target: draft, profile: profile) else { continue }
      let targetLabels = Set(taxonomyLabels(for: draft).map(\.normalizedName))
      item.sharedLabels = labels.filter { targetLabels.contains($0.normalizedName) }.map(
        \.displayName)
      for rawName in [draft.title] + draft.aliases {
        let name = rawName.trimmedForPublishing
        guard !name.contains("/"), name.utf8.count <= 512,
          name.count >= (name.utf8.allSatisfy { $0 < 0x80 } ? 4 : 2)
        else { continue }
        names.append((candidates.count, name))
      }
      candidates.append(item)
    }

    if !names.isEmpty, !body.isEmpty {
      let prose = proseForArticleMentions(in: body)
      try Task.checkCancellation()
      let matcher = SiteRelationPathMatcher(
        patterns: names.map { normalizedTaxonomyName($0.name) }, includeUnicode: true)
      let flags = try matcher.matchedPatternFlags(
        in: normalizedTaxonomyName(prose), cancellationCheck: Task.checkCancellation)
      for (index, name) in names.enumerated() where flags[index] {
        if candidates[name.candidate].mentionedName == nil {
          candidates[name.candidate].mentionedName = name.name
        }
      }
    }

    candidates.removeAll { $0.sharedLabels.isEmpty && $0.mentionedName == nil }
    guard !candidates.isEmpty else { return [] }
    let available = try SiteLinkAuditService().unlinkedArticleIDs(
      source: source, body: body, siteDrafts: siteDrafts, profile: profile,
      destinations: Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0.destination) }))
    let ranked = candidates.filter { available.contains($0.id) }.sorted { left, right in
      if left.sharedLabels.count != right.sharedLabels.count {
        return left.sharedLabels.count > right.sharedLabels.count
      }
      if (left.mentionedName != nil) != (right.mentionedName != nil) {
        return left.mentionedName != nil
      }
      let order = left.title.localizedStandardCompare(right.title)
      return order == .orderedSame
        ? left.id.uuidString < right.id.uuidString : order == .orderedAscending
    }
    return Array(ranked.prefix(5))
  }

  private func proseForArticleMentions(in body: String) -> String {
    let literals = MarkdownCodeRangeScanner.literalRangesForLinkAudit(in: body)
    guard !literals.isEmpty else { return body }
    // Copy each visible slice once, even for documents with many code spans.
    let source = body as NSString
    var offset = 0
    var prose = ""
    for range in literals.sorted(by: { $0.location < $1.location }) {
      if range.location > offset {
        prose += source.substring(with: NSRange(location: offset, length: range.location - offset))
        prose += " "
      }
      offset = max(offset, NSMaxRange(range))
    }
    return prose + source.substring(from: offset)
  }

  func relationSuggestionScan(
    drafts: [ArticleDraft],
    profile: SiteProfile
  ) -> SiteRelationScanResult {
    relationSuggestionScan(
      drafts: drafts,
      profile: profile,
      cancellationCheck: {}
    )
  }

  func relationSuggestionScan(
    drafts: [ArticleDraft],
    profile: SiteProfile,
    cancellationCheck: () throws -> Void
  ) rethrows -> SiteRelationScanResult {
    let sourceDrafts = drafts.filter { !$0.isPrivate && !$0.draft }
    let targetDrafts = drafts.filter { !$0.isPrivate && !$0.draft && $0.status == .published }
    var targetsByID: [UUID: RelationTargetIndexEntry] = [:]
    var targetIDsByLabel: [String: [UUID]] = [:]
    var targetIndexEntryCount = 0

    var targetPatterns: [String] = []
    var patternIndexByString: [String: Int] = [:]
    func internPattern(_ value: String) -> Int {
      if let existing = patternIndexByString[value] { return existing }
      let index = targetPatterns.count
      targetPatterns.append(value)
      patternIndexByString[value] = index
      return index
    }

    for (ordinal, target) in targetDrafts.enumerated() {
      try cancellationCheck()
      let labels = taxonomyLabels(for: target)
      guard !labels.isEmpty else {
        continue
      }

      let targetPath = canonicalWebPath(from: profile.markdownPath(for: target))
      let slugPath =
        "/" + (target.slug.nilIfEmpty ?? SlugService.fallbackSlug(date: target.date)) + "/"
      let foldedTargetPath = targetPath.folding(
        options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
      let foldedSlugPath = slugPath.folding(
        options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
      targetsByID[target.id] = RelationTargetIndexEntry(
        draft: target,
        targetPath: targetPath,
        foldedTargetPath: foldedTargetPath,
        foldedSlugPath: foldedSlugPath,
        targetPathPatternIndex: internPattern(foldedTargetPath),
        slugPathPatternIndex: internPattern(foldedSlugPath),
        ordinal: ordinal
      )
      for label in labels {
        targetIDsByLabel[label.normalizedName, default: []].append(target.id)
        targetIndexEntryCount += 1
      }
    }

    let pathMatcher =
      targetPatterns.isEmpty ? nil : SiteRelationPathMatcher(patterns: targetPatterns)
    var suggestions: [SiteRelationSuggestion] = []
    var metrics = SiteRelationScanMetrics(
      sourceDraftCount: sourceDrafts.count,
      publishedTargetDraftCount: targetDrafts.count,
      indexedTargetDraftCount: targetsByID.count,
      indexedLabelCount: targetIDsByLabel.count,
      targetIndexEntryCount: targetIndexEntryCount,
      candidateEvaluationCount: 0,
      suggestionCount: 0
    )

    for source in sourceDrafts {
      try cancellationCheck()
      let sourceLabels = taxonomyLabels(for: source)
      guard !sourceLabels.isEmpty else {
        continue
      }
      var sharedLabelsByTargetID: [UUID: [TaxonomyLabel]] = [:]

      for label in sourceLabels {
        for targetID in targetIDsByLabel[label.normalizedName] ?? [] where targetID != source.id {
          try cancellationCheck()
          sharedLabelsByTargetID[targetID, default: []].append(label)
        }
      }

      let targets = sharedLabelsByTargetID.keys
        .compactMap { targetsByID[$0] }
        .sorted { $0.ordinal < $1.ordinal }
      guard !targets.isEmpty else { continue }

      let hasSlash = source.bodyMarkdown.utf8.contains(UInt8(ascii: "/"))
      let sourceBody =
        hasSlash
        ? source.bodyMarkdown.folding(
          options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        : ""
      let matchedFlags: [Bool]? =
        hasSlash && targets.count >= 4
        ? try pathMatcher?.matchedPatternFlags(in: sourceBody, cancellationCheck: cancellationCheck)
        : nil

      for target in targets {
        try cancellationCheck()
        metrics.candidateEvaluationCount += 1
        if hasSlash {
          let targetMatched: Bool
          if let matchedFlags, let pathMatcher {
            let checkTarget =
              matchedFlags[target.targetPathPatternIndex]
              || pathMatcher.requiresExactFallback(patternIndex: target.targetPathPatternIndex)
            let checkSlug =
              matchedFlags[target.slugPathPatternIndex]
              || pathMatcher.requiresExactFallback(patternIndex: target.slugPathPatternIndex)
            targetMatched =
              (checkTarget && sourceBody.contains(target.foldedTargetPath))
              || (checkSlug && sourceBody.contains(target.foldedSlugPath))
          } else {
            targetMatched =
              sourceBody.contains(target.foldedTargetPath)
              || sourceBody.contains(target.foldedSlugPath)
          }
          guard !targetMatched else { continue }
        }
        guard let shared = sharedLabelsByTargetID[target.draft.id] else { continue }

        suggestions.append(
          SiteRelationSuggestion(
            sourceDraftID: source.id,
            sourceTitle: source.title.nilIfEmpty ?? "未命名文章",
            targetDraftID: target.draft.id,
            targetTitle: target.draft.title.nilIfEmpty ?? "未命名文章",
            targetPath: target.targetPath,
            sharedLabels: shared.map(\.displayName),
            reason: "共享 \(shared.map(\.displayName).joined(separator: "、"))，但正文还没有链接到目标文章。"
          )
        )
      }
    }

    let sortedSuggestions = suggestions.sorted {
      if $0.sharedLabels.count == $1.sharedLabels.count {
        return $0.sourceTitle.localizedCaseInsensitiveCompare($1.sourceTitle) == .orderedAscending
      }
      return $0.sharedLabels.count > $1.sharedLabels.count
    }
    metrics.suggestionCount = sortedSuggestions.count
    return SiteRelationScanResult(
      suggestions: sortedSuggestions,
      metrics: metrics
    )
  }

  private func taxonomyLabels(for draft: ArticleDraft) -> [TaxonomyLabel] {
    var seen: Set<String> = []
    return (draft.tags + draft.categories).compactMap { name in
      let displayName = name.trimmedForPublishing
      let label = TaxonomyLabel(
        displayName: displayName,
        normalizedName: normalizedTaxonomyName(displayName)
      )
      guard !label.normalizedName.isEmpty,
        seen.insert(label.normalizedName).inserted
      else {
        return nil
      }
      return label
    }
  }

  private func canonicalWebPath(from markdownPath: String) -> String {
    var path = markdownPath.normalizedRelativePath()
    for prefix in ["content/posts/", "content/", "src/content/blog/", "source/_posts/", "_posts/"]
    where path.hasPrefix(prefix) {
      path = String(path.dropFirst(prefix.count))
      break
    }
    for suffix in [".mdx", ".markdown", ".md"] where path.hasSuffix(suffix) {
      path = String(path.dropLast(suffix.count))
      break
    }
    return "/" + path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
  }
}

private struct RelationTargetIndexEntry {
  var draft: ArticleDraft
  var targetPath: String
  var foldedTargetPath: String
  var foldedSlugPath: String
  var targetPathPatternIndex: Int
  var slugPathPatternIndex: Int
  var ordinal: Int
}

private struct TaxonomyLabel: Hashable {
  var displayName: String
  var normalizedName: String
}
