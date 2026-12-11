import Foundation

/// Single-pass Aho-Corasick matcher over ASCII target paths so relation scans avoid
/// O(D^2 * BodyLen) repeated `String.contains` checks across shared taxonomy labels.
struct SiteRelationPathMatcher {
  private struct Node {
    var next: [UInt8: Int] = [:]
    var fail = 0
    var outputs: [Int] = []
  }

  private var nodes: [Node] = [Node()]
  private let isASCIIPattern: [Bool]
  private let patternCount: Int

  init(patterns: [String]) {
    var asciiFlags = [Bool](repeating: false, count: patterns.count)
    for (patternIndex, pattern) in patterns.enumerated() {
      let bytes = Array(pattern.utf8)
      guard !bytes.isEmpty, bytes.allSatisfy({ $0 < 0x80 }) else { continue }
      asciiFlags[patternIndex] = true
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
    self.isASCIIPattern = asciiFlags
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
    !isASCIIPattern[patternIndex]
  }
}

extension SiteMaintenanceService {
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
