import Foundation
import PublishingCoreSupport

public enum RSSAutomationRuleValidationError: Error, LocalizedError {
  case invalidRegularExpression
  public var errorDescription: String? {
    CoreL10n.text("正则表达式无效，请修改后再启用规则。")
  }
}

public enum RSSAutomationRuleEngine {
  public static func validateForSaving(_ rule: RSSAutomationRule) throws {
    // A broken legacy rule can still be disabled without editing its pattern.
    guard rule.isEnabled, rule.matchMode == .regex else { return }
    do { _ = try NSRegularExpression(pattern: rule.pattern, options: [.caseInsensitive]) } catch {
      throw RSSAutomationRuleValidationError.invalidRegularExpression
    }
  }

  public struct EvaluationResult: Sendable {
    public let updatedArticles: [RSSArticle]
    public let modifiedArticleIDs: Set<String>
    public let notifyArticles: [RSSArticle]
    public let matchedRuleIDsByArticleID: [String: [UUID]]

    public init(
      updatedArticles: [RSSArticle],
      modifiedArticleIDs: Set<String>,
      notifyArticles: [RSSArticle],
      matchedRuleIDsByArticleID: [String: [UUID]]
    ) {
      self.updatedArticles = updatedArticles
      self.modifiedArticleIDs = modifiedArticleIDs
      self.notifyArticles = notifyArticles
      self.matchedRuleIDsByArticleID = matchedRuleIDsByArticleID
    }
  }

  public static func applyRules(
    _ rules: [RSSAutomationRule],
    to articles: [RSSArticle],
    feed: RSSFeed,
    now: Date = Date()
  ) -> EvaluationResult {
    applyRules(rules, to: articles, feed: feed, now: now) {
      try NSRegularExpression(pattern: $0, options: [.caseInsensitive])
    }
  }

  static func applyRulesCancellable(
    _ rules: [RSSAutomationRule],
    to articles: [RSSArticle],
    feed: RSSFeed,
    now: Date = Date()
  ) throws -> EvaluationResult {
    try Task.checkCancellation()
    return try evaluateRules(
      rules,
      to: articles,
      feed: feed,
      now: now,
      beforeEachArticle: { try Task.checkCancellation() },
      compileRegex: { try NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    )
  }

  static func applyRules(
    _ rules: [RSSAutomationRule],
    to articles: [RSSArticle],
    feed: RSSFeed,
    now: Date,
    compileRegex: (String) throws -> NSRegularExpression
  ) -> EvaluationResult {
    let prepared = compilePreparedRules(
      applicableRules(from: rules, feedID: feed.id),
      compileRegex: compileRegex
    )
    return evaluatePreparedRules(
      prepared,
      to: articles,
      feed: feed,
      now: now,
      beforeEachArticle: {}
    )
  }

  private static func evaluateRules(
    _ rules: [RSSAutomationRule],
    to articles: [RSSArticle],
    feed: RSSFeed,
    now: Date,
    beforeEachArticle: () throws -> Void,
    compileRegex: (String) throws -> NSRegularExpression
  ) throws -> EvaluationResult {
    let prepared = compilePreparedRules(
      applicableRules(from: rules, feedID: feed.id),
      compileRegex: compileRegex
    )
    return try evaluatePreparedRules(
      prepared,
      to: articles,
      feed: feed,
      now: now,
      beforeEachArticle: beforeEachArticle
    )
  }

  private static func applicableRules(
    from rules: [RSSAutomationRule],
    feedID: UUID
  ) -> [RSSAutomationRule] {
    rules.filter { rule in
      rule.isEnabled
        && !rule.pattern.isEmpty
        && (rule.targetFeedIDs.isEmpty || rule.targetFeedIDs.contains(feedID))
    }
  }

  private static func compilePreparedRules(
    _ applicableRules: [RSSAutomationRule],
    compileRegex: (String) throws -> NSRegularExpression
  ) -> [(RSSAutomationRule, NSRegularExpression?)] {
    applicableRules.map { rule in
      guard rule.matchMode == .regex else { return (rule, nil) }
      do { return (rule, try compileRegex(rule.pattern)) } catch { return (rule, nil) }
    }
  }

  private static func evaluatePreparedRules(
    _ prepared: [(RSSAutomationRule, NSRegularExpression?)],
    to articles: [RSSArticle],
    feed: RSSFeed,
    now: Date,
    beforeEachArticle: () throws -> Void
  ) rethrows -> EvaluationResult {
    guard !prepared.isEmpty else {
      return EvaluationResult(
        updatedArticles: articles,
        modifiedArticleIDs: [],
        notifyArticles: [],
        matchedRuleIDsByArticleID: [:]
      )
    }

    var updatedArticles: [RSSArticle] = []
    updatedArticles.reserveCapacity(articles.count)
    var modifiedArticleIDs = Set<String>()
    var notifyArticles: [RSSArticle] = []
    var matchedRuleIDsByArticleID: [String: [UUID]] = [:]

    for var article in articles {
      try beforeEachArticle()
      var didModify = false
      var shouldNotify = false
      var matchedRuleIDs: [UUID] = []

      for (rule, expression) in prepared
      where matches(rule: rule, article: article, feed: feed, expression: expression) {
        matchedRuleIDs.append(rule.id)
        switch rule.actionKind {
        case .markRead:
          if article.readAt == nil {
            article.readAt = now
            didModify = true
          }
        case .star:
          if !article.isStarred {
            article.isStarred = true
            didModify = true
          }
        case .addTag:
          if let actionTag = rule.actionTag?.trimmingCharacters(in: .whitespacesAndNewlines),
            !actionTag.isEmpty
          {
            let nextTags = RSSArticle.normalizedTags(article.tags + [actionTag])
            if nextTags != article.tags {
              article.tags = nextTags
              didModify = true
            }
          }
        case .notify:
          shouldNotify = true
        }
      }

      if didModify {
        modifiedArticleIDs.insert(article.id)
      }
      if !matchedRuleIDs.isEmpty {
        matchedRuleIDsByArticleID[article.id] = matchedRuleIDs
      }
      if shouldNotify {
        notifyArticles.append(article)
      }
      updatedArticles.append(article)
    }

    return EvaluationResult(
      updatedArticles: updatedArticles,
      modifiedArticleIDs: modifiedArticleIDs,
      notifyArticles: notifyArticles,
      matchedRuleIDsByArticleID: matchedRuleIDsByArticleID
    )
  }

  public static func matches(
    rule: RSSAutomationRule,
    article: RSSArticle,
    feed: RSSFeed
  ) -> Bool {
    let expression: NSRegularExpression?
    if rule.matchMode == .regex {
      do {
        expression = try NSRegularExpression(pattern: rule.pattern, options: [.caseInsensitive])
      } catch { return false }
    } else {
      expression = nil
    }
    return matches(rule: rule, article: article, feed: feed, expression: expression)
  }

  private static func matches(
    rule: RSSAutomationRule, article: RSSArticle, feed: RSSFeed, expression: NSRegularExpression?
  ) -> Bool {
    guard !rule.pattern.isEmpty else { return false }
    switch rule.matchField {
    case .title:
      return matchesText(
        article.title, pattern: rule.pattern, mode: rule.matchMode, expression: expression)
    case .body:
      return matchesText(
        article.readableText, pattern: rule.pattern, mode: rule.matchMode, expression: expression)
    case .author:
      return matchesText(
        article.author ?? "", pattern: rule.pattern, mode: rule.matchMode, expression: expression)
    case .feedTitle:
      return matchesText(
        feed.displayTitle, pattern: rule.pattern, mode: rule.matchMode, expression: expression)
    case .tag:
      if rule.matchMode == .notContains {
        return article.tags.allSatisfy {
          matchesText($0, pattern: rule.pattern, mode: .notContains, expression: expression)
        }
      }
      return article.tags.contains {
        matchesText($0, pattern: rule.pattern, mode: rule.matchMode, expression: expression)
      }
    }
  }

  public static func matchesHeader(
    rule: RSSAutomationRule,
    header: RSSArticleHeader,
    feed: RSSFeed
  ) -> Bool {
    let synthetic = RSSArticle(header: header)
    return matches(rule: rule, article: synthetic, feed: feed)
  }

  private static func matchesText(
    _ candidate: String,
    pattern: String,
    mode: RSSAutomationRule.MatchMode,
    expression: NSRegularExpression?
  ) -> Bool {
    switch mode {
    case .contains:
      return candidate.range(of: pattern, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    case .notContains:
      return candidate.range(of: pattern, options: [.caseInsensitive, .diacriticInsensitive]) == nil
    case .equals:
      let normalizedCandidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
      let normalizedPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
      return normalizedCandidate.compare(
        normalizedPattern,
        options: [.caseInsensitive, .diacriticInsensitive]
      ) == .orderedSame
    case .regex:
      guard let expression else { return false }
      let range = NSRange(candidate.startIndex..<candidate.endIndex, in: candidate)
      let deadline = ContinuousClock.now + .milliseconds(50)
      var matched = false
      expression.enumerateMatches(
        in: candidate, options: [.reportProgress], range: range
      ) { match, _, stop in
        if match != nil {
          matched = true
          stop.pointee = true
          return
        }
        if Task.isCancelled || ContinuousClock.now >= deadline {
          stop.pointee = true
        }
      }
      return matched
    }
  }
}

public enum RSSSmartViewEvaluator {
  public static func matches(
    _ view: RSSSmartView,
    header: RSSArticleHeader,
    feedByID: [UUID: RSSFeed],
    highlightedArticleIDs: Set<String>,
    now: Date = Date(),
    searchableTextProvider: ((RSSArticleHeader) -> String)? = nil
  ) -> Bool {
    if view.unreadOnly, header.isRead { return false }
    if view.starredOnly, !header.isStarred { return false }
    if view.hasHighlights, !highlightedArticleIDs.contains(header.id) { return false }
    if view.hasAudioEnclosure, !header.enclosures.contains(where: { $0.kind == .audio }) {
      return false
    }
    if let days = view.publishedWithinDays {
      let cutoff = now.addingTimeInterval(-TimeInterval(days) * 86_400)
      if (header.publishedAt ?? header.fetchedAt) < cutoff {
        return false
      }
    }
    if let requiredFolder = view.folder {
      guard feedByID[header.feedID]?.normalizedFolder == requiredFolder else {
        return false
      }
    }
    if !view.tags.isEmpty {
      let lowerHeaderTags = Set(header.tags.map { $0.lowercased() })
      for requiredTag in view.tags where !lowerHeaderTags.contains(requiredTag.lowercased()) {
        return false
      }
    }
    if !view.query.isEmpty {
      let searchableText =
        searchableTextProvider?(header)
        ?? [
          header.title,
          header.author ?? "",
          header.readableSummary,
          header.tags.joined(separator: " "),
        ].joined(separator: "\n")
      return RSSReaderFTSQueryBuilder.matches(searchableText: searchableText, query: view.query)
    }
    return true
  }
}
