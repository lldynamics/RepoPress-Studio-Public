import Foundation
import PublishingCoreSupport

public struct DraftPreflightSummary: Identifiable, Codable, Hashable, Sendable {
  public var id: UUID { draftID }

  public var draftID: UUID
  public var draftTitle: String
  public var markdownPath: String
  public var issues: [PreflightIssue]

  public init(
    draftID: UUID,
    draftTitle: String,
    markdownPath: String,
    issues: [PreflightIssue]
  ) {
    self.draftID = draftID
    self.draftTitle = draftTitle
    self.markdownPath = markdownPath
    self.issues = issues
  }

  public var blockingIssues: [PreflightIssue] {
    issues.filter { $0.severity != .info && !$0.isOptionalOptimization }
  }

  public var optionalOptimizationIssues: [PreflightIssue] {
    issues.filter(\.isOptionalOptimization)
  }

  public var optimizationCount: Int {
    optionalOptimizationIssues.count
  }

  public var publicRiskSummary: PublicRiskSummary {
    PublicRiskSummary(issues: issues)
  }

  public var publicRiskIssues: [PreflightIssue] {
    publicRiskSummary.issues
  }

  public var publicRiskErrorCount: Int {
    publicRiskSummary.errorCount
  }

  public var publicRiskWarningCount: Int {
    publicRiskSummary.warningCount
  }

  public var errorCount: Int {
    blockingIssues.filter { $0.severity == .error }.count
  }

  public var warningCount: Int {
    blockingIssues.filter { $0.severity == .warning }.count
  }

  public var isPassing: Bool {
    errorCount == 0 && warningCount == 0
  }
}

public struct ContentHealthReport: Sendable {
  public var sitePreflightIssues: [PreflightIssue]
  public var draftSummaries: [DraftPreflightSummary]
  public var publicRiskSummary: PublicRiskSummary
  public var publicRiskDraftSummaries: [DraftPreflightSummary]
  public var aiFixQueueItems: [AIPublishingFixQueueItem]
  public var slugChangeImpacts: [UUID: SlugChangeImpact]
  public var suppressedIssues: [ContentHealthIssueOccurrence]

  public init(
    sitePreflightIssues: [PreflightIssue],
    draftSummaries: [DraftPreflightSummary],
    publicRiskSummary: PublicRiskSummary,
    publicRiskDraftSummaries: [DraftPreflightSummary],
    aiFixQueueItems: [AIPublishingFixQueueItem],
    slugChangeImpacts: [UUID: SlugChangeImpact] = [:],
    suppressedIssues: [ContentHealthIssueOccurrence] = []
  ) {
    self.sitePreflightIssues = sitePreflightIssues
    self.draftSummaries = draftSummaries
    self.publicRiskSummary = publicRiskSummary
    self.publicRiskDraftSummaries = publicRiskDraftSummaries
    self.aiFixQueueItems = aiFixQueueItems
    self.slugChangeImpacts = slugChangeImpacts
    self.suppressedIssues = suppressedIssues
  }
}

public struct ContentHealthDraftPresentation: Hashable, Sendable {
  public var title: String
  public var markdownPath: String

  public init(title: String, markdownPath: String) {
    self.title = title
    self.markdownPath = markdownPath
  }
}
