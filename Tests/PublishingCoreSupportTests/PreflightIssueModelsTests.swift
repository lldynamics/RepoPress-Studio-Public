import Foundation
import PublishingCoreSupport
import XCTest

final class PreflightIssueModelsTests: XCTestCase {
  func testSeverityMetadataAndIssueClassificationProperties() {
    XCTAssertEqual(PreflightSeverity.allCases.map(\.id), ["error", "warning", "info"])
    XCTAssertEqual(PreflightSeverity.allCases.map(\.sortRank), [0, 1, 2])
    for severity in PreflightSeverity.allCases {
      XCTAssertFalse(severity.displayName.isEmpty)
    }

    let siteIssue = PreflightIssue(
      severity: .error,
      title: "Repo missing",
      message: "Configure repo",
      field: PreflightIssueField.repositoryPath.rawValue,
      category: .publicRisk,
      code: .remoteBaselineChanged
    )
    XCTAssertEqual(siteIssue.structuredField, .repositoryPath)
    XCTAssertTrue(siteIssue.isSiteSetupIssue)
    XCTAssertTrue(siteIssue.isPublicRiskIssue)
    XCTAssertTrue(siteIssue.isDeferredRemoteIssue)

    let legacyRemote = PreflightIssue(
      severity: .warning,
      title: "Remote",
      message: "Legacy field",
      field: "remoteBaseline"
    )
    XCTAssertFalse(legacyRemote.isSiteSetupIssue)
    XCTAssertFalse(legacyRemote.isPublicRiskIssue)
    XCTAssertTrue(legacyRemote.isDeferredRemoteIssue)
  }

  func testPublicRiskSummaryDeduplicatesSortsAndReportsStatus() {
    let empty = PublicRiskSummary(issues: [])
    XCTAssertTrue(empty.isClear)
    XCTAssertEqual(empty.issueCount, 0)
    XCTAssertFalse(empty.statusTitle.isEmpty)
    XCTAssertFalse(empty.statusMessage.isEmpty)

    let warningOnly = PublicRiskSummary(issues: [
      PreflightIssue(
        severity: .warning,
        title: "Local IP",
        message: "Internal IP",
        field: "body",
        category: .publicRisk
      ),
      PreflightIssue(
        severity: .error,
        title: "Non-risk",
        message: "Ignored",
        field: "title",
        category: .missingMediaAlt
      ),
    ])
    XCTAssertFalse(warningOnly.isClear)
    XCTAssertEqual(warningOnly.warningCount, 1)
    XCTAssertEqual(warningOnly.errorCount, 0)
    XCTAssertFalse(warningOnly.statusTitle.isEmpty)
    XCTAssertFalse(warningOnly.statusMessage.isEmpty)

    let mixed = PublicRiskSummary(issues: [
      PreflightIssue(
        severity: .warning, title: "B", message: "m", field: "body", category: .publicRisk),
      PreflightIssue(
        severity: .error, title: "Z", message: "m", field: nil, category: .publicRisk),
      PreflightIssue(
        severity: .error, title: "A", message: "m", field: nil, category: .publicRisk),
      PreflightIssue(
        severity: .error, title: "A", message: "dup", field: nil, category: .publicRisk),
    ])
    XCTAssertEqual(mixed.issueCount, 3)
    XCTAssertEqual(mixed.errorCount, 2)
    XCTAssertEqual(mixed.warningCount, 1)
    XCTAssertEqual(mixed.issues.map(\.title), ["A", "Z", "B"])
    XCTAssertFalse(mixed.statusTitle.isEmpty)
    XCTAssertFalse(mixed.statusMessage.isEmpty)
  }
}
