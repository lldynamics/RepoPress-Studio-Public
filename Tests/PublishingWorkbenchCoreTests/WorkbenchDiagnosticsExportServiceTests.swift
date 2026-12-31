import XCTest

@testable import PublishingWorkbenchCore

final class WorkbenchDiagnosticsExportServiceTests: XCTestCase {
  func testSharedDiagnosticsStripMultilineKeysAndProxyCredentials() {
    let input = [
      "proxy-authorization: Basic encoded-value", "Authorization: Token provider-value",
      "glpat-" + String(repeating: "a", count: 24), "-----BEGIN DSA " + "PRIVATE KEY-----",
      "private-material", "-----END DSA PRIVATE KEY-----", "visible",
    ].joined(separator: "\n")
    for output in [
      WorkbenchDiagnosticsExportService.redactedText(input),
      DeploymentLogExcerptPolicy.redactedAndBoundedMessage(input),
    ] {
      XCTAssertTrue(output.contains("visible"))
      for secret in ["encoded-value", "provider-value", "glpat-", "private-material"] {
        XCTAssertFalse(output.contains(secret))
      }
    }
  }

  func testQuotedCredentialsAreRemovedWithoutLosingAdjacentFields() {
    let input = #"{"api_key":"one, two","access_token":"a\"b c","password":"four","ok":42}"#
    let result = WorkbenchDiagnosticsExportService.redactedText(input)
    XCTAssertEqual(result.components(separatedBy: "[REDACTED]").count, 4)
    for value in ["one", "two", "a\\\"b", "four"] { XCTAssertFalse(result.contains(value)) }
    XCTAssertTrue(result.contains(#""ok":42"#))
  }

  func testSanitizedContextRemovesURLsUsernamesAndCredentialValues() {
    let context = WorkbenchDiagnosticsContext(
      appVersion: "1.0",
      buildVersion: "42",
      isSafeMode: false,
      hasPersistenceRecoveryMessage: false,
      draftCount: 1,
      pendingDraftRecoveryCount: 0,
      profileCount: 1,
      activeSiteKind: "Zola",
      repositoryProvider: "GitHub",
      hasLocalRepository: true,
      hasRepositoryToken: true,
      hasDeploymentToken: true,
      lastSaveStatus: "失败",
      statusMessages: [
        "remote=https://alice:url-secret@example.com/site.git?token=url-token",
        "Authorization: Bearer bearer-secret token=token-secret sk-abcdefghijklmnopqrstuvwxyz",
      ]
    )

    let sanitized = WorkbenchDiagnosticsExportService.sanitized(context)
    let text = sanitized.statusMessages.joined(separator: "\n")

    XCTAssertFalse(text.contains("alice"))
    XCTAssertFalse(text.contains("url-secret"))
    XCTAssertFalse(text.contains("url-token"))
    XCTAssertFalse(text.contains("bearer-secret"))
    XCTAssertFalse(text.contains("token-secret"))
    XCTAssertFalse(text.contains("sk-abcdefghijklmnopqrstuvwxyz"))
    XCTAssertTrue(text.contains("https://example.com/site.git"))
    XCTAssertTrue(text.contains("[REDACTED]"))
  }

  func testUserInitiatedExportCreatesZipWithoutWorkspaceContent() throws {
    let directoryURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "DiagnosticsExport")
    defer { try? FileManager.default.removeItem(at: directoryURL) }
    let context = WorkbenchDiagnosticsContext(
      appVersion: "1.0",
      buildVersion: "42",
      isSafeMode: true,
      hasPersistenceRecoveryMessage: true,
      draftCount: 4,
      pendingDraftRecoveryCount: 1,
      profileCount: 2,
      activeSiteKind: "Zola",
      repositoryProvider: "GitHub",
      hasLocalRepository: true,
      hasRepositoryToken: true,
      hasDeploymentToken: true,
      lastSaveStatus: "已保存",
      statusMessages: ["正文不应进入诊断包：这是用户草稿正文。"]
    )

    let archiveURL = try WorkbenchDiagnosticsExportService().export(
      context: context,
      to: directoryURL
    )

    XCTAssertTrue(FileManager.default.fileExists(atPath: archiveURL.path))
    XCTAssertGreaterThan(try Data(contentsOf: archiveURL).count, 0)
    XCTAssertTrue(archiveURL.lastPathComponent.hasPrefix("RepoPress-Diagnostics-"))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: directoryURL.appendingPathComponent("workbench.json").path))
  }
}
