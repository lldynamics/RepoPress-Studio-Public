import Foundation
import PublishingGitCore
import XCTest

@testable import PublishingWorkbenchCore

final class LocalRepositoryGitStatusReadOnlyTests: XCTestCase {
  func testRepeatedStatusDoesNotRefreshTheIndexForUnchangedFileContents() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RepoPressReadOnlyStatus-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }

    try git(["init", "-b", "main"], rootURL: rootURL)
    try git(["config", "user.name", "RepoPress Tests"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.invalid"], rootURL: rootURL)
    let articleURL = rootURL.appendingPathComponent("article.md")
    try Data("# Unchanged article\n".utf8).write(to: articleURL)
    try git(["add", "article.md"], rootURL: rootURL)
    try git(["-c", "commit.gpgSign=false", "commit", "-m", "Initial"], rootURL: rootURL)

    let indexURL = rootURL.appendingPathComponent(".git/index")
    let originalIndex = try Data(contentsOf: indexURL)
    let originalIndexAttributes = try FileManager.default.attributesOfItem(atPath: indexURL.path)

    // A stale stat cache makes ordinary `git status` rewrite the index even
    // though the article content is unchanged. That write can restart the
    // repository watcher and cause an endless background scan cycle.
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)],
      ofItemAtPath: articleURL.path
    )

    let service = LocalRepositoryService()
    for _ in 0..<3 {
      let status = service.gitStatus(rootURL: rootURL)
      XCTAssertNotNil(status.branchStatus)
      XCTAssertTrue(status.changedFiles.isEmpty)
      XCTAssertEqual(try Data(contentsOf: indexURL), originalIndex)
      let attributes = try FileManager.default.attributesOfItem(atPath: indexURL.path)
      XCTAssertEqual(
        attributes[.modificationDate] as? Date,
        originalIndexAttributes[.modificationDate] as? Date
      )
    }

    // Suppressing the optional index refresh must not hide a real edit.
    try Data("# Edited article\n".utf8).write(to: articleURL)
    let changedStatus = service.gitStatus(rootURL: rootURL)
    XCTAssertEqual(changedStatus.changedFiles.map(\.destinationPath), ["article.md"])
    XCTAssertEqual(changedStatus.changedFiles.first?.kind, .modified)
    XCTAssertEqual(try Data(contentsOf: indexURL), originalIndex)
  }

  @discardableResult
  private func git(_ arguments: [String], rootURL: URL) throws -> String {
    try gitTestCommand(
      arguments,
      rootURL: rootURL,
      errorDomain: "LocalRepositoryGitStatusReadOnlyTests"
    )
  }
}

final class RepositoryRemotePublicationEvidenceTests: XCTestCase {
  func testLocalMirrorCannotProveHostedPublication() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    var hostedProfile = fixture.profile
    hostedProfile.repositoryBaseURL = "https://github.com"
    XCTAssertThrowsError(
      try RepositoryRemotePublicationEvidenceService().verify(profile: hostedProfile)
    ) { error in
      guard case RepositoryRemotePublicationEvidenceError.originMismatch = error else {
        return XCTFail("Expected hosted origin rejection")
      }
    }
  }

  func testSavedCredentialFallbackStillRequiresExactLocalCommitObjects() async throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    let sha = try git(["rev-parse", "HEAD"], at: fixture.worktreeURL)
    var profile = fixture.profile
    profile.repositoryBaseURL = "https://github.com"
    _ = try git(
      ["remote", "set-url", "origin", "https://github.com/owner/site.git"], at: fixture.worktreeURL)
    // Make ls-remote fail before connecting so the injected API transport supplies the branch tip.
    let offlineGit = fixture.baseURL.appendingPathComponent("offline-git")
    try """
    #!/bin/sh
    for argument do
      if [ "$argument" = "ls-remote" ]; then exit 128; fi
    done
    exec /usr/bin/git "$@"
    """.write(to: offlineGit, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: offlineGit.path)
    let tokens = KeychainTokenStore(
      service: "remote-evidence-test", accountPrefix: "test", inMemory: true)
    try tokens.saveRepositoryToken("fixture-token", for: profile)
    let service = RepositoryRemotePublicationEvidenceService(
      gitCommandRunner: GitCommandRunner(executableURL: offlineGit))
    let evidence = try await service.verifyAvailableRemote(
      profile: profile, suppliedCommitSHAs: [sha], tokenStore: tokens,
      remoteService: RemoteRepositoryPublishService(transport: EvidenceBranchTransport(sha: sha)))
    XCTAssertEqual(evidence.remoteSHA, sha)
    XCTAssertEqual(evidence.reachableCommitSHAs, [sha])
    do {
      _ = try await service.verifyAvailableRemote(
        profile: profile, tokenStore: tokens,
        remoteService: RemoteRepositoryPublishService(
          transport: EvidenceBranchTransport(sha: String(repeating: "f", count: 40))))
      XCTFail("An API response cannot substitute for a missing local commit object")
    } catch {}
  }

  func testReportsFreshRemoteTipAndOnlyRemoteAncestors() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    let baseline = try git(["rev-parse", "HEAD"], at: fixture.worktreeURL)
    try "ahead\n".write(
      to: fixture.worktreeURL.appendingPathComponent("article.md"), atomically: true,
      encoding: .utf8)
    _ = try git(["add", "article.md"], at: fixture.worktreeURL)
    _ = try git(["commit", "-m", "ahead"], at: fixture.worktreeURL)
    let ahead = try git(["rev-parse", "HEAD"], at: fixture.worktreeURL)

    let evidence = try RepositoryRemotePublicationEvidenceService(
      localFixtureRunner: GitCommandRunner()
    ).verify(
      profile: fixture.profile, suppliedCommitSHAs: [baseline, ahead])
    XCTAssertEqual(evidence.branch, "main")
    XCTAssertEqual(evidence.remoteSHA, baseline)
    XCTAssertEqual(evidence.headSHA, ahead)
    XCTAssertEqual(evidence.reachableCommitSHAs, [baseline])
  }

  func testDivergedSuppliedCommitIsExcludedAndRemoteCommitIsIncluded() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    try "local\n".write(
      to: fixture.worktreeURL.appendingPathComponent("article.md"), atomically: true,
      encoding: .utf8)
    _ = try git(["commit", "-am", "local"], at: fixture.worktreeURL)
    let local = try git(["rev-parse", "HEAD"], at: fixture.worktreeURL)
    let other = fixture.baseURL.appendingPathComponent("other")
    _ = try git(["clone", fixture.remoteURL.path, other.path], at: fixture.baseURL)
    _ = try git(["config", "user.email", "test@example.com"], at: other)
    _ = try git(["config", "user.name", "Test"], at: other)
    try "remote\n".write(
      to: other.appendingPathComponent("article.md"), atomically: true, encoding: .utf8)
    _ = try git(["commit", "-am", "remote"], at: other)
    let remote = try git(["rev-parse", "HEAD"], at: other)
    _ = try git(["push", "origin", "HEAD:main"], at: other)
    _ = try git(["fetch", "origin", "main"], at: fixture.worktreeURL)

    let evidence = try RepositoryRemotePublicationEvidenceService(
      localFixtureRunner: GitCommandRunner()
    ).verify(
      profile: fixture.profile, suppliedCommitSHAs: [local, remote])
    XCTAssertEqual(evidence.remoteSHA, remote)
    XCTAssertEqual(evidence.reachableCommitSHAs, [remote])
  }

  func testRejectsOriginIdentityMismatch() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    var profile = fixture.profile
    profile.repoName = "different"
    XCTAssertThrowsError(
      try RepositoryRemotePublicationEvidenceService(localFixtureRunner: GitCommandRunner()).verify(
        profile: profile)
    ) {
      XCTAssertTrue($0 is RepositoryRemotePublicationEvidenceError)
    }
  }

  func testReadsUTF8BlobAtVerifiedRemoteTip() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    let baseline = try git(["rev-parse", "HEAD"], at: fixture.worktreeURL)
    let evidence = try RepositoryRemotePublicationEvidenceService(
      localFixtureRunner: GitCommandRunner()
    ).verify(
      profile: fixture.profile, suppliedCommitSHAs: [baseline])
    let blob = try RepositoryRemotePublicationEvidenceService(
      localFixtureRunner: GitCommandRunner()
    ).readUTF8Blob(
      path: "article.md", from: evidence)
    XCTAssertEqual(blob.utf8, "published\n")
    XCTAssertEqual(
      blob.blobOID, try git(["rev-parse", "\(baseline):article.md"], at: fixture.worktreeURL))
  }

  private struct Fixture {
    let baseURL: URL
    let worktreeURL: URL
    let remoteURL: URL
    let profile: SiteProfile
  }

  private func makeFixture() throws -> Fixture {
    let base = FileManager.default.temporaryDirectory
      .appendingPathComponent("RemoteEvidence-\(UUID().uuidString)", isDirectory: true)
    let owner = base.appendingPathComponent("owner", isDirectory: true)
    let remote = owner.appendingPathComponent("site.git", isDirectory: true)
    let worktree = base.appendingPathComponent("work", isDirectory: true)
    try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: true)
    _ = try git(["init", "--bare", "--initial-branch=main", remote.path], at: base)
    _ = try git(["clone", remote.path, worktree.path], at: base)
    _ = try git(["config", "user.email", "test@example.com"], at: worktree)
    _ = try git(["config", "user.name", "Test"], at: worktree)
    try "published\n".write(
      to: worktree.appendingPathComponent("article.md"), atomically: true, encoding: .utf8)
    _ = try git(["add", "article.md"], at: worktree)
    _ = try git(["commit", "-m", "baseline"], at: worktree)
    _ = try git(["push", "origin", "HEAD:main"], at: worktree)
    let profile = SiteProfile(
      name: "Test", repositoryBaseURL: remote.absoluteString,
      localRepositoryRootPath: worktree.path,
      repoOwner: "owner", repoName: "site", branch: "main")
    return Fixture(baseURL: base, worktreeURL: worktree, remoteURL: remote, profile: profile)
  }

  @discardableResult
  private func git(_ arguments: [String], at root: URL) throws -> String {
    let result = GitCommandRunner(timeout: 10).run(arguments, rootURL: root)
    guard result.terminationStatus == 0 else {
      throw NSError(
        domain: "RepositoryRemotePublicationEvidenceTests", code: Int(result.terminationStatus),
        userInfo: [NSLocalizedDescriptionKey: result.output])
    }
    return result.standardOutput.trimmedForPublishing
  }
}

private struct EvidenceBranchTransport: RemoteRepositoryHTTPTransport {
  let sha: String
  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    XCTAssertEqual(request.httpMethod, "GET")
    XCTAssertTrue(request.url?.path.hasSuffix("/git/ref/heads/main") == true)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-token")
    let url = try XCTUnwrap(request.url)
    let response = try XCTUnwrap(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data("{\"object\":{\"sha\":\"\(sha)\"}}".utf8), response)
  }
}
