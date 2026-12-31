import Foundation
import PublishingWorkbenchCore

struct ContentHealthArticlePresentation: Sendable {
  let snapshotID: UUID
  let filter: ContentHealthContextFilter
  let severityFilter: ContentHealthSeverityFilter
  let rows: [ContentHealthArticleRowModel]
  let siteIssues: [PreflightIssue]
  let duplicatePathDraftIDs: Set<UUID>

  init(
    snapshot: ContentHealthSnapshot,
    filter: ContentHealthContextFilter,
    severityFilter: ContentHealthSeverityFilter
  ) {
    var aiFixItemByDraftID: [UUID: AIPublishingFixQueueItem] = [:]
    for item in snapshot.aiFixQueueItems where aiFixItemByDraftID[item.draftID] == nil {
      aiFixItemByDraftID[item.draftID] = item
    }

    let sourceSummaries: [DraftPreflightSummary]
    switch filter {
    case .overview, .maintenance:
      sourceSummaries = snapshot.contentHealthSummaries
    case .publicRisks:
      sourceSummaries = snapshot.publicRiskDraftSummaries
    case .aiFixes:
      sourceSummaries = snapshot.contentHealthSummaries.filter {
        aiFixItemByDraftID[$0.draftID] != nil
      }
    case .siteIssues:
      sourceSummaries = []
    }

    let rows = sourceSummaries.compactMap { summary -> ContentHealthArticleRowModel? in
      let sourceIssues: [PreflightIssue]
      switch filter {
      case .publicRisks:
        sourceIssues = summary.publicRiskIssues
      case .overview:
        switch severityFilter {
        case .all:
          sourceIssues = summary.issues.filter { $0.severity != .info }
        case .optimizations:
          sourceIssues = summary.optionalOptimizationIssues
        case .errors, .warnings:
          sourceIssues = summary.blockingIssues
        }
      case .aiFixes, .siteIssues, .maintenance:
        sourceIssues =
          severityFilter == .optimizations
          ? summary.optionalOptimizationIssues
          : summary.blockingIssues
      }
      let issues = severityFilter.filter(sourceIssues)
      guard !issues.isEmpty else { return nil }
      return ContentHealthArticleRowModel(
        summary: summary,
        issues: issues,
        aiFixItem: severityFilter == .optimizations ? nil : aiFixItemByDraftID[summary.draftID]
      )
    }

    // Keep only the membership needed by the slug inspector. Match the
    // last row for a repeated draft ID, just as the previous lookup did.
    var pathByID: [UUID: String] = [:]
    var seen = Set<String>()
    var duplicates = Set<String>()
    for row in rows {
      let path = row.normalizedMarkdownPath
      pathByID[row.draftID] = path
      if !seen.insert(path).inserted { duplicates.insert(path) }
    }
    duplicatePathDraftIDs =
      duplicates.isEmpty
      ? []
      : Set(
        pathByID.compactMap { duplicates.contains($0.value) ? $0.key : nil })
    snapshotID = snapshot.id
    self.filter = filter
    self.severityFilter = severityFilter
    self.rows = rows
    siteIssues = severityFilter.filter(snapshot.sitePreflightIssues)
  }

  func matches(
    snapshotID: UUID,
    filter: ContentHealthContextFilter,
    severityFilter: ContentHealthSeverityFilter
  ) -> Bool {
    self.snapshotID == snapshotID
      && self.filter == filter
      && self.severityFilter == severityFilter
  }
}

struct ContentHealthPresentationService: Sendable {
  func snapshot(
    profileID: UUID,
    profileName: String,
    report: ContentHealthReport,
    generatedAt: Date = Date()
  ) async throws -> ContentHealthSnapshot {
    let task = Task.detached(priority: .utility) {
      try Task.checkCancellation()
      var errorCount = report.sitePreflightIssues.reduce(into: 0) { count, issue in
        if issue.severity == .error && !issue.isOptionalOptimization { count += 1 }
      }
      var warningCount = report.sitePreflightIssues.reduce(into: 0) { count, issue in
        if issue.severity == .warning && !issue.isOptionalOptimization { count += 1 }
      }
      var optimizationCount = report.sitePreflightIssues.count { $0.isOptionalOptimization }
      var passingDraftCount = 0
      for summary in report.draftSummaries {
        try Task.checkCancellation()
        var draftHasBlockingIssue = false
        for issue in summary.issues {
          switch issue.severity {
          case .error:
            if issue.isOptionalOptimization {
              optimizationCount += 1
            } else {
              errorCount += 1
              draftHasBlockingIssue = true
            }
          case .warning:
            if issue.isOptionalOptimization {
              optimizationCount += 1
            } else {
              warningCount += 1
              draftHasBlockingIssue = true
            }
          case .info:
            break
          }
        }
        if !draftHasBlockingIssue {
          passingDraftCount += 1
        }
      }
      return ContentHealthSnapshot(
        id: UUID(),
        generatedAt: generatedAt,
        profileID: profileID,
        profileName: profileName,
        publicRiskDraftSummaries: report.publicRiskDraftSummaries,
        aiFixQueueItems: report.aiFixQueueItems,
        sitePreflightIssues: report.sitePreflightIssues,
        contentHealthSummaries: report.draftSummaries,
        slugChangeImpacts: report.slugChangeImpacts,
        errorCount: errorCount,
        warningCount: warningCount,
        optimizationCount: optimizationCount,
        passingDraftCount: passingDraftCount,
        suppressedIssues: report.suppressedIssues
      )
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  func articlePresentation(
    snapshot: ContentHealthSnapshot,
    filter: ContentHealthContextFilter,
    severityFilter: ContentHealthSeverityFilter
  ) async throws -> ContentHealthArticlePresentation {
    let task = Task.detached(priority: .utility) {
      try Task.checkCancellation()
      return ContentHealthArticlePresentation(
        snapshot: snapshot,
        filter: filter,
        severityFilter: severityFilter
      )
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }
}
