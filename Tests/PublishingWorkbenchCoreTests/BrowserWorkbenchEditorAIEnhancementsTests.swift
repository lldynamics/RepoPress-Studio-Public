import Foundation
import PublishingAICore
import PublishingDomainContracts
import PublishingGitCore
import PublishingKnowledgeCore
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class BrowserWorkbenchEditorAIEnhancementsTests: XCTestCase {
  private func removeTemporaryItem(_ url: URL) {
    do { try FileManager.default.removeItem(at: url) } catch {}
  }

  private func expectFailureStatus(_ expectedStatus: Int, _ operation: () async throws -> Any) async
  {
    do {
      _ = try await operation()
      XCTFail("Expected BrowserWorkbenchFailure(\(expectedStatus))")
    } catch let failure as BrowserWorkbenchFailure {
      XCTAssertEqual(failure.status, expectedStatus)
    } catch {
      XCTFail("Unexpected error type: \(error)")
    }
  }

  @discardableResult
  private func git(_ arguments: [String], at rootURL: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", rootURL.path] + arguments
    let outputPipe = Pipe()
    let errorPipe = Pipe()
    process.standardOutput = outputPipe
    process.standardError = errorPipe
    try process.run()
    process.waitUntilExit()
    let output = String(
      decoding: outputPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let error = String(
      decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    guard process.terminationStatus == 0 else {
      throw NSError(
        domain: "BrowserWorkbenchEditorAIEnhancementsTests.Git",
        code: Int(process.terminationStatus),
        userInfo: [NSLocalizedDescriptionKey: error]
      )
    }
    return output
  }

  private func makeGitPublishFixture() throws -> (
    baseURL: URL, worktreeURL: URL, store: WorkbenchStore
  ) {
    let baseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("browser-publish-\(UUID().uuidString)", isDirectory: true)
    let worktreeURL = baseURL.appendingPathComponent("worktree", isDirectory: true)
    let ownerURL = baseURL.appendingPathComponent("owner", isDirectory: true)
    let remoteURL = ownerURL.appendingPathComponent("site.git", isDirectory: true)
    let contentDir = worktreeURL.appendingPathComponent("content/posts", isDirectory: true)
    try FileManager.default.createDirectory(at: contentDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: ownerURL, withIntermediateDirectories: true)
    try "base\n".write(
      to: worktreeURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = try git(["init", "--bare", "-b", "main", remoteURL.path], at: baseURL)
    _ = try git(["init", "-b", "main"], at: worktreeURL)
    _ = try git(["config", "user.email", "test@example.com"], at: worktreeURL)
    _ = try git(["config", "user.name", "RepoPress Tests"], at: worktreeURL)
    _ = try git(["add", "-A", "--", "."], at: worktreeURL)
    _ = try git(["commit", "-m", "base"], at: worktreeURL)
    _ = try git(["remote", "add", "origin", remoteURL.path], at: worktreeURL)
    _ = try git(["push", "-u", "origin", "main"], at: worktreeURL)

    let profile = SiteProfile(
      name: "Publish Site", repositoryBaseURL: remoteURL.absoluteString,
      localRepositoryRootPath: worktreeURL.path,
      repoOwner: "owner", repoName: "site", branch: "main",
      markdownPathPattern: "content/posts/{slug}.md"
    )
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [],
      softwareGuideSeedVersion: ArticleDraft.currentSoftwareGuideSeedVersion, releaseRecords: []
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: baseURL.appendingPathComponent("app-data/workbench.json")),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    return (baseURL, worktreeURL, store)
  }

  private func makeAIStore(
    transport: StubAIChatTransport,
    remote: Bool,
    grantConsent: Bool = true,
    saveAPIKey: Bool = true,
    modelName: String = "stub-model"
  ) throws -> (store: WorkbenchStore, suiteName: String, rootURL: URL) {
    let suiteName = "BrowserAITests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "BrowserAITests-\(UUID().uuidString)", isDirectory: true)
    var profile = SiteProfile.defaultProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: remote ? .openAICompatible : .local,
      baseURL: remote ? "https://ai-fixture.example/v1" : "http://127.0.0.1:11434/v1",
      model: modelName, requiresAPIKey: remote
    )
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "AI Draft", slug: "ai-draft",
      bodyMarkdown: "Original paragraph.\n\nSecond paragraph."
    )
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [draft], releaseRecords: [])
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("workbench.json")),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      keychainTokenStore: KeychainTokenStore(
        service: "BrowserAITests.\(UUID().uuidString)", accountPrefix: "ai-test", inMemory: true),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults)
    )
    if grantConsent {
      store.aiStore.grantAIDataSharingConsent(
        for: store.activeAIConnectionProfile.config, enablingRemoteAI: remote)
    }
    if remote && saveAPIKey {
      XCTAssertTrue(store.aiStore.saveAIAPIKey("stub-secret-key"))
    }
    return (store, suiteName, rootURL)
  }

  func testPublishPreflightStatusTransferDraftAndReviewDetails() async throws {
    let fixture = try makeGitPublishFixture()
    defer { removeTemporaryItem(fixture.baseURL) }
    let store = fixture.store
    let session = store.makeBrowserWorkbenchSession()

    let idle = try await session.handle(path: "/api/publish/status", payload: [:])
    XCTAssertEqual(idle["running"] as? Bool, false)
    XCTAssertEqual(idle["phase"] as? String, "idle")
    XCTAssertEqual(idle["progress"] as? Double, 0.0)
    XCTAssertEqual(idle["deployChecking"] as? Bool, false)

    store.repositoryStore.isRemoteRepositoryPublishing = true
    store.repositoryStore.remoteRepositoryPublishProgress = RemoteRepositoryPublishProgress(
      stage: .uploadingFiles, progress: 0.65, message: "Uploading",
      detail: "post.md", filePath: "content/posts/post.md")
    store.deploymentStore.isDeploymentStatusChecking = true
    store.deploymentStore.deploymentStatusMessage = "Deploying"
    let active = try await session.handle(path: "/api/publish/status", payload: [:])
    XCTAssertEqual(active["running"] as? Bool, true)
    XCTAssertEqual(active["phase"] as? String, "uploadingFiles")
    XCTAssertEqual(active["message"] as? String, "Uploading")
    XCTAssertEqual(active["progress"] as? Double, 0.65)
    XCTAssertEqual(active["detail"] as? String, "post.md")
    XCTAssertEqual(active["filePath"] as? String, "content/posts/post.md")
    XCTAssertEqual(active["deployChecking"] as? Bool, true)
    XCTAssertEqual(active["deployMessage"] as? String, "Deploying")

    store.repositoryStore.remoteRepositoryPublishProgress = nil
    store.repositoryStore.isRemoteRepositoryPublishing = false
    store.repositoryStore.isRemoteRepositoryChecking = true
    let checkingStatus = try await session.handle(path: "/api/publish/status", payload: [:])
    XCTAssertEqual(checkingStatus["phase"] as? String, "checking")
    store.repositoryStore.isRemoteRepositoryChecking = false
    store.publishingStore.publishSession.isLocalRepositoryMutationRunning = true
    let writingStatus = try await session.handle(path: "/api/publish/status", payload: [:])
    XCTAssertEqual(writingStatus["phase"] as? String, "writing")
    store.publishingStore.publishSession.isLocalRepositoryMutationRunning = false

    // Preparing publication does not change a website draft, including older callers.
    let siteDraftRes = try await session.handle(
      path: "/api/create", payload: ["title": "Site Draft"])
    await expectFailureStatus(409) {
      try await session.handle(
        path: "/api/publish/prepare",
        payload: [
          "id": try XCTUnwrap(siteDraftRes["id"] as? String),
          "version": try XCTUnwrap(siteDraftRes["version"] as? String), "promoteDraft": true,
        ])
    }

    // Create local draft and test preflight (draft-scoped & site-wide).
    store.createGeneralDraft()
    var local = try XCTUnwrap(store.drafts.first(where: \.isGeneralDraft))
    local.title = "Local Ready"
    local.slug = "local-ready"
    local.draft = false
    local.bodyMarkdown = "Keep this draft while transferring it."
    XCTAssertTrue(store.updateDraftFromEditor(local))
    let localID = local.id.uuidString
    let opened = try await session.handle(
      path: "/api/open", payload: ["id": localID, "localDraft": true])
    let localVersion = try XCTUnwrap(opened["version"] as? String)

    let draftPreflight = try await session.handle(
      path: "/api/publish/preflight",
      payload: [
        "id": localID, "localDraft": true, "title": "Override Title",
        "bodyMarkdown": "Unsaved body content.",
      ])
    XCTAssertEqual(draftPreflight["draftID"] as? String, localID)
    XCTAssertNotNil(draftPreflight["canPublish"])
    XCTAssertNotNil(draftPreflight["issues"])
    let seo = try XCTUnwrap(draftPreflight["seo"] as? [String: Any])
    XCTAssertNotNil(seo["status"])
    XCTAssertEqual(seo["hasCover"] as? Bool, false)

    let sitePreflight = try await session.handle(path: "/api/publish/preflight", payload: [:])
    XCTAssertNil(sitePreflight["draftID"])
    XCTAssertNotNil(sitePreflight["canPublish"])

    await expectFailureStatus(409) {
      try await session.handle(
        path: "/api/publish/prepare",
        payload: ["id": localID, "version": localVersion, "localDraft": true])
    }
    await expectFailureStatus(409) {
      try await session.handle(
        path: "/api/publish/prepare",
        payload: ["id": localID, "version": localVersion, "promoteDraft": true])
    }
    XCTAssertEqual(store.draft(for: local.id)?.isGeneralDraft, true)

    let desktopID = try XCTUnwrap(UUID(uuidString: XCTUnwrap(siteDraftRes["id"] as? String)))
    store.selectDraft(desktopID)
    let activeSite = store.activeProfile
    let gitStatusBefore = try git(["status", "--porcelain"], at: fixture.worktreeURL)
    let transfer: [String: Any] = [
      "id": localID, "version": localVersion, "siteID": activeSite.id.uuidString, "confirmed": true,
    ]
    await expectFailureStatus(400) {
      try await session.handle(
        path: "/api/transfer-to-site",
        payload: transfer.merging(["confirmed": false]) { _, replacement in replacement })
    }
    for entry in ["siteID": UUID().uuidString, "version": "stale"] {
      await expectFailureStatus(409) {
        try await session.handle(
          path: "/api/transfer-to-site",
          payload: transfer.merging([entry.key: entry.value]) { _, replacement in replacement })
      }
    }
    XCTAssertEqual(store.draft(for: local.id)?.isGeneralDraft, true)
    let transferred = try await session.handle(path: "/api/transfer-to-site", payload: transfer)
    let transferredVersion = try XCTUnwrap(transferred["version"] as? String)
    XCTAssertNotEqual(localVersion, transferredVersion)
    XCTAssertEqual(transferred["body"] as? String, local.bodyMarkdown)
    XCTAssertEqual(transferred["localDraft"] as? Bool, false)
    XCTAssertEqual(transferred["siteDraft"] as? Bool, true)
    XCTAssertEqual(store.draft(for: local.id)?.scope, .site(activeSite.id))
    XCTAssertEqual(store.draft(for: local.id)?.status, .draft)
    XCTAssertEqual(store.selectedDraftID, desktopID)
    XCTAssertTrue(store.canUndoLatestDraftOwnershipTransfer)
    XCTAssertEqual(try git(["status", "--porcelain"], at: fixture.worktreeURL), gitStatusBefore)
    let persistence = WorkbenchPersistence(
      fileURL: fixture.baseURL.appendingPathComponent("app-data/workbench.json"))
    let savedTransfer = try XCTUnwrap(persistence.load()?.drafts.first { $0.id == local.id })
    XCTAssertEqual(savedTransfer.scope, .site(activeSite.id))
    XCTAssertTrue(savedTransfer.draft)
    XCTAssertEqual(savedTransfer.bodyMarkdown, local.bodyMarkdown)
    await expectFailureStatus(409) {
      try await session.handle(path: "/api/transfer-to-site", payload: transfer)
    }
    await expectFailureStatus(409) {
      try await session.handle(
        path: "/api/publish/prepare", payload: ["id": localID, "version": transferredVersion])
    }

    let ready = try await session.handle(
      path: "/api/save",
      payload: [
        "id": localID, "version": transferredVersion, "siteDraft": false,
        "body": local.bodyMarkdown,
      ])
    let readyVersion = try XCTUnwrap(ready["version"] as? String)
    let prepared = try await session.handle(
      path: "/api/publish/prepare", payload: ["id": localID, "version": readyVersion],
      publicationOwner: "first tab")
    XCTAssertEqual(prepared["promoted"] as? Bool, false)
    XCTAssertEqual(prepared["siteID"] as? String, activeSite.id.uuidString)
    XCTAssertEqual(prepared["siteName"] as? String, activeSite.name)
    XCTAssertEqual(prepared["path"] as? String, "content/posts/local-ready.md")
    XCTAssertEqual(prepared["previousVersion"] as? String, readyVersion)
    let planVersion = try XCTUnwrap(prepared["version"] as? String)
    XCTAssertNotEqual(planVersion, readyVersion)
    let plan = try XCTUnwrap(prepared["plan"] as? String)
    XCTAssertTrue(
      (try XCTUnwrap(prepared["files"] as? [String])).contains("content/posts/local-ready.md"))
    XCTAssertFalse((try XCTUnwrap(prepared["changedFiles"] as? [[String: Any]])).isEmpty)

    let secondPreview = try await session.handle(
      path: "/api/publish/prepare", payload: ["id": localID, "version": planVersion],
      publicationOwner: "second tab")
    XCTAssertNotEqual(secondPreview["plan"] as? String, plan)
    let confirmedPayload: [String: Any] = [
      "id": localID, "version": planVersion, "plan": plan, "acknowledgeWarnings": true,
    ]
    await expectFailureStatus(409) {
      try await session.handle(
        path: "/api/publish/confirm", payload: confirmedPayload, publicationOwner: "second tab")
    }
    let warnings = try XCTUnwrap(prepared["warnings"] as? [String])
    if !warnings.isEmpty {
      await expectFailureStatus(400) {
        try await session.handle(
          path: "/api/publish/confirm",
          payload: ["id": localID, "version": planVersion, "plan": plan],
          publicationOwner: "first tab")
      }
    }
    let confirmed = try await session.handle(
      path: "/api/publish/confirm", payload: confirmedPayload, publicationOwner: "first tab")
    XCTAssertEqual(confirmed["published"] as? Bool, true)
    XCTAssertEqual(confirmed["pushed"] as? Bool, true)
    XCTAssertEqual(confirmed["promoted"] as? Bool, false)
    XCTAssertEqual(confirmed["siteDraft"] as? Bool, false)
    XCTAssertEqual(confirmed["localDraft"] as? Bool, false)
    XCTAssertFalse((try XCTUnwrap(confirmed["commit"] as? String)).isEmpty)

    let entry = RepositoryWorktreePublishEntry(
      kind: .modified, status: "M", path: "content/posts/a.md", byteSize: 40_000)
    let commitEntry = RepositoryWorktreePublishEntry(
      kind: .added, status: "A", path: "content/posts/b.md")
    let commitReview = RepositoryWorktreePushRetryCommitReview(
      commitSHA: "abc123", parentSHA: "000111", entries: [commitEntry],
      fileReviews: [RepositoryWorktreeFileReview(entryID: commitEntry.id, patch: "+b")])
    let retrySnapshot = RepositoryWorktreePushRetrySnapshot(
      repositoryRoot: fixture.worktreeURL.path, gitCommonDirectory: ".git", branch: "main",
      originURL: "origin", remoteBranchSHA: "000111", localHeadSHA: "abc123", localTreeSHA: "tree1",
      commitCount: 1, entries: [commitEntry], commitReviews: [commitReview])
    let confirmation = RepositoryWorktreePublishConfirmation(
      snapshot: RepositoryWorktreePublishSnapshot(
        repositoryRoot: fixture.worktreeURL.path, gitCommonDirectory: ".git", branch: "main",
        headSHA: "abc123", originURL: "origin", remoteBranchSHA: "000111", statusFingerprint: "fp",
        entries: [entry], outgoingHistory: retrySnapshot),
      commitMessage: "Test",
      fileReviews: [
        RepositoryWorktreeFileReview(
          entryID: entry.id, patch: String(repeating: "a", count: 33_000))
      ])
    let details = session.publishReviewDetails(confirmation)
    XCTAssertEqual(details.changedFiles.first?["truncated"] as? Bool, true)
    XCTAssertEqual((details.changedFiles.first?["patch"] as? String)?.count, 32_768)
    XCTAssertEqual(details.outgoingCommits.first?["commitSHA"] as? String, "abc123")

    // The native transfer plan also blocks a path occupied by a site article.
    store.createGeneralDraft()
    var invalidLocal = try XCTUnwrap(store.drafts.first(where: \.isGeneralDraft))
    invalidLocal.title = "Same destination"
    invalidLocal.slug = "local-ready"
    invalidLocal.bodyMarkdown = "This draft remains local after a collision."
    XCTAssertTrue(store.updateDraftFromEditor(invalidLocal))
    let invalidOpen = try await session.handle(
      path: "/api/open", payload: ["id": invalidLocal.id.uuidString, "localDraft": true])
    await expectFailureStatus(409) {
      try await session.handle(
        path: "/api/transfer-to-site",
        payload: [
          "id": invalidLocal.id.uuidString,
          "version": try XCTUnwrap(invalidOpen["version"] as? String),
          "siteID": activeSite.id.uuidString, "confirmed": true,
        ])
    }
    XCTAssertEqual(store.draft(for: invalidLocal.id)?.isGeneralDraft, true)

    XCTAssertEqual(store.draft(for: invalidLocal.id)?.bodyMarkdown, invalidLocal.bodyMarkdown)
  }

  func testBrowserTransferKeepsLocalDraftWhenWorkspaceCannotSave() async throws {
    let root = try temporaryDirectoryURL(prefix: "browser-transfer-save-failure")
    defer { removeTemporaryItem(root) }
    let parent = root.appendingPathComponent("workspace")
    try Data().write(to: parent)
    let persistence = WorkbenchPersistence(fileURL: parent.appendingPathComponent("workbench.json"))
    let profile = SiteProfile(name: "Unconfigured Site")
    let draft = ArticleDraft(
      siteProfileID: profile.id, scope: .general, generalDraftFolderName: "Notes",
      title: "Draft to keep", slug: "draft-to-keep", bodyMarkdown: "Original local body.")
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [draft],
      softwareGuideSeedVersion: ArticleDraft.currentSoftwareGuideSeedVersion, releaseRecords: [])
    let store = WorkbenchStore(
      persistence: persistence,
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    let session = store.makeBrowserWorkbenchSession()

    func transferPayload() async throws -> [String: Any] {
      let opened = try await session.handle(
        path: "/api/open", payload: ["id": draft.id.uuidString, "localDraft": true])
      return [
        "id": draft.id.uuidString, "siteID": profile.id.uuidString, "confirmed": true,
        "version": try XCTUnwrap(opened["version"] as? String),
      ]
    }

    let originalRequest = try await transferPayload()
    await expectFailureStatus(503) {
      try await session.handle(path: "/api/transfer-to-site", payload: originalRequest)
    }
    let restored = try XCTUnwrap(store.draft(for: draft.id))
    XCTAssertTrue(restored.isGeneralDraft)
    XCTAssertEqual(restored.generalDraftFolderName, "Notes")
    XCTAssertEqual(restored.bodyMarkdown, draft.bodyMarkdown)
    XCTAssertFalse(store.canUndoLatestDraftOwnershipTransfer)

    try FileManager.default.removeItem(at: parent)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
    let retryRequest = try await transferPayload()
    let retry = try await session.handle(
      path: "/api/transfer-to-site", payload: retryRequest)
    XCTAssertEqual(retry["siteDraft"] as? Bool, true)
    XCTAssertEqual(try persistence.load()?.drafts.first?.scope, .site(profile.id))
  }

  func testAIStatusChatActionsAndDenialPaths() async throws {
    let emptyTransport = StubAIChatTransport(reply: "unused")
    let unconfigured = try makeAIStore(
      transport: emptyTransport, remote: false, grantConsent: false, modelName: "")
    defer {
      UserDefaults(suiteName: unconfigured.suiteName)?.removePersistentDomain(
        forName: unconfigured.suiteName)
      removeTemporaryItem(unconfigured.rootURL)
    }
    let unconfiguredSession = unconfigured.store.makeBrowserWorkbenchSession()
    let unconfiguredStatus = try await unconfiguredSession.handle(
      path: "/api/ai/status", payload: [:])
    XCTAssertEqual(unconfiguredStatus["configured"] as? Bool, false)
    XCTAssertEqual(unconfiguredStatus["enabled"] as? Bool, false)
    XCTAssertEqual(unconfiguredStatus["destinationState"] as? String, "local")

    let noConsent = try makeAIStore(
      transport: emptyTransport, remote: true, grantConsent: false, saveAPIKey: false)
    defer {
      UserDefaults(suiteName: noConsent.suiteName)?.removePersistentDomain(
        forName: noConsent.suiteName)
      removeTemporaryItem(noConsent.rootURL)
    }
    let noConsentSession = noConsent.store.makeBrowserWorkbenchSession()
    let noConsentStatus = try await noConsentSession.handle(path: "/api/ai/status", payload: [:])
    XCTAssertEqual(noConsentStatus["destinationState"] as? String, "remote")
    XCTAssertEqual(noConsentStatus["consentGranted"] as? Bool, false)
    await expectFailureStatus(403) {
      try await noConsentSession.handle(path: "/api/ai/chat", payload: ["prompt": "Hello"])
    }
    noConsent.store.aiStore.grantAIDataSharingConsent(
      for: noConsent.store.activeAIConnectionProfile.config, enablingRemoteAI: true)
    await expectFailureStatus(409) {
      try await noConsentSession.handle(path: "/api/ai/chat", payload: ["prompt": "Hello"])
    }
    XCTAssertTrue(noConsent.store.aiStore.saveAIAPIKey("remote-key"))
    var privateDraft = try XCTUnwrap(noConsent.store.drafts.first)
    privateDraft.visibility = .private
    XCTAssertTrue(noConsent.store.updateDraftFromEditor(privateDraft))
    await expectFailureStatus(404) {
      try await noConsentSession.handle(
        path: "/api/ai/chat", payload: ["prompt": "Check", "draftID": privateDraft.id.uuidString])
    }
    await expectFailureStatus(404) {
      try await noConsentSession.handle(
        path: "/api/ai/action",
        payload: ["action": "summarize", "draftID": privateDraft.id.uuidString])
    }

    let stubTransport = StubAIChatTransport(
      reply: "TITLE: Polished Title\nSUMMARY: Concise summary\nTAGS: swift, mac")
    let local = try makeAIStore(transport: stubTransport, remote: false, grantConsent: true)
    defer {
      UserDefaults(suiteName: local.suiteName)?.removePersistentDomain(forName: local.suiteName)
      removeTemporaryItem(local.rootURL)
    }
    let session = local.store.makeBrowserWorkbenchSession()
    let localStatus = try await session.handle(path: "/api/ai/status", payload: [:])
    XCTAssertEqual(localStatus["configured"] as? Bool, true)
    XCTAssertEqual(localStatus["enabled"] as? Bool, true)
    XCTAssertEqual(localStatus["destinationState"] as? String, "local")
    XCTAssertEqual(localStatus["isLocal"] as? Bool, true)

    await expectFailureStatus(400) {
      try await session.handle(path: "/api/ai/chat", payload: ["prompt": "   "])
    }
    await expectFailureStatus(400) {
      try await session.handle(path: "/api/ai/action", payload: ["action": ""])
    }
    await expectFailureStatus(400) {
      try await session.handle(path: "/api/ai/action", payload: ["action": "unknown_op"])
    }
    await expectFailureStatus(400) {
      try await session.handle(path: "/api/ai/action", payload: ["action": "summarize"])
    }
    await expectFailureStatus(404) {
      try await session.handle(path: "/api/ai/missing", payload: [:])
    }

    let draftID = try XCTUnwrap(local.store.drafts.first?.id.uuidString)
    let draftChat = try await session.handle(
      path: "/api/ai/chat",
      payload: [
        "prompt": "Improve intro", "draftID": draftID, "selectedText": "Original paragraph.",
        "messages": [
          ["role": "user", "content": "Hi"], ["role": "assistant", "content": "Ready"],
        ],
      ])
    XCTAssertEqual(draftChat["proposedTitle"] as? String, "Polished Title")
    XCTAssertEqual(draftChat["proposedSummary"] as? String, "Concise summary")
    XCTAssertEqual(draftChat["proposedTags"] as? [String], ["swift", "mac"])
    XCTAssertNotNil(draftChat["proposedBodyMarkdown"])

    let generalChat = try await session.handle(
      path: "/api/ai/chat",
      payload: ["prompt": "Draft ideas", "bodyMarkdown": "Working notes", "selectedText": "notes"])
    XCTAssertTrue((try XCTUnwrap(generalChat["reply"] as? String)).contains("Polished Title"))

    let metadataAction = try await session.handle(
      path: "/api/ai/action",
      payload: ["action": "metadata", "draftID": draftID, "title": "Custom Title"])
    XCTAssertEqual(
      metadataAction["actionKind"] as? String, AIPublishingActionKind.titleSummaryTags.rawValue)
    XCTAssertEqual(metadataAction["proposedTitle"] as? String, "Polished Title")

    for (alias, expectedKind): (String, AIPublishingActionKind) in [
      ("polish", .polishSelection), ("summarize", .summarizeSelection),
      ("proofread", .fixSelectionGrammar), ("condense", .condenseSelection),
      ("translate_zh", .translateSelectionToChinese),
      ("translate_en", .translateSelectionToEnglish),
    ] {
      let res = try await session.handle(
        path: "/api/ai/action",
        payload: [
          "action": alias, "bodyMarkdown": "Raw sentence here.", "selectedText": "Raw sentence",
        ])
      XCTAssertEqual(res["actionKind"] as? String, expectedKind.rawValue)
      XCTAssertNotNil(res["proposedBodyMarkdown"])
    }
    for (alias, expectedKind): (String, AIPublishingActionKind) in [
      ("seo", .reviewSEOReadability), ("tags", .suggestTags), ("title", .suggestTitles),
      ("slug", .suggestSlug), ("outline", .suggestArticleOutline),
      ("continue", .continueArticle), ("readiness", .publishingReadiness),
      ("privacy", .privacyReview),
    ] {
      let res = try await session.handle(
        path: "/api/ai/action", payload: ["action": alias, "draftID": draftID])
      XCTAssertEqual(res["actionKind"] as? String, expectedKind.rawValue)
    }

    // Exact UTF-16 selection offset replacement for repeated occurrences.
    let repeatedBody = "Repeat line.\n\nMiddle.\n\nRepeat line."
    let secondRange = (repeatedBody as NSString).range(of: "Repeat line.", options: .backwards)
    let exactAction = try await session.handle(
      path: "/api/ai/action",
      payload: [
        "action": "polish",
        "bodyMarkdown": repeatedBody,
        "selectedText": "Repeat line.",
        "selectionStart": secondRange.location,
        "selectionEnd": NSMaxRange(secondRange),
      ])
    let exactBody = try XCTUnwrap(exactAction["proposedBodyMarkdown"] as? String)
    XCTAssertTrue(exactBody.hasPrefix("Repeat line.\n\nMiddle.\n\n"))
    XCTAssertFalse(exactBody.hasSuffix("Repeat line."))

    let exactChat = try await session.handle(
      path: "/api/ai/chat",
      payload: [
        "prompt": "Rewrite selection",
        "draftID": draftID,
        "bodyMarkdown": repeatedBody,
        "selectedText": "Repeat line.",
        "selectionStart": secondRange.location,
        "selectionEnd": NSMaxRange(secondRange),
      ])
    let exactChatBody = try XCTUnwrap(exactChat["proposedBodyMarkdown"] as? String)
    XCTAssertTrue(exactChatBody.hasPrefix("Repeat line.\n\nMiddle.\n\n"))

    // Ambiguous repeated text without offsets does not guess and corrupt the first match.
    let ambiguousAction = try await session.handle(
      path: "/api/ai/action",
      payload: [
        "action": "polish",
        "bodyMarkdown": repeatedBody,
        "selectedText": "Repeat line.",
      ])
    XCTAssertNil(ambiguousAction["proposedBodyMarkdown"])

    // Stale/mismatched or out-of-range offsets do not apply a wrong replacement.
    let staleOffsetAction = try await session.handle(
      path: "/api/ai/action",
      payload: [
        "action": "polish",
        "bodyMarkdown": repeatedBody,
        "selectedText": "Repeat line.",
        "selectionStart": 14,
        "selectionEnd": 20,
      ])
    XCTAssertNil(staleOffsetAction["proposedBodyMarkdown"])
    let oobOffsetAction = try await session.handle(
      path: "/api/ai/action",
      payload: [
        "action": "polish",
        "bodyMarkdown": repeatedBody,
        "selectedText": "Repeat line.",
        "selectionStart": 0,
        "selectionEnd": 999,
      ])
    XCTAssertNil(oobOffsetAction["proposedBodyMarkdown"])

    // Malformed selection bounds return 400.
    for invalidBounds: [String: Any] in [
      [
        "action": "polish",
        "bodyMarkdown": repeatedBody,
        "selectedText": "Repeat line.",
        "selectionStart": 5,
        "selectionEnd": 2,
      ],
      [
        "action": "polish",
        "bodyMarkdown": repeatedBody,
        "selectedText": "Repeat line.",
        "selectionStart": 0,
      ],
    ] {
      await expectFailureStatus(400) {
        try await session.handle(path: "/api/ai/action", payload: invalidBounds)
      }
    }
  }

  func testWritingPreferencesRejectMalformedChangesAndPreserveReviewedRevision() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let site = store.activeProfileID
    let id = store.createDraftWithoutChangingSelection()
    let session = store.makeBrowserWorkbenchSession()
    let path = "/api/editor/writing-preferences"
    let scope = ["siteID": site.uuidString, "recoveryScope": session.recoveryScope]
    let current = try await session.handle(path: path, payload: scope)
    let revision = try XCTUnwrap(current["revision"] as? String)
    let initial = store.writingPreferences[site]
    XCTAssertEqual(initial.revision, revision)

    func save(_ changes: [String: Any]) async throws -> [String: Any] {
      var request: [String: Any] = scope
      request["revision"] = revision
      request["changes"] = changes
      return try await session.handle(path: path, payload: request)
    }

    let plan: [String: Any] = [
      "id": id.uuidString,
      "previous": ["series": "", "date": ""],
      "value": ["series": "Release", "date": "2028-02-29"],
    ]
    let invalidChanges: [[String: Any]] = [
      ["weekly": "100"], ["commands": NSNull()], ["extra": true],
      ["plans": [["id": id.uuidString]]], ["plans": [plan, plan]],
      ["presets": [String(repeating: "a", count: 524_289)]],
    ]
    for changes in invalidChanges {
      await expectFailureStatus(400) { try await save(changes) }
      XCTAssertEqual(store.writingPreferences[site], initial)
      XCTAssertNil(store.draft(for: id)?.seriesName)
    }

    let saved = try await save(["plans": [plan], "weekly": 321, "commands": ["workspace:home"]])
    let updated = try XCTUnwrap(saved["revision"] as? String)
    XCTAssertNotEqual(updated, revision)
    XCTAssertEqual(store.writingPreferences[site].weekly, 321)
    XCTAssertEqual(store.draft(for: id)?.seriesName, "Release")
    let plans = try XCTUnwrap(saved["plans"] as? [String: [String: String]])
    XCTAssertEqual(plans[id.uuidString]?["date"], "2028-02-29")
    await expectFailureStatus(409) { try await save(["weekly": 0]) }
    XCTAssertEqual(store.writingPreferences[site].revision, updated)
    XCTAssertEqual(store.writingPreferences[site].weekly, 321)
  }

  func testEditorSupportCompletionsBacklinksTablePasteAndSiteHealth() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let primaryID = store.activeProfileID
    _ = store.createProfile(named: "Secondary Blog")
    store.updateActiveProfile {
      $0.deploymentSiteURL = "https://user:secret@secondary.example.com:8443/admin?token=xyz"
    }
    store.selectProfile(primaryID)
    store.updateActiveProfile { $0.deploymentSiteURL = "https://primary.example.com/posts" }

    let targetID = store.createDraftWithoutChangingSelection()
    var targetDraft = try XCTUnwrap(store.draft(for: targetID))
    targetDraft.title = "Target Guide"
    targetDraft.slug = "target-guide"
    targetDraft.bodyMarkdown = "## Deep Dive\n\nTarget body."
    XCTAssertTrue(store.updateDraftFromEditor(targetDraft))

    let sourceID = store.createDraftWithoutChangingSelection()
    var sourceDraft = try XCTUnwrap(store.draft(for: sourceID))
    sourceDraft.title = "Source Note"
    sourceDraft.slug = "source-note"
    sourceDraft.bodyMarkdown = "See [[Target Guide]] for details."
    XCTAssertTrue(store.updateDraftFromEditor(sourceDraft))

    let note = await store.knowledge.createNote(
      KnowledgeNote(title: "Field Manual", markdown: "Reference text"), selectSavedNote: false)
    let noteID = try XCTUnwrap(note?.id)
    let session = store.makeBrowserWorkbenchSession()

    let slashRes = try await session.handle(
      path: "/api/editor/completions", payload: ["trigger": "/", "query": ""])
    XCTAssertEqual(slashRes["kind"] as? String, "slashCommand")
    XCTAssertGreaterThan(try XCTUnwrap(slashRes["totalCount"] as? Int), 0)

    let linkRes = try await session.handle(
      path: "/api/editor/completions",
      payload: ["trigger": "[[", "query": "Target", "draftID": sourceID.uuidString])
    XCTAssertEqual(linkRes["kind"] as? String, "internalLink")
    let linkCandidates = try XCTUnwrap(linkRes["candidates"] as? [[String: Any]])
    XCTAssertTrue(
      linkCandidates.contains { ($0["title"] as? String)?.contains("Target Guide") == true })

    let atRes = try await session.handle(
      path: "/api/editor/completions", payload: ["trigger": "@", "query": "Field"])
    XCTAssertEqual(atRes["kind"] as? String, "knowledgeReference")
    XCTAssertEqual(
      (atRes["candidates"] as? [[String: Any]])?.first?["documentID"] as? String, noteID.uuidString)

    let codeRes = try await session.handle(
      path: "/api/editor/completions", payload: ["trigger": "```", "query": "sw"])
    XCTAssertEqual(codeRes["kind"] as? String, "codeLanguage")
    XCTAssertTrue(
      (codeRes["candidates"] as? [[String: Any]])?.contains {
        ($0["id"] as? String) == "language-swift"
      } == true)

    let noMatchRes = try await session.handle(
      path: "/api/editor/completions", payload: ["trigger": "@", "query": "zzz-no-such-match"])
    XCTAssertEqual(noMatchRes["totalCount"] as? Int, 0)
    await expectFailureStatus(400) {
      try await session.handle(
        path: "/api/editor/completions", payload: ["trigger": "???", "query": ""])
    }
    await expectFailureStatus(400) {
      try await session.handle(
        path: "/api/editor/completions", payload: ["bodyMarkdown": "hi", "cursor": 99])
    }

    let citeRes = try await session.handle(
      path: "/api/editor/backlink",
      payload: [
        "draftID": sourceID.uuidString, "documentID": noteID.uuidString,
        "quotedExcerpt": "Reference text",
      ])
    XCTAssertEqual(citeRes["recorded"] as? Bool, true)
    XCTAssertEqual(citeRes["kind"] as? String, "citation")
    await expectFailureStatus(404) {
      try await session.handle(
        path: "/api/editor/backlink",
        payload: ["draftID": sourceID.uuidString, "documentID": UUID().uuidString])
    }
    let graphRes = try await session.handle(
      path: "/api/editor/backlink", payload: ["draftID": targetID.uuidString])
    XCTAssertEqual(graphRes["kind"] as? String, "article")
    XCTAssertEqual(graphRes["incomingCount"] as? Int, 1)

    let tsvRes = try await session.handle(
      path: "/api/editor/table-paste", payload: ["text": "Name\tScore\nAlice\t10"])
    XCTAssertEqual(tsvRes["converted"] as? Bool, true)
    XCTAssertEqual(tsvRes["rowCount"] as? Int, 2)
    XCTAssertEqual(tsvRes["columnCount"] as? Int, 2)
    let tsvMarkdown = try XCTUnwrap(tsvRes["markdown"] as? String)
    XCTAssertTrue(tsvMarkdown.contains("| Name") && tsvMarkdown.contains("| Alice"))

    let csvRes = try await session.handle(
      path: "/api/editor/table-paste", payload: ["text": "Col1,Col2\nA,B"])
    XCTAssertEqual(csvRes["converted"] as? Bool, true)
    let rangeRes = try await session.handle(
      path: "/api/editor/table-paste",
      payload: ["bodyMarkdown": "Intro\n\nEnd", "location": 6, "length": 0, "text": "H1\tH2\n1\t2"])
    XCTAssertEqual(rangeRes["converted"] as? Bool, true)
    XCTAssertNotNil(rangeRes["range"])
    XCTAssertNotNil(rangeRes["selection"])

    let plainRes = try await session.handle(
      path: "/api/editor/table-paste", payload: ["text": "Plain line"])
    XCTAssertEqual(plainRes["converted"] as? Bool, false)
    await expectFailureStatus(400) {
      try await session.handle(path: "/api/editor/table-paste", payload: ["text": ""])
    }
    await expectFailureStatus(400) {
      try await session.handle(
        path: "/api/editor/table-paste",
        payload: ["bodyMarkdown": "abc", "location": 10, "text": "A\tB\n1\t2"])
    }

    await expectFailureStatus(400) {
      try await session.handle(
        path: "/api/editor/table-paste",
        payload: ["bodyMarkdown": "abc", "location": 1, "length": Int.max, "text": "A\tB\n1\t2"])
    }

    let health = try await session.handle(path: "/api/site/health", payload: [:])
    XCTAssertNotNil(health["score"])
    XCTAssertNotNil(health["status"])
    XCTAssertNotNil(health["issues"])
    XCTAssertEqual(
      (health["counts"] as? [String: Any])?["drafts"] as? Int,
      store.drafts.filter { $0.belongs(toSiteProfileID: primaryID) }.count)
    XCTAssertEqual((health["repository"] as? [String: Any])?["scanned"] as? Bool, false)

    for sitePath in ["/api/site/overview", "/api/site/summary"] {
      let siteRes = try await session.handle(path: sitePath, payload: [:])
      let sites = try XCTUnwrap(siteRes["sites"] as? [[String: Any]])
      XCTAssertEqual(sites.count, 2)
      let secondaryRow = try XCTUnwrap(sites.first { ($0["name"] as? String) == "Secondary Blog" })
      XCTAssertEqual(secondaryRow["url"] as? String, "https://secondary.example.com")
    }
  }

  func testBrowserAIChatKnowledgePolicyAndExplicitContextPrivacy() async throws {
    let stubTransport = StubAIChatTransport(reply: "根据资料 [K1] 的说明回答完成。")
    let env = try makeAIStore(transport: stubTransport, remote: false, grantConsent: true)
    defer {
      UserDefaults(suiteName: env.suiteName)?.removePersistentDomain(forName: env.suiteName)
      removeTemporaryItem(env.rootURL)
    }

    let docsDir = env.rootURL.appendingPathComponent("secret-local-docs", isDirectory: true)
    try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
    let coreFile = docsDir.appendingPathComponent("core-guide.md")
    let searchableFile = docsDir.appendingPathComponent("extra-guide.md")
    let personalFile = docsDir.appendingPathComponent("private-diary.md")
    let longTailBody =
      "# 长文参考\n\n"
      + String(repeating: "无关背景铺垫段落用于拉长全文长度。\n\n", count: 1_100)
      + "核心检索锚点：量子码头部署协议要求先完成校验签名。\n\n"
      + String(repeating: "尾部补充说明内容。\n\n", count: 400)
    try longTailBody.write(to: coreFile, atomically: true, encoding: .utf8)
    try "# 扩展指南\n\n量子码头部署协议的辅助说明。".write(
      to: searchableFile, atomically: true, encoding: .utf8)
    try "# 私人日记\n\n量子码头部署协议绝密私密备忘。".write(
      to: personalFile, atomically: true, encoding: .utf8)

    let coreCommit = try await env.store.knowledge.commit(
      try await env.store.knowledge.makeImportPreview(sourceURL: coreFile))
    let searchableCommit = try await env.store.knowledge.commit(
      try await env.store.knowledge.makeImportPreview(sourceURL: searchableFile))
    let personalCommit = try await env.store.knowledge.commit(
      try await env.store.knowledge.makeImportPreview(sourceURL: personalFile))
    let coreID = try XCTUnwrap(coreCommit.documentIDs.first)
    let searchableID = try XCTUnwrap(searchableCommit.documentIDs.first)
    let personalID = try XCTUnwrap(personalCommit.documentIDs.first)

    await env.store.knowledge.setCorpusRole(.core, documentIDs: [coreID])
    await env.store.knowledge.setCorpusRole(.aiSearchable, documentIDs: [searchableID])
    await env.store.knowledge.setCorpusRole(.personal, documentIDs: [personalID])
    await env.store.knowledge.reload()

    let session = env.store.makeBrowserWorkbenchSession()
    let autoRes = try await session.handle(
      path: "/api/ai/chat",
      payload: [
        "prompt": "请说明量子码头部署协议的要求",
        "knowledgePolicy": "automatic",
      ]
    )
    let autoCitations = try XCTUnwrap(autoRes["citations"] as? [[String: Any]])
    let autoDocIDs = Set(autoCitations.compactMap { $0["documentID"] as? String })
    XCTAssertTrue(autoDocIDs.contains(coreID.uuidString))
    XCTAssertTrue(autoDocIDs.contains(searchableID.uuidString))
    XCTAssertFalse(autoDocIDs.contains(personalID.uuidString))
    XCTAssertTrue(autoCitations.allSatisfy { $0["sourceURL"] == nil })

    let pinnedRes = try await session.handle(
      path: "/api/ai/chat",
      payload: [
        "prompt": "请说明量子码头部署协议的要求",
        "knowledgePolicy": "pinnedOnly",
      ]
    )
    let pinnedCitations = try XCTUnwrap(pinnedRes["citations"] as? [[String: Any]])
    XCTAssertEqual(
      Set(pinnedCitations.compactMap { $0["documentID"] as? String }),
      [coreID.uuidString]
    )

    let offRes = try await session.handle(
      path: "/api/ai/chat",
      payload: ["prompt": "请说明量子码头部署协议的要求", "knowledgePolicy": "off"]
    )
    XCTAssertNil(offRes["citations"])

    await expectFailureStatus(400) {
      try await session.handle(
        path: "/api/ai/chat",
        payload: ["prompt": "hi", "knowledgePolicy": "unsupported"]
      )
    }

    // Explicit @ knowledge reference must strip local file:// path and find query-matching paragraph in long docs.
    let explicitRef = AIContextReference.knowledgeEntry(
      documentID: coreID,
      title: "长文参考",
      characterCount: longTailBody.count
    )
    let explicitSnapshot = await env.store.aiStore.explicitGeneralAIChatContextPromptSnapshot(
      references: [explicitRef],
      query: "量子码头部署协议"
    )
    let promptText = try XCTUnwrap(explicitSnapshot?.prompt)
    XCTAssertFalse(promptText.contains("file://"))
    XCTAssertFalse(promptText.contains("secret-local-docs"))
    XCTAssertTrue(promptText.contains("量子码头部署协议要求先完成校验签名"))
  }
}

private actor StubAIChatTransport: AIChatTransport {
  private let reply: String
  init(reply: String) { self.reply = reply }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let payload: [String: Any] = [
      "model": "stub-model",
      "choices": [["message": ["role": "assistant", "content": reply], "finish_reason": "stop"]],
    ]
    let data = try JSONSerialization.data(withJSONObject: payload)
    let url = request.url ?? URL(fileURLWithPath: "/")
    guard
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else { throw URLError(.badServerResponse) }
    return (data, response)
  }
}
