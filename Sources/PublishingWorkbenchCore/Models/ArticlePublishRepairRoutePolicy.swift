import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

extension PublishReadinessTarget {
  public static func preflight(_ issue: PreflightIssue) -> Self {
    if issue.structuredField == .body, let range = issue.bodyRange {
      return .body(query: issue.relatedValue, range: range)
    }
    let bodyQuery =
      issue.structuredField == .body && issue.category == .unregisteredBodyImage
      ? issue.relatedValue
      : nil
    return field(issue.field, bodyQuery: bodyQuery)
  }

  public static func image(_ issue: ImageWorkbenchIssue) -> Self {
    if let id = issue.attachmentID { return .images(attachmentID: id) }
    if issue.preflightIssue?.structuredField == .body {
      return .body(query: issue.relatedValue)
    }
    return .images(attachmentID: nil)
  }

  public static func seo(_ finding: SEOAuditFinding) -> Self {
    guard finding.field != nil else { return .seo }
    return field(finding.field)
  }

  private static func field(_ field: String?, bodyQuery: String? = nil) -> Self {
    switch field.flatMap(PreflightIssueField.init(rawValue:)) {
    case .body: return .body(query: bodyQuery)
    case .attachments, .cover, .coverAlt: return .images(attachmentID: nil)
    case .repository, .repositoryPath, .repositoryToken, .contentRoot,
      .assetRoot, .markdownPathPattern, .siteKind:
      return .repository
    case .jsonLD: return .seo
    default: return .metadata(field: field)
    }
  }
}
