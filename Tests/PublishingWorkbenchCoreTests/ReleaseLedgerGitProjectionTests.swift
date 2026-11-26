import XCTest

@testable import PublishingWorkbenchCore

final class ReleaseLedgerGitProjectionTests: XCTestCase {
  func testGitHistoryCreatesLedgerEntryFromCommitTagAndLightweightNote() throws {
    let commitSHA = String(repeating: "a", count: 40)
    let releaseID = UUID(uuidString: "A18A929C-B4B0-44A9-81F0-D3379BC95D90")!
    let commitDate = Date(timeIntervalSince1970: 1_800_000_000)
    var profile = SiteProfile.defaultProfile
    profile.name = "Git First Site"
    profile.branch = "main"

    let history = RepositoryReleaseHistorySnapshot(
      commits: [
        RepositoryCommitInfo(
          sha: commitSHA,
          shortSHA: String(commitSHA.prefix(8)),
          author: "Release Bot",
          date: commitDate,
          message: "Publish from Git\n\nDetails"
        )
      ],
      tags: [
        RepositoryReleaseTag(
          name: "v1.2.0",
          objectSHA: commitSHA,
          subject: "Version 1.2.0"
        )
      ],
      notes: [
        RepositoryReleaseNote(
          commitSHA: commitSHA,
          rawJSON: "{\"schema\":1}",
          metadata: [
            "releaseID": releaseID.uuidString,
            "kind": ReleaseRecordKind.remoteDirectCommit.rawValue,
            "title": "Production publish",
            "channel": "production",
          ]
        )
      ],
      historyAvailability: .available,
      notesAvailability: .available
    )

    let ledger = ReleaseLedgerService().ledger(
      releaseRecords: [],
      deploymentStatusSnapshots: [:],
      repositoryHistory: history,
      repositoryProfile: profile
    )

    let entry = try XCTUnwrap(ledger.entries.first)
    XCTAssertEqual(entry.id, releaseID)
    XCTAssertEqual(entry.record.kind, .remoteDirectCommit)
    XCTAssertEqual(entry.record.title, "Production publish")
    XCTAssertEqual(entry.record.commitSHA, commitSHA)
    XCTAssertEqual(entry.record.createdAt, commitDate)
    XCTAssertEqual(entry.record.siteProfileID, profile.id)
    XCTAssertTrue(entry.record.summary.contains("v1.2.0"))
    XCTAssertTrue(entry.record.summary.contains("production"))
    XCTAssertEqual(entry.status, .pendingDeployment)
  }

  func testGitHistoryReconcilesExistingMetadataWithoutDuplicatingCommit() throws {
    let commitSHA = String(repeating: "b", count: 40)
    let recordID = UUID()
    let gitDate = Date(timeIntervalSince1970: 1_700_000_000)
    let record = ReleaseRecord(
      id: recordID,
      kind: .remoteDirectCommit,
      title: "App metadata title",
      summary: "App-only deployment context",
      commitSHA: commitSHA.uppercased(),
      createdAt: Date(timeIntervalSince1970: 123)
    )
    let history = RepositoryReleaseHistorySnapshot(
      commits: [
        RepositoryCommitInfo(
          sha: commitSHA,
          shortSHA: String(commitSHA.prefix(8)),
          author: "Git Author",
          date: gitDate,
          message: "Git subject"
        )
      ],
      historyAvailability: .available,
      notesAvailability: .unavailable
    )

    let ledger = ReleaseLedgerService().ledger(
      releaseRecords: [record],
      deploymentStatusSnapshots: [:],
      repositoryHistory: history,
      repositoryProfile: .defaultProfile
    )

    XCTAssertEqual(ledger.entries.count, 1)
    let projected = try XCTUnwrap(ledger.entries.first?.record)
    XCTAssertEqual(projected.id, recordID)
    XCTAssertEqual(projected.commitSHA, commitSHA)
    XCTAssertEqual(projected.createdAt, gitDate)
    XCTAssertEqual(projected.title, "App metadata title")
    XCTAssertEqual(projected.summary, "App-only deployment context")
  }

  func testUnavailableGitHistoryKeepsLegacyLedgerUnchanged() throws {
    let record = ReleaseRecord(
      kind: .remotePublishFailure,
      title: "Offline failure",
      summary: "Keep recovery metadata"
    )
    let history = RepositoryReleaseHistorySnapshot(
      historyAvailability: .unavailable,
      notesAvailability: .unavailable
    )

    let ledger = ReleaseLedgerService().ledger(
      releaseRecords: [record],
      deploymentStatusSnapshots: [:],
      repositoryHistory: history,
      repositoryProfile: .defaultProfile
    )

    XCTAssertEqual(ledger.entries.map(\.id), [record.id])
    XCTAssertEqual(ledger.entries.first?.record, record)
  }
}

final class ReleaseLedgerRemoteProjectionTests: XCTestCase {
  func testTrackedReleaseIsNotRewrittenByGitHistoryProjection() throws {
    let profile = SiteProfile.defaultProfile
    let sha = String(repeating: "a", count: 40)
    let request = ArticlePublishTrackingRequest(profile: profile)
    let record = ReleaseRecord(
      kind: .remoteDirectCommit, title: "Frozen", summary: "",
      siteProfileID: profile.id, branchName: profile.branch, targetBranch: profile.branch,
      commitSHA: sha, articlePublishTrackingRequest: request,
      localWriteResolutionCutoff: request.startedAt)
    let projected = try XCTUnwrap(
      ReleaseLedgerService().ledger(
        releaseRecords: [record], deploymentStatusSnapshots: [:],
        repositoryHistory: history(commitSHA: sha),
        repositoryProfile: profile, remoteCommitSHAs: [sha]
      ).entries.first)
    XCTAssertEqual(projected.record, record)
  }

  func testVerifiedGitDirectCommitProjectsAsRemoteAndWaitsForDeployment() throws {
    let sha = String(repeating: "a", count: 40)
    let profile = SiteProfile.defaultProfile
    let history = history(
      commitSHA: sha,
      metadata: [
        "kind": ReleaseRecordKind.directCommit.rawValue,
        "title": "Published from Git",
      ])

    let entry = try XCTUnwrap(
      ReleaseLedgerService().ledger(
        releaseRecords: [],
        deploymentStatusSnapshots: [:],
        repositoryHistory: history,
        repositoryProfile: profile,
        remoteCommitSHAs: [sha.uppercased()]
      ).entries.first
    )

    XCTAssertEqual(entry.record.kind, .remoteDirectCommit)
    XCTAssertEqual(entry.record.branchName, profile.branch)
    XCTAssertEqual(entry.record.targetBranch, profile.branch)
    XCTAssertEqual(entry.status, .pendingDeployment)
    XCTAssertEqual(entry.deploymentStatus, nil)
  }

  func testVerifiedLegacyDirectCommitProjectsAsRemoteWithBranchIdentity() throws {
    let sha = String(repeating: "b", count: 40)
    let profile = SiteProfile.defaultProfile
    let legacy = ReleaseRecord(
      kind: .directCommit,
      title: "Legacy commit",
      summary: "Local record",
      siteProfileID: profile.id,
      branchName: nil,
      targetBranch: nil,
      commitSHA: sha
    )

    let entry = try XCTUnwrap(
      ReleaseLedgerService().ledger(
        releaseRecords: [legacy],
        deploymentStatusSnapshots: [:],
        repositoryHistory: history(commitSHA: sha),
        repositoryProfile: profile,
        remoteCommitSHAs: [sha]
      ).entries.first
    )

    XCTAssertEqual(entry.record.kind, ReleaseRecordKind.remoteDirectCommit)
    XCTAssertEqual(entry.record.branchName, profile.branch)
    XCTAssertEqual(entry.record.targetBranch, profile.branch)
    XCTAssertEqual(entry.status, ReleaseLedgerStatus.pendingDeployment)
  }

  func testUnverifiedUnknownAndAheadCommitsRemainLocalOnly() throws {
    let knownSHA = String(repeating: "c", count: 40)
    let aheadSHA = String(repeating: "d", count: 40)
    let unknownSHA = String(repeating: "e", count: 40)
    let profile = SiteProfile.defaultProfile
    let records = [
      ReleaseRecord(
        kind: .directCommit, title: "Ahead", summary: "", siteProfileID: profile.id,
        commitSHA: aheadSHA
      ),
      ReleaseRecord(
        kind: .directCommit, title: "Unknown", summary: "", siteProfileID: profile.id,
        commitSHA: unknownSHA
      ),
    ]

    let entries = ReleaseLedgerService().ledger(
      releaseRecords: records,
      deploymentStatusSnapshots: [:],
      repositoryHistory: history(commitSHA: knownSHA),
      repositoryProfile: profile,
      remoteCommitSHAs: [aheadSHA, unknownSHA]
    ).entries

    XCTAssertEqual(entries.count, 3)
    XCTAssertTrue(entries.allSatisfy { $0.record.kind == .directCommit })
    XCTAssertTrue(entries.allSatisfy { $0.status == .localOnly })
  }

  func testOldRepositoryIdentityCannotBePromotedByCurrentRemote() throws {
    let sha = String(repeating: "f", count: 40)
    let profile = SiteProfile.defaultProfile
    let record = ReleaseRecord(
      kind: .directCommit, title: "Old repository", summary: "", siteProfileID: profile.id,
      repoOwner: "previous-owner", repoName: "previous-repository", commitSHA: sha)
    let entry = try XCTUnwrap(
      ReleaseLedgerService().ledger(
        releaseRecords: [record], deploymentStatusSnapshots: [:],
        repositoryHistory: history(commitSHA: sha), repositoryProfile: profile,
        remoteCommitSHAs: [sha]
      ).entries.first)
    XCTAssertEqual(entry.record.kind, .directCommit)
  }

  func testWrongProfileAndUnavailableHistoryDoNotPromote() throws {
    let sha = String(repeating: "f", count: 40)
    let selectedProfile = SiteProfile.defaultProfile
    var otherProfile = SiteProfile.defaultProfile
    otherProfile.id = UUID()
    let wrongProfileRecord = ReleaseRecord(
      kind: .directCommit,
      title: "Other profile",
      summary: "",
      siteProfileID: otherProfile.id,
      commitSHA: sha
    )
    let service = ReleaseLedgerService()

    let wrongProfileEntry = try XCTUnwrap(
      service.ledger(
        releaseRecords: [wrongProfileRecord], deploymentStatusSnapshots: [:],
        repositoryHistory: history(commitSHA: sha), repositoryProfile: selectedProfile,
        remoteCommitSHAs: [sha]
      ).entries.first
    )
    XCTAssertEqual(wrongProfileEntry.record.kind, ReleaseRecordKind.directCommit)
    XCTAssertEqual(wrongProfileEntry.status, ReleaseLedgerStatus.localOnly)

    let unavailableEntry = try XCTUnwrap(
      service.ledger(
        releaseRecords: [wrongProfileRecord], deploymentStatusSnapshots: [:],
        repositoryHistory: RepositoryReleaseHistorySnapshot(
          commits: [], historyAvailability: .unavailable, notesAvailability: .unavailable),
        repositoryProfile: selectedProfile,
        remoteCommitSHAs: [sha]
      ).entries.first
    )
    XCTAssertEqual(unavailableEntry.record.kind, ReleaseRecordKind.directCommit)
    XCTAssertEqual(unavailableEntry.status, ReleaseLedgerStatus.localOnly)
  }

  func testVerifiedCommitAloneCannotBeSucceeded() throws {
    let sha = String(repeating: "1", count: 40)
    let profile = SiteProfile.defaultProfile
    let entry = try XCTUnwrap(
      ReleaseLedgerService().ledger(
        releaseRecords: [], deploymentStatusSnapshots: [:],
        repositoryHistory: history(commitSHA: sha), repositoryProfile: profile,
        remoteCommitSHAs: [sha]
      ).entries.first
    )

    XCTAssertNotEqual(entry.status, ReleaseLedgerStatus.succeeded)
    XCTAssertEqual(entry.status, ReleaseLedgerStatus.pendingDeployment)
  }

  private func history(
    commitSHA: String,
    metadata: [String: String] = [:]
  ) -> RepositoryReleaseHistorySnapshot {
    RepositoryReleaseHistorySnapshot(
      commits: [
        RepositoryCommitInfo(
          sha: commitSHA,
          shortSHA: String(commitSHA.prefix(8)),
          author: "Remote",
          date: Date(timeIntervalSince1970: 1_800_000_000),
          message: "Publish"
        )
      ],
      notes: [
        RepositoryReleaseNote(
          commitSHA: commitSHA, rawJSON: "{}", metadata: metadata
        )
      ],
      historyAvailability: .available,
      notesAvailability: .available
    )
  }
}

final class ExternalPublicationActionResolutionTests: XCTestCase {
  func testOnlyVerifiedCurrentEditionRetiresOlderSinglePathActions() throws {
    let profile = SiteProfile.defaultProfile
    let sha = String(repeating: "a", count: 40)
    let cutoff = Date(timeIntervalSince1970: 100)
    var draft = ArticleDraft(
      siteProfileID: profile.id, title: "Current", slug: "current", draft: false,
      bodyMarkdown: "Current body")
    let path = profile.markdownPath(for: draft)
    let digest = draft.renderedRepositoryContentDigest(profile: profile)
    draft.confirmRepositoryBinding(
      profile: profile, repositoryPath: path, remoteRevision: "blob", renderedContentDigest: digest)
    let target = RepositoryWorktreeArticleVerificationTarget(
      draftID: draft.id, title: draft.title, summary: draft.summary, markdownPath: path,
      sourceDocumentDigest: digest)
    var remote = try XCTUnwrap(
      ReleaseRecord.confirmedWorktreePush(
        result: RepositoryWorktreePublishResult(
          commitSHA: sha, branch: profile.branch, pushed: true, remoteCommitSHA: sha,
          committedPaths: [path]),
        profile: profile, article: target, trackingRequested: true))
    remote.articlePublishTrackingRequest = ArticlePublishTrackingRequest(
      profile: profile, now: cutoff)
    remote.localWriteResolutionCutoff = cutoff
    remote.createdAt = cutoff
    let article = try XCTUnwrap(remote.articleVerificationTargets.first)
    let snapshot = DeploymentStatusSnapshot(
      profileID: profile.id, releaseRecordID: remote.id, provider: .custom,
      level: .success, title: "Verified", message: "", siteURLText: nil, signals: [],
      expectedBranch: profile.branch, expectedCommitSHA: sha, attributionVerified: true,
      platformLevel: .success,
      articleResults: [
        DeploymentArticleVerificationResult(
          target: article,
          signals: [
            DeploymentStatusSignal(
              level: .success, title: "", message: "", verifiedSourceDocumentDigest: digest)
          ])
      ])
    let old = ReleaseRecord(
      kind: .localWrite, title: "Old", summary: "",
      siteProfileID: profile.id, draftID: draft.id, sourceDocumentDigest: "old-digest",
      markdownPath: path,
      changedPaths: [path], repositoryProvider: profile.repositoryProvider,
      repositoryBaseURL: profile.repositoryBaseURL, repoOwner: profile.repoOwner,
      repoName: profile.repoName,
      createdAt: Date(timeIntervalSince1970: 90))
    let evidence = RepositoryRemotePublicationEvidence(
      profile: profile, root: URL(fileURLWithPath: "/unused"), branch: profile.branch,
      headSHA: sha, remoteSHA: sha, reachableCommitSHAs: [sha])
    func resolve(
      _ local: ReleaseRecord = old, _ current: ArticleDraft = draft,
      _ snapshots: [UUID: DeploymentStatusSnapshot] = [remote.id: snapshot], dirty: Set<UUID> = [],
      resolving: ReleaseRecord? = nil
    ) -> Set<UUID> {
      ExternalPublicationActionResolution.resolvedIDs(
        records: [local, resolving ?? remote], snapshots: snapshots,
        drafts: [current], dirtyDraftIDs: dirty, evidence: evidence)
    }
    XCTAssertEqual(resolve(), [old.id])
    XCTAssertTrue(resolve(old, draft, [:]).isEmpty)
    XCTAssertTrue(resolve(dirty: [draft.id]).isEmpty)
    var changed = draft
    changed.bodyMarkdown = "Newer unpublished edit"
    XCTAssertTrue(resolve(old, changed).isEmpty)
    var later = old
    later.createdAt = cutoff.addingTimeInterval(1)
    XCTAssertTrue(resolve(later).isEmpty)
    var otherBranch = old
    otherBranch.branchName = "other"
    XCTAssertTrue(resolve(otherBranch).isEmpty)
    var extraPath = old
    extraPath.changedPaths.append("other.md")
    XCTAssertTrue(resolve(extraPath).isEmpty)
    var wrongRepository = old
    wrongRepository.repoName = "other"
    XCTAssertTrue(resolve(wrongRepository).isEmpty)
    var invalidSnapshot = snapshot
    invalidSnapshot.attributionVerified = false
    XCTAssertTrue(resolve(old, draft, [remote.id: invalidSnapshot]).isEmpty)
    invalidSnapshot = snapshot
    invalidSnapshot.expectedCommitSHA = "other"
    XCTAssertTrue(resolve(old, draft, [remote.id: invalidSnapshot]).isEmpty)
    invalidSnapshot = snapshot
    invalidSnapshot.articleResults = []
    XCTAssertTrue(resolve(old, draft, [remote.id: invalidSnapshot]).isEmpty)
    var invalidRemote = remote
    invalidRemote.articlePublishTrackingRequest = nil
    XCTAssertTrue(resolve(resolving: invalidRemote).isEmpty)
    invalidRemote = remote
    invalidRemote.localWriteResolutionCutoff = cutoff.addingTimeInterval(1)
    XCTAssertTrue(resolve(resolving: invalidRemote).isEmpty)
    var rechecked = remote
    rechecked.articlePublishTrackingRequest = ArticlePublishTrackingRequest(
      profile: profile, now: cutoff.addingTimeInterval(5))
    XCTAssertEqual(resolve(resolving: rechecked), [old.id])
    invalidRemote = remote
    invalidRemote.commitSHA = String(repeating: "b", count: 40)
    XCTAssertTrue(resolve(resolving: invalidRemote).isEmpty)
    var wrongArticle = old
    wrongArticle.draftID = UUID()
    XCTAssertTrue(resolve(wrongArticle).isEmpty)
    wrongArticle = old
    wrongArticle.siteProfileID = UUID()
    XCTAssertTrue(resolve(wrongArticle).isEmpty)
    wrongArticle = old
    wrongArticle.markdownPath = "other.md"
    wrongArticle.changedPaths = ["other.md"]
    XCTAssertTrue(resolve(wrongArticle).isEmpty)
    later.id = UUID()
    let ledger = ReleaseLedgerService().ledger(
      releaseRecords: [old, later, remote], deploymentStatusSnapshots: [remote.id: snapshot],
      supersededLocalWriteIDs: resolve())
    XCTAssertFalse(ledger.actionItems.contains { $0.recordID == old.id })
    XCTAssertTrue(ledger.actionItems.contains { $0.recordID == later.id })
    XCTAssertEqual(ledger.entries.first { $0.id == old.id }?.status, .localOnly)
  }
}
