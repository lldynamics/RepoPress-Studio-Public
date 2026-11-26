import XCTest

@testable import PublishingGitCore

final class RepositoryFrozenSnapshotCommandPolicyTests: XCTestCase {
  func testFrozenCommitPlansPinContentAndBothProviderVersions() throws {
    let sha = String(repeating: "a", count: 40)
    for provider in RepositoryProvider.allCases {
      let plan = try XCTUnwrap(
        RepositoryFileSnapshotCommandPolicy().plan(
          for:
            RepositoryFileSnapshotCommandInput(
              provider: provider, commitSHA: sha,
              exactRepositoryPath: "content/a.md")))
      XCTAssertEqual(plan.contentArguments.last, "\(sha):content/a.md")
      XCTAssertTrue(
        plan.versionArguments.contains(provider == .github ? "\(sha):content/a.md" : sha))
      XCTAssertFalse(plan.versionArguments.contains(where: { $0.contains("refs/remotes/") }))
    }
  }

  func testFrozenCommitRejectsRevisionExpressions() {
    for reference in ["HEAD", "origin/main", "--output=foreign", String(repeating: "g", count: 40)]
    {
      XCTAssertNil(
        RepositoryFileSnapshotCommandPolicy().plan(
          for:
            RepositoryFileSnapshotCommandInput(
              provider: .github, commitSHA: reference,
              exactRepositoryPath: "content/a.md")))
    }
  }
}
