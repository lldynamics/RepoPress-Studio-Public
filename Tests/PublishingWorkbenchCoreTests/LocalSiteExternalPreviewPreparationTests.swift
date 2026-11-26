import Foundation
import PublishingAICore
import PublishingKnowledgeCore
import XCTest

@testable import PublishingPreviewCore
@testable import PublishingWorkbenchCore

@MainActor
final class LocalSiteExternalPreviewPreparationTests: XCTestCase {
  func testPreparationFlushesLatestEditorBodyBeforeReturningURLs() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "LocalSiteExternalPreviewPreparation"
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let siteURL = rootURL.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: siteURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: siteURL.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true
    )
    let store = try makeIsolatedStore(
      rootURL: rootURL,
      localSitePreviewService: LocalSitePreviewService(
        executableResolver: { _ in "/usr/bin/true" },
        portAllocator: LocalSitePreviewPortAllocator(
          isPortAvailable: { _ in true },
          dynamicPort: { nil }
        )
      )
    )
    store.updateActiveProfile { profile in
      profile.siteKind = .zola
      profile.localRepositoryRootPath = siteURL.path
      profile.markdownPathPattern = "content/posts/{slug}.md"
    }

    var draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Browser Preview",
      slug: "browser-preview",
      bodyMarkdown: "old body"
    )
    draft.repositoryPath = "content/posts/browser-preview.md"
    store.setDrafts([draft])
    let stage = try XCTUnwrap(
      store.stageDraftBody(
        "latest editor body",
        for: draft.id,
        baseRevision: store.draftBodyEditorBuffer(for: draft.id).revision
      )
    )
    XCTAssertTrue(stage.wasAccepted)

    let preparation = try await store.prepareLocalSiteExternalPreview(for: draft.id)

    XCTAssertEqual(preparation.draftID, draft.id)
    XCTAssertEqual(preparation.profileID, store.activeProfileID)
    XCTAssertEqual(preparation.bodyRevision, stage.buffer.revision)
    XCTAssertEqual(preparation.siteURL.host, "127.0.0.1")
    XCTAssertEqual(preparation.articleURL.host, "127.0.0.1")
    let writtenBody = try String(
      contentsOf: siteURL.appendingPathComponent("content/posts/browser-preview.md"),
      encoding: .utf8
    )
    XCTAssertTrue(writtenBody.contains("latest editor body"))
    guard case .saved = store.siteDraftFileSaveStates[draft.id] else {
      return XCTFail("Preparation must await the target project write")
    }
  }

  func testPreparationRejectsDraftThatHasNotBeenAddedToProject() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "ExternalPreviewUnboundDraft")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let store = try makeIsolatedStore(rootURL: rootURL)
    var draft = ArticleDraft.empty(profile: store.activeProfile)
    draft.repositoryPath = nil
    store.setDrafts([draft])

    await assertPreparationError(.draftNotAddedToProject, store: store, draftID: draft.id)
  }

  func testPreparationRejectsGeneralDraft() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "ExternalPreviewGeneralDraft")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let store = try makeIsolatedStore(rootURL: rootURL)
    let draft = ArticleDraft.emptyGeneralDraft(editingProfile: store.activeProfile)
    store.setDrafts([draft])

    await assertPreparationError(.generalDraftRequiresProject, store: store, draftID: draft.id)
  }

  func testPreparationRejectsDraftOutsideActiveSite() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "ExternalPreviewInactiveSite")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let store = try makeIsolatedStore(rootURL: rootURL)
    var draft = ArticleDraft(siteProfileID: UUID(), title: "Other site", slug: "other-site")
    draft.repositoryPath = "content/posts/other-site.md"
    store.setDrafts([draft])

    await assertPreparationError(.inactiveSite, store: store, draftID: draft.id)
  }

  func testPreparationRejectsPrivateDraftImmediately() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "ExternalPreviewPrivateDraft")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let store = try makeIsolatedStore(rootURL: rootURL)
    var draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Secret Note",
      slug: "secret-note",
      visibility: .private,
      bodyMarkdown: "Private offline content"
    )
    draft.repositoryPath = "private/secret-note.md"
    store.setDrafts([draft])

    await assertPreparationError(.privateDraftRequiresLocalPreview, store: store, draftID: draft.id)
  }

  func testPrivateDraftBlocksRemoteAIActionsAndInlineContinuation() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "PrivateDraftRemoteAILock")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let store = try makeIsolatedStore(rootURL: rootURL)
    let remoteConfig = AIProviderConfig(
      preset: .openAICompatible,
      baseURL: "https://api.example.com/v1",
      model: "gpt-test",
      requiresAPIKey: true
    )
    store.updateActiveProfile { profile in
      profile.aiProviderConfig = remoteConfig
    }
    store.aiStore.grantAIDataSharingConsent(for: remoteConfig, enablingRemoteAI: true)
    var privateDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Private Diary",
      slug: "private-diary",
      visibility: .private,
      bodyMarkdown: "这段私密文字绝不能默认发往远端大模型服务。"
    )
    privateDraft.repositoryPath = "private/private-diary.md"
    store.setDrafts([privateDraft])

    let buffer = store.draftBodyEditorBuffer(for: privateDraft.id)
    let inlineResult = await store.aiStore.inlineContinuation(
      for: privateDraft.id,
      body: buffer.bodyMarkdown,
      bufferRevision: buffer.revision,
      cursorUTF16Location: (buffer.bodyMarkdown as NSString).length
    )
    XCTAssertNil(inlineResult)

    let actionResult = await store.aiStore.performAIAction(.suggestSummary, draft: privateDraft)
    XCTAssertNil(actionResult)
    XCTAssertEqual(
      PrivateRemoteAIError.privateDraftRequiresLocalModel.errorDescription,
      CoreL10n.text("私密文章默认禁止发送到远端 AI 服务；请改用本机模型，或先调整文章可见性。")
    )
  }

  func testFinalValidationFailsClosedForStopGenerationManifestAndDiskChanges() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "LocalSiteExternalPreviewValidation"
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let siteURL = rootURL.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: siteURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: siteURL.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true
    )
    let packageURL = siteURL.appendingPathComponent("package.json")
    try Data(#"{"scripts":{"dev":"astro dev"}}"#.utf8).write(to: packageURL)

    let processService = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(
        fileURL: rootURL.appendingPathComponent("preview-trust.json")
      ),
      // The controlled sleep process never binds a preview port. Keep this
      // validation test independent from other listeners and socket policy.
      isPortAvailable: { _ in true }
    )
    let store = try makeIsolatedStore(
      rootURL: rootURL,
      localSitePreviewService: LocalSitePreviewService(
        executableResolver: { _ in "/bin/sleep" },
        portAllocator: LocalSitePreviewPortAllocator(
          isPortAvailable: { _ in true },
          dynamicPort: { nil }
        )
      ),
      localSitePreviewProcessService: processService
    )
    defer { store.stopLocalSitePreviewImmediately() }
    store.updateActiveProfile { profile in
      profile.siteKind = .astro
      profile.localRepositoryRootPath = siteURL.path
      profile.markdownPathPattern = "src/content/blog/{slug}.md"
    }

    var draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Validated Preview",
      slug: "validated-preview",
      bodyMarkdown: "validated body"
    )
    draft.repositoryPath = "src/content/blog/validated-preview.md"
    store.setDrafts([draft])
    let preparation = try await store.prepareLocalSiteExternalPreview(for: draft.id)
    let articleFileURL = siteURL.appendingPathComponent(
      "src/content/blog/validated-preview.md"
    )
    let expectedFileContents = try String(contentsOf: articleFileURL, encoding: .utf8)

    let plan = try makeControlledPreviewPlan(
      profileID: store.activeProfileID,
      rootPath: siteURL.path,
      siteKind: .astro,
      previewURL: preparation.siteURL
    )
    store.publishingStore.localSitePreviewPlan = plan
    try authorizeAndStart(plan: plan, store: store, processService: processService)
    var generation = store.localSitePreviewValidationGeneration
    let fingerprint = try XCTUnwrap(plan.executionIdentity?.fingerprint)

    var isCurrent = await store.isLocalSiteExternalPreviewCurrent(
      preparation,
      targetURL: preparation.articleURL,
      executionFingerprint: fingerprint,
      previewGeneration: generation
    )
    XCTAssertTrue(isCurrent)
    isCurrent = await store.isLocalSiteExternalPreviewCurrent(
      preparation,
      targetURL: preparation.articleURL,
      executionFingerprint: fingerprint,
      previewGeneration: generation &+ 1
    )
    XCTAssertFalse(isCurrent)

    try Data("externally replaced".utf8).write(to: articleFileURL)
    isCurrent = await store.isLocalSiteExternalPreviewCurrent(
      preparation,
      targetURL: preparation.articleURL,
      executionFingerprint: fingerprint,
      previewGeneration: generation
    )
    XCTAssertFalse(isCurrent)
    try Data(expectedFileContents.utf8).write(to: articleFileURL)
    isCurrent = await store.isLocalSiteExternalPreviewCurrent(
      preparation,
      targetURL: preparation.articleURL,
      executionFingerprint: fingerprint,
      previewGeneration: generation
    )
    XCTAssertTrue(isCurrent)

    store.stopLocalSitePreviewImmediately()
    isCurrent = await store.isLocalSiteExternalPreviewCurrent(
      preparation,
      targetURL: preparation.articleURL,
      executionFingerprint: fingerprint,
      previewGeneration: generation
    )
    XCTAssertFalse(isCurrent)

    try authorizeAndStart(plan: plan, store: store, processService: processService)
    generation = store.localSitePreviewValidationGeneration
    try Data(#"{"scripts":{"dev":"astro dev --changed"}}"#.utf8).write(to: packageURL)
    isCurrent = await store.isLocalSiteExternalPreviewCurrent(
      preparation,
      targetURL: preparation.articleURL,
      executionFingerprint: fingerprint,
      previewGeneration: generation
    )
    XCTAssertFalse(isCurrent)
  }

  private func assertPreparationError(
    _ expected: LocalSiteExternalPreviewPreparationError,
    store: WorkbenchStore,
    draftID: UUID
  ) async {
    do {
      _ = try await store.prepareLocalSiteExternalPreview(for: draftID)
      XCTFail("Expected preparation to fail")
    } catch let error as LocalSiteExternalPreviewPreparationError {
      XCTAssertEqual(error, expected)
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
  }

  private func makeIsolatedStore(
    rootURL: URL,
    localSitePreviewService: LocalSitePreviewService = LocalSitePreviewService(),
    localSitePreviewProcessService: LocalSitePreviewProcessService? = nil
  ) throws -> WorkbenchStore {
    let suiteName = "LocalSiteExternalPreviewPreparationTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
    return WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("workbench.json")),
      localSitePreviewService: localSitePreviewService,
      localSitePreviewProcessService: localSitePreviewProcessService
        ?? LocalSitePreviewProcessService(
          trustStore: LocalSitePreviewTrustStore(
            fileURL: rootURL.appendingPathComponent("preview-trust.json")
          )
        ),
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: rootURL.appendingPathComponent("knowledge", isDirectory: true)
      ),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: rootURL.appendingPathComponent("attachments", isDirectory: true)
      ),
      rssReaderFileURL: rootURL.appendingPathComponent("rss-reader.json"),
      workspaceBackupDirectoryURL: rootURL.appendingPathComponent("backups", isDirectory: true),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults)
    )
  }

  private func makeControlledPreviewPlan(
    profileID: UUID,
    rootPath: String,
    siteKind: SiteKind,
    previewURL: URL
  ) throws -> LocalSitePreviewPlan {
    let arguments = ["30"]
    let executablePath = "/bin/sleep"
    let command = "sleep 30"
    let identity = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootPath,
      siteKind: siteKind,
      executablePath: executablePath,
      arguments: arguments,
      command: command
    )
    return LocalSitePreviewPlan(
      siteKind: siteKind,
      rootPath: identity.canonicalRootPath,
      executablePath: executablePath,
      arguments: arguments,
      command: command,
      previewURL: previewURL,
      notes: [],
      executionIdentity: identity
    )
  }

  private func authorizeAndStart(
    plan: LocalSitePreviewPlan,
    store: WorkbenchStore,
    processService: LocalSitePreviewProcessService
  ) throws {
    if let request = try processService.authorizationRequest(for: plan) {
      try processService.authorize(plan: plan, matching: request)
    }
    store.publishingStore.localSitePreviewPlan = plan
    let disposition = store.publishingStore.startLocalSitePreview()
    guard case .started = disposition else {
      throw LocalSitePreviewError.launchFailed(
        "Expected controlled preview process to start: \(disposition); "
          + store.localSitePreviewRuntimeStatus.message
      )
    }
    XCTAssertTrue(store.localSitePreviewRuntimeStatus.isRunning)
  }
}

final class JinfangLocalSitePreviewTests: XCTestCase {
  private func fixture() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "jinfang-preview-test-\(UUID())")
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("engine"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("scripts"), withIntermediateDirectories: true)
    try Data(
      #"{"name":"jinfang-site","scripts":{"build":"bash ./build.sh","dev":"node ./engine/dev.mjs","check":"bash ./scripts/check.sh","verify":"node ./scripts/verify-site.mjs public"}}"#
        .utf8
    ).write(to: root.appendingPathComponent("package.json"))
    for path in [
      "build.sh", "engine/dev.mjs", "engine/build.mjs", "scripts/check-private-boundary.sh",
    ] {
      try Data("// synthetic fixture\n".utf8).write(to: root.appendingPathComponent(path))
    }
    return root.standardizedFileURL.resolvingSymlinksInPath()
  }

  private var service: LocalSitePreviewService {
    LocalSitePreviewService(
      executableResolver: { _ in "/usr/bin/true" },
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { $0 == 23456 }, dynamicPort: { 23456 })
    )
  }

  func testLegacyZolaProfileUsesNativePreviewWithExplicitPublicDefaultAndDynamicPort() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .zola
    profile.localRepositoryRootPath = root.path
    let plan = try XCTUnwrap(service.plan(profile: profile))
    XCTAssertEqual(plan.siteKind, .jinfang)
    XCTAssertEqual(plan.arguments, ["engine/dev.mjs"])
    XCTAssertFalse(plan.includesDrafts)
    XCTAssertEqual(plan.previewURL.absoluteString, "http://127.0.0.1:23456")
    XCTAssertTrue(plan.command.contains("'HOST=127.0.0.1' 'PORT=23456' 'INCLUDE_DRAFTS=0'"))
    XCTAssertTrue(plan.diagnostics.isReadyToStart)
    XCTAssertTrue(
      plan.executionIdentity?.manifestRelativePaths.contains("scripts/check-private-boundary.sh")
        == true)
  }

  func testDraftModeChangesReviewedCommandAndTrustFingerprint() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .jinfang
    profile.localRepositoryRootPath = root.path
    let publicPlan = try XCTUnwrap(service.plan(profile: profile))
    let draftPlan = try XCTUnwrap(
      service.plan(profile: profile, repositoryReport: nil, includeDrafts: true))
    XCTAssertEqual(draftPlan.arguments, ["engine/dev.mjs", "--drafts"])
    XCTAssertTrue(draftPlan.includesDrafts)
    XCTAssertNotEqual(
      publicPlan.executionIdentity?.fingerprint, draftPlan.executionIdentity?.fingerprint)
    let environment = LocalSitePreviewProcessService.launchEnvironment(
      for: publicPlan,
      from: [
        "HOME": "/tmp/fixture", "HOST": "0.0.0.0", "PORT": "9999", "INCLUDE_DRAFTS": "1",
        "SSG_PREVIEW_DRAFTS": "1",
      ])
    XCTAssertEqual(environment["HOST"], "127.0.0.1")
    XCTAssertEqual(environment["PORT"], "23456")
    XCTAssertEqual(environment["INCLUDE_DRAFTS"], "0")
    XCTAssertEqual(environment["SSG_PREVIEW_DRAFTS"], "0")
  }

  func testImportedChineseSourcePathWinsOverSlugPatternForPreview() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .zola
    profile.localRepositoryRootPath = root.path
    profile.contentRoot = "content/posts"
    profile.markdownPathPattern = "content/posts/{slug}.md"
    var draft = ArticleDraft(
      siteProfileID: profile.id, title: "Synthetic", slug: "synthetic", bodyMarkdown: "fixture")
    draft.repositoryPath = "content/posts/2026/测试文章.md"
    let plan = try XCTUnwrap(service.plan(profile: profile))
    let url = try XCTUnwrap(service.previewURL(for: draft, profile: profile, plan: plan))
    XCTAssertEqual(url.path, "/posts/2026/测试文章")
  }

  func testChangingImportedExecutableSourceInvalidatesIdentity() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = try LocalSitePreviewExecutionFingerprint.manifestDigest(
      rootPath: root.path, siteKind: .jinfang)
    try Data("// changed imported module\n".utf8).write(
      to: root.appendingPathComponent("engine/build.mjs"))
    let second = try LocalSitePreviewExecutionFingerprint.manifestDigest(
      rootPath: root.path, siteKind: .jinfang)
    XCTAssertNotEqual(first, second)
    try Data("// new import\n".utf8).write(to: root.appendingPathComponent("engine/new-module.mjs"))
    XCTAssertNotEqual(
      second,
      try LocalSitePreviewExecutionFingerprint.manifestDigest(
        rootPath: root.path, siteKind: .jinfang))
  }

  func testExecutableSourceSymlinkFailsClosed() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("engine/escape.mjs"),
      withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
    XCTAssertThrowsError(
      try LocalSitePreviewExecutionFingerprint.manifestDigest(
        rootPath: root.path, siteKind: .jinfang))
  }

  func testOfficialLocalNodeDiscoveryRejectsSpoofsAndWritableDirectories() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(
      "node-preview-home-\(UUID())")
    defer { try? FileManager.default.removeItem(at: home) }
    #if arch(arm64)
      let architecture = "arm64"
    #else
      let architecture = "x64"
    #endif
    let valid = "node-v24.22.1-darwin-" + architecture
    let invalid = [
      "node-v24.22.1-darwin-" + architecture + "-spoof", "node-vlatest-darwin-" + architecture,
      "other-v24.22.1-darwin-" + architecture,
    ]
    for name in [valid] + invalid {
      let bin = home.appendingPathComponent(".local/opt/" + name + "/bin")
      try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
    }
    let linkedTarget = home.appendingPathComponent("outside-distribution/bin")
    try FileManager.default.createDirectory(at: linkedTarget, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: home.appendingPathComponent(".local/opt/node-v25.0.0-darwin-" + architecture),
      withDestinationURL: linkedTarget.deletingLastPathComponent()
    )
    let directories = LocalSitePreviewProcessService.trustedToolDirectories(
      homeDirectoryPath: home.path, inheritedPATH: nil)
    let nodeBin = home.appendingPathComponent(".local/opt/" + valid + "/bin")
    XCTAssertTrue(directories.contains(nodeBin.path))
    XCTAssertEqual(directories.filter { $0.contains("/.local/opt/") }.count, 1)
    let executable = nodeBin.appendingPathComponent("node")
    try Data("#!/bin/sh\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    XCTAssertTrue(
      LocalSitePreviewProcessService.isTrustedExecutable(
        atPath: executable.path, homeDirectoryPath: home.path))
    let environment = LocalSitePreviewProcessService.launchEnvironment(from: ["HOME": home.path])
    XCTAssertTrue(
      environment["PATH"]?.split(separator: ":").contains(Substring(nodeBin.path)) == true)
    try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: nodeBin.path)
    XCTAssertFalse(
      LocalSitePreviewProcessService.trustedToolDirectories(homeDirectoryPath: home.path).contains(
        nodeBin.path))
  }

  @MainActor
  func testVisibilitySelectionSurvivesRefreshAndInvalidatesPreparedOpenGeneration() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .zola
    profile.localRepositoryRootPath = root.path
    let store = PublishingStore(
      profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: [],
      repositoryTokenStore: .inMemoryRepository(),
      localSitePreviewService: service
    )
    store.refreshLocalSitePreviewPlan(for: profile)
    let generation = store.localSitePreviewGeneration
    XCTAssertNil(store.setJinfangPreviewIncludesDrafts(true, profile: profile))
    XCTAssertGreaterThan(store.localSitePreviewGeneration, generation)
    XCTAssertTrue(store.localSitePreviewPlan?.includesDrafts == true)
    store.refreshLocalSitePreviewPlan(for: profile)
    XCTAssertTrue(store.localSitePreviewPlan?.includesDrafts == true)
    XCTAssertEqual(store.localSitePreviewPlan?.siteKind, .jinfang)
    store.localSitePreviewRuntimeStatus = LocalSitePreviewRuntimeStatus(
      isRunning: true, previewURL: store.localSitePreviewPlan?.previewURL,
      message: "synthetic running state")
    let restart = store.setJinfangPreviewIncludesDrafts(false, profile: profile)
    guard let restart, case .needsConfirmation = restart else {
      return XCTFail("Restart must confirm the changed public command before launch")
    }
    XCTAssertFalse(store.localSitePreviewPlan?.includesDrafts ?? true)
    XCTAssertFalse(store.localSitePreviewRuntimeStatus.isReachable)
    store.stopLocalSitePreviewImmediately()
  }

  @MainActor
  func testQueuedStopCannotTerminateReplacementProcess() async throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let identity = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: UUID(), rootPath: root.path, siteKind: .zola,
      executablePath: "/bin/sleep", arguments: ["30"], command: "synthetic sleep preview"
    )
    let trust = LocalSitePreviewTrustStore(fileURL: root.appendingPathComponent("test-trust.json"))
    try trust.authorize(identity)
    let processService = LocalSitePreviewProcessService(trustStore: trust)
    defer { processService.stop() }
    let plan = LocalSitePreviewPlan(
      siteKind: .zola, rootPath: root.path, executablePath: "/bin/sleep",
      arguments: ["30"], command: "synthetic sleep preview",
      previewURL: try XCTUnwrap(URL(string: "http://127.0.0.1")), notes: [],
      executionIdentity: identity
    )
    let original = try processService.start(plan: plan)
    let staleStop = processService.makeStopTask()
    let replacement = try processService.start(plan: plan)
    XCTAssertTrue(replacement.isRunning)
    XCTAssertNotEqual(original.processIdentifier, replacement.processIdentifier)
    await staleStop.value
    XCTAssertTrue(processService.status.isRunning)
    XCTAssertEqual(processService.status.processIdentifier, replacement.processIdentifier)
  }

}
