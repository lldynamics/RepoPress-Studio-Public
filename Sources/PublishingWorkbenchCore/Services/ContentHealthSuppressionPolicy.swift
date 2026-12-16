import Foundation

/// The publishing preflight remains untouched. This policy only projects the health report.
enum ContentHealthSuppressionPolicy {
  static func apply(
    summaries: [DraftPreflightSummary], draftsByID: [UUID: ArticleDraft], profile: SiteProfile
  ) -> (summaries: [DraftPreflightSummary], suppressedIssues: [ContentHealthIssueOccurrence]) {
    var suppressed: [ContentHealthIssueOccurrence] = []
    let rules = profile.contentHealthSuppressions ?? []
    // Fingerprints hash article bodies; skip all of it for sites without rules.
    guard !rules.isEmpty else { return (summaries, []) }
    let rulesByID = Dictionary(grouping: rules.filter { $0.profileID == profile.id }, by: \.ruleID)
    guard !rulesByID.isEmpty else { return (summaries, []) }
    let visible = summaries.map { summary in
      guard let draft = draftsByID[summary.draftID], draft.siteProfileID == profile.id else {
        return summary
      }
      var result = summary
      result.issues = summary.issues.filter { issue in
        guard let ruleID = issue.ruleID, let candidates = rulesByID[ruleID],
          issue.canSuppressInContentHealth,
          candidates.contains(where: { $0.draftID == nil || $0.draftID == draft.id })
        else { return true }
        let occurrence = ContentHealthIssueOccurrence(
          issue: issue, draft: draft, draftTitle: summary.draftTitle
        )
        guard candidates.contains(where: { $0.matches(occurrence, profileID: profile.id) }) else {
          return true
        }
        suppressed.append(occurrence)
        return false
      }
      return result
    }
    return (visible, suppressed)
  }

  /// Whether one finding of `draft` matches a site rule, using the same
  /// occurrence fingerprint as the health report.
  static func isSuppressed(
    _ issue: PreflightIssue, draft: ArticleDraft, profile: SiteProfile
  ) -> Bool {
    let rules = profile.contentHealthSuppressions ?? []
    guard !rules.isEmpty, draft.siteProfileID == profile.id, let ruleID = issue.ruleID,
      issue.canSuppressInContentHealth,
      rules.contains(where: {
        $0.profileID == profile.id && $0.ruleID == ruleID
          && ($0.draftID == nil || $0.draftID == draft.id)
      })
    else { return false }
    let occurrence = ContentHealthIssueOccurrence(
      issue: issue, draft: draft, draftTitle: draft.title)
    return rules.contains { $0.matches(occurrence, profileID: profile.id) }
  }

  static func imageIssue(_ imageIssue: ImageWorkbenchIssue, report: ImageWorkbenchReport)
    -> PreflightIssue?
  {
    guard var issue = imageIssue.preflightIssue else { return nil }
    let rule: ContentHealthRuleID?
    switch imageIssue.kind {
    case .missingAltText: rule = .missingMediaAlt
    case .missingCaption: rule = .missingCaption
    case .largeFile: rule = .largeFile
    case .largeDimensions: rule = .largeDimensions
    case .unreferencedAttachment: rule = .unreferencedAttachment
    case .duplicateMarkdownReference: rule = .duplicateMarkdownReference
    case .missingCoverAttachment: rule = .missingCoverAttachment
    case .unregisteredMarkdownImage: rule = .unregisteredBodyImage
    default: rule = nil
    }
    issue.ruleID = rule?.rawValue
    let item = report.items.first { $0.attachmentID == imageIssue.attachmentID }
    issue.fingerprintContext = ContentHealthSuppression.key([
      imageIssue.kind.rawValue, imageIssue.attachmentID?.uuidString ?? "",
      String(item?.byteSize ?? 0), String(item?.dimensions?.width ?? 0),
      String(item?.dimensions?.height ?? 0), String(item?.duplicateReferenceCount ?? 0),
    ])
    return issue
  }

  static func linkIssues(for draft: ArticleDraft, report: SiteLinkAuditReport) -> [PreflightIssue] {
    let issues = report.preflightIssues(for: draft)
    guard !issues.isEmpty else { return [] }
    // Keep every finding (including advisory rows) in the existing evidence format.
    // Identical targets in the same article share the sorted evidence string.
    let items = Dictionary(
      grouping: report.items.lazy.filter { $0.draftID == draft.id }, by: \.target)
    var fingerprints: [String: String] = [:]
    return issues.map { issue in
      linkIssue(issue) { target in
        guard let target else { return linkFingerprint([]) }
        if let fingerprint = fingerprints[target] { return fingerprint }
        let fingerprint = linkFingerprint(items[target] ?? [])
        fingerprints[target] = fingerprint
        return fingerprint
      }
    }
  }

  static func linkIssue(_ original: PreflightIssue, draftID: UUID, report: SiteLinkAuditReport)
    -> PreflightIssue
  {
    linkIssue(original) { target in
      linkFingerprint(report.items.filter { $0.draftID == draftID && $0.target == target })
    }
  }

  private static func linkIssue(_ original: PreflightIssue, fingerprint: (String?) -> String)
    -> PreflightIssue
  {
    var issue = original
    switch issue.category {
    case .brokenInternalLink: issue.ruleID = ContentHealthRuleID.brokenInternalLink.rawValue
    case .unreachableExternalLink:
      issue.ruleID = ContentHealthRuleID.unreachableExternalLink.rawValue
    default: return issue
    }
    issue.fingerprintContext = fingerprint(issue.relatedValue)
    return issue
  }

  private static func linkFingerprint(_ items: [SiteLinkAuditItem]) -> String {
    ContentHealthSuppression.key(
      items.map { item in
        ContentHealthSuppression.key([
          item.kind.rawValue, item.target, String(item.statusCode ?? 0), item.finalTarget ?? "",
        ])
      }.sorted())
  }
}
