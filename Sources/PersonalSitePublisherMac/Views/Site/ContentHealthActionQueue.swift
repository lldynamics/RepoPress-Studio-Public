import Foundation
import PublishingWorkbenchCore

enum ContentHealthArticleGrouping: String, CaseIterable, Identifiable, Sendable {
  case actionQueue
  case automaticFix
  case site
  case file

  var id: String { rawValue }

  static var visibleCases: [Self] {
    allCases
  }

  var title: String {
    switch self {
    case .actionQueue: String(localized: "行动队列")
    case .automaticFix: String(localized: "按处理方式")
    case .site: String(localized: "按站点")
    case .file: String(localized: "按文件")
    }
  }

  var systemImage: String {
    switch self {
    case .actionQueue: "list.bullet.clipboard"
    case .automaticFix: "sparkles"
    case .site: "globe"
    case .file: "doc.text"
    }
  }
}

struct ContentHealthArticleRowModel: Identifiable, Sendable {
  let draftID: UUID
  let draftTitle: String
  let markdownPath: String
  let issues: [PreflightIssue]
  let errorCount: Int
  let warningCount: Int
  let aiFixItem: AIPublishingFixQueueItem?

  var id: UUID { draftID }
  var normalizedMarkdownPath: String { markdownPath.normalizedRelativePath() }

  init(
    summary: DraftPreflightSummary,
    issues: [PreflightIssue],
    aiFixItem: AIPublishingFixQueueItem?
  ) {
    var errorCount = 0
    var warningCount = 0
    for issue in issues {
      switch issue.severity {
      case .error:
        errorCount += 1
      case .warning:
        warningCount += 1
      case .info:
        break
      }
    }

    draftID = summary.draftID
    draftTitle = summary.draftTitle
    markdownPath = summary.markdownPath
    self.issues = issues
    self.errorCount = errorCount
    self.warningCount = warningCount
    self.aiFixItem = aiFixItem
  }
}

enum ContentHealthLayoutMetrics {
  static let regularHeaderMinimumPrimaryWidth: CGFloat = 1_040

  static func usesCompactHeader(
    availableWidth: CGFloat,
    usesSplitLayout: Bool
  ) -> Bool {
    let pageWidth = max(
      0,
      availableWidth - WorkbenchPageMetrics.horizontalPadding * 2
    )
    let primaryWidth = usesSplitLayout
      ? max(
          0,
          pageWidth - WorkbenchPageMetrics.operationalContextWidth - 16
        )
      : pageWidth
    return primaryWidth < regularHeaderMinimumPrimaryWidth
  }
}

/// Whether the site has nothing left to review. An unloaded maintenance
/// snapshot is not "clear" yet, so the full page stays until it arrives.
enum ContentHealthAllClear {
  static func isAllClear(
    errorCount: Int,
    warningCount: Int,
    siteIssueCount: Int,
    aiFixCount: Int,
    maintenanceItemCount: Int?
  ) -> Bool {
    guard let maintenanceItemCount else { return false }
    return errorCount == 0 && warningCount == 0 && siteIssueCount == 0 && aiFixCount == 0
      && maintenanceItemCount == 0
  }
}

/// Count cards describe the entire scanned site. List filters must never be
/// inputs here, and a retained maintenance report from another site is ignored.
struct ContentHealthSiteSummary: Equatable {
  let errorCount: Int
  let warningCount: Int
  let maintenanceCount: Int
  let passingDraftCount: Int

  var issueCount: Int { errorCount + warningCount }

  init(snapshot: ContentHealthSnapshot, maintenanceSnapshot: SiteMaintenanceSnapshot?) {
    errorCount = snapshot.errorCount
    warningCount = snapshot.warningCount
    passingDraftCount = snapshot.passingDraftCount
    maintenanceCount =
      maintenanceSnapshot?.profileID == snapshot.profileID
      ? maintenanceSnapshot?.report.actionItems.count ?? 0 : 0
  }
}
