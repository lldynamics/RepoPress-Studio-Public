import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

final class FirstRunSetupPresentationTests: XCTestCase {
  func testWritingHandoffRetryAdoptsEditsOnlyForTheSameSite() {
    let original = SiteProfile.defaultProfile
    var edited = original
    edited.contentRoot = "fixed/content"
    XCTAssertNil(
      FirstRunRepositoryHandoffPresentation.profileForPreparation(
        original: original, current: edited, isRetry: false))
    XCTAssertEqual(
      FirstRunRepositoryHandoffPresentation.profileForPreparation(
        original: original, current: edited, isRetry: true), edited)
    let otherSite = SiteProfile(name: "Other site")
    XCTAssertNil(
      FirstRunRepositoryHandoffPresentation.profileForPreparation(
        original: original, current: otherSite, isRetry: true))
  }

  @MainActor
  func testCreatingHandoffArticleLeavesOtherWindowSharedSelectionUntouched() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("FirstRunWindowCreation-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("workbench.json")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let original = ArticleDraft(siteProfileID: store.activeProfileID, title: "Other window")
    store.setDrafts([original])
    store.setSelectedDraftID(original.id)
    store.selectSection(.sync)
    let originalScope = store.draftListContentScope

    let createdID = store.createDraftWithoutChangingSelection()

    XCTAssertNotEqual(createdID, original.id)
    XCTAssertTrue(
      store.drafts.contains { $0.id == createdID && $0.siteProfileID == store.activeProfileID })
    XCTAssertEqual(store.selectedDraftID, original.id)
    XCTAssertEqual(store.selectedSection, .sync)
    XCTAssertEqual(store.draftListContentScope, originalScope)
  }

  func testWritingHandoffOffersOnlyArticlesFromTheConnectedSite() {
    let profileID = UUID()
    let older = ArticleDraft(siteProfileID: profileID, title: "Older")
    var recent = ArticleDraft(siteProfileID: profileID, title: "Recent")
    recent.updatedAt = older.updatedAt.addingTimeInterval(10)
    var otherSite = ArticleDraft(siteProfileID: UUID(), title: "Other site")
    otherSite.updatedAt = recent.updatedAt.addingTimeInterval(10)
    let result = LocalContentImportOperationResult(
      summary: .init(insertedCount: 1, updatedCount: 0, skippedCount: 0),
      outcome: .succeeded
    )

    XCTAssertEqual(
      FirstRunRepositoryHandoffPresentation.state(
        result: result, drafts: [otherSite, older, recent], profileID: profileID
      ),
      .ready(insertedCount: 1, availableCount: 2, latestDraftID: recent.id, hasWarnings: false)
    )
  }

  func testWritingHandoffDistinguishesEmptyRepositoryFailureAndCancellation() {
    let profileID = UUID()
    XCTAssertEqual(
      FirstRunRepositoryHandoffPresentation.state(
        result: .empty(outcome: .succeeded), drafts: [], profileID: profileID
      ),
      .ready(insertedCount: 0, availableCount: 0, latestDraftID: nil, hasWarnings: false)
    )
    XCTAssertEqual(
      FirstRunRepositoryHandoffPresentation.state(
        result: .empty(outcome: .failed), drafts: [], profileID: profileID
      ), .failed
    )
    XCTAssertEqual(
      FirstRunRepositoryHandoffPresentation.state(
        result: .empty(outcome: .cancelled), drafts: [], profileID: profileID
      ), .cancelled
    )
  }

  func testWritingHandoffKeepsPartialImportVisibleAsAWarning() {
    let profileID = UUID()
    let draft = ArticleDraft(siteProfileID: profileID, title: "Imported")
    XCTAssertEqual(
      FirstRunRepositoryHandoffPresentation.state(
        result: .init(
          summary: .init(insertedCount: 1, updatedCount: 0, skippedCount: 1), outcome: .partial),
        drafts: [draft], profileID: profileID
      ),
      .ready(insertedCount: 1, availableCount: 1, latestDraftID: draft.id, hasWarnings: true)
    )
  }

  func testFirstRunOffersExistingCloneAndLocalDraftPaths() {
    XCTAssertEqual(
      FirstRunSetupPath.allCases.map(\.rawValue),
      [
        "connectExistingRepository",
        "cloneRemoteRepository",
        "localDrafts",
      ]
    )
    XCTAssertEqual(
      FirstRunSetupPath.allCases.map(\.title),
      ["连接已有仓库", "从 GitHub/GitLab 克隆", "暂不配置站点"]
    )
    XCTAssertEqual(
      FirstRunSetupPath.allCases.map(\.destination),
      [.repositoryWizard, .repositoryWizard, .localDrafts]
    )
  }

  func testCloneURLDiagnosticsConvertsSSHAndReportsValidationHints() {
    XCTAssertNil(FirstRunCloneURLDiagnostics.validationHint(for: ""))
    XCTAssertNil(
      FirstRunCloneURLDiagnostics.validationHint(for: "https://github.com/octocat/hello-world.git")
    )

    XCTAssertEqual(
      FirstRunCloneURLDiagnostics.convertedHTTPSURL(
        fromSSHText: "git@github.com:octocat/hello-world.git"
      ),
      "https://github.com/octocat/hello-world.git"
    )
    XCTAssertEqual(
      FirstRunCloneURLDiagnostics.convertedHTTPSURL(
        fromSSHText: "ssh://git@gitlab.com/group/subgroup/blog.git"
      ),
      "https://gitlab.com/group/subgroup/blog.git"
    )
    XCTAssertNotNil(
      FirstRunCloneURLDiagnostics.validationHint(
        for: "git@github.com:octocat/hello-world.git"
      )
    )
    XCTAssertNil(
      FirstRunCloneURLDiagnostics.convertedHTTPSURL(
        fromSSHText: "git@bitbucket.org:team/blog.git"
      )
    )
    XCTAssertNotNil(
      FirstRunCloneURLDiagnostics.validationHint(
        for: "git@bitbucket.org:team/blog.git"
      )
    )
    XCTAssertNotNil(
      FirstRunCloneURLDiagnostics.validationHint(
        for: "not-a-valid-url"
      )
    )
  }

  func testCloneSourceNormalizesBrowserRoutesWithoutRelaxingInputChecks() {
    for (input, expected) in [
      ("https://github.com/example/site/tree/main", "https://github.com/example/site"),
      ("https://gitlab.com/group/nested/site/-/tree/main", "https://gitlab.com/group/nested/site"),
    ] {
      XCTAssertEqual(FirstRunRepositoryCloneSource(text: input)?.url.absoluteString, expected)
    }
    for input in [
      "https://github.com/example/site/tree/%2e%2e",
      "https://github.com/example/site/tree/main?token=synthetic",
      "https://user:synthetic@github.com/example/site/tree/main",
      "https://github.com/example/site/tree/a%2fb",
      "https://github.com/example/site/unrecognized/main",
    ] {
      XCTAssertNil(FirstRunRepositoryCloneSource(text: input), input)
    }
  }

  func testCloneSourceAcceptsOnlyCanonicalGitHubAndGitLabHTTPSRepositories() {
    XCTAssertEqual(
      FirstRunRepositoryCloneSource(text: "https://github.com/example/my-site.git")?.folderName,
      "my-site"
    )
    XCTAssertEqual(
      FirstRunRepositoryCloneSource(text: "https://gitlab.com/group/project/site")?.folderName,
      "site"
    )
    for rejected in [
      "http://github.com/example/site",
      "https://github.com.evil.example/example/site",
      "https://user:secret@github.com/example/site",
      "https://github.com/example/site?token=secret",
      "https://github.com/example/site#fragment",
      "https://github.com/example/%2e%2e/site",
      "https://github.com/example%2Fother/site",
      "https://github.com/example/site/extra",
    ] {
      XCTAssertNil(FirstRunRepositoryCloneSource(text: rejected), rejected)
    }
  }

  @MainActor
  func testCloneRefusesAnExistingDestinationWithoutChangingItsContents() async throws {
    let parent = FileManager.default.temporaryDirectory
      .appendingPathComponent("FirstRunCloneCollision-\(UUID().uuidString)", isDirectory: true)
    let destination = parent.appendingPathComponent("site", isDirectory: true)
    let marker = destination.appendingPathComponent("keep.txt")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    try "keep".write(to: marker, atomically: true, encoding: .utf8)
    let source = try XCTUnwrap(
      FirstRunRepositoryCloneSource(text: "https://github.com/example/site"))

    do {
      _ = try await FirstRunRepositoryCloneService.clone(source, in: parent)
      XCTFail("Existing destination must reject clone")
    } catch FirstRunRepositoryCloneError.destinationExists {
      XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "keep")
    }
  }

  func testOnlyRepositoryPathCarriesAStagedProfileToTheFinalCommit() {
    var stagedProfile = SiteProfile.defaultProfile
    stagedProfile.applyPublishingDefaults(for: .astro)
    stagedProfile.localRepositoryRootPath = "/tmp/site"

    let repositoryCompletion = FirstRunSetupCompletion(
      path: .connectExistingRepository,
      stagedProfile: stagedProfile
    )
    XCTAssertEqual(repositoryCompletion.stagedProfile?.siteKind, .astro)
    XCTAssertEqual(repositoryCompletion.stagedProfile?.localRepositoryRootPath, "/tmp/site")

    let localDraftCompletion = FirstRunSetupCompletion(
      path: .localDrafts,
      stagedProfile: nil
    )
    XCTAssertNil(localDraftCompletion.stagedProfile)
  }

  @MainActor
  func testAutoConfigurationProposalOnlyChangesTheStagedProfile() throws {
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("FirstRunAutoConfiguration-\(UUID().uuidString)", isDirectory: false)
    defer { try? FileManager.default.removeItem(at: fileURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let originalProfile = store.activeProfile
    let repositoryURL = URL(fileURLWithPath: "/tmp/detected-astro-site", isDirectory: true)
    let proposal = RepositoryAutoConfigurationProposal(
      detectedKind: .astro,
      evidence: ["astro.config.mjs"],
      isGitRepository: true,
      contentRoot: "src/content/articles",
      assetRoot: "public",
      frontMatterStyle: .yaml,
      markdownPathPattern: "src/content/articles/{slug}.mdx"
    )
    var staging = FirstRunSetupProfileStaging(profile: originalProfile)

    staging.applyAutoConfigurationProposal(proposal, repositoryURL: repositoryURL)

    XCTAssertEqual(store.activeProfile, originalProfile)
    XCTAssertEqual(staging.profile.siteKind, .astro)
    XCTAssertEqual(staging.profile.localRepositoryRootPath, repositoryURL.path)
    XCTAssertEqual(staging.profile.contentRoot, "src/content/articles")
    XCTAssertEqual(staging.profile.assetRoot, "public")
    XCTAssertEqual(staging.profile.frontMatterStyle, .yaml)
    XCTAssertEqual(staging.profile.markdownPathPattern, "src/content/articles/{slug}.mdx")
  }

  func testManualRuleOverridesRemainInTheStagedProfile() {
    var staging = FirstRunSetupProfileStaging(profile: .defaultProfile)

    staging.selectSiteKind(.hugo)
    staging.selectFrontMatterStyle(.toml)
    staging.setContentRoot("content/articles")
    staging.setMarkdownPathPattern("content/articles/{year}/{slug}.md")

    XCTAssertEqual(staging.profile.siteKind, .hugo)
    XCTAssertEqual(staging.profile.frontMatterStyle, .toml)
    XCTAssertEqual(staging.profile.contentRoot, "content/articles")
    XCTAssertEqual(staging.profile.markdownPathPattern, "content/articles/{year}/{slug}.md")
  }

  @MainActor
  func testStagedSiteKindAndPublishingChoicesDoNotMutateTheStoreBeforeFinalCommit() throws {
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("FirstRunStaging-\(UUID().uuidString)", isDirectory: false)
    defer { try? FileManager.default.removeItem(at: fileURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let originalProfile = store.activeProfile
    var staging = FirstRunSetupProfileStaging(profile: originalProfile)

    staging.selectSiteKind(.astro)
    staging.selectRepositoryProvider(.gitlab)
    staging.selectPublishStrategy(.reviewRequest)
    staging.selectRepositoryRoot(URL(fileURLWithPath: "/tmp/staged-site"))

    XCTAssertEqual(store.activeProfile, originalProfile)
    XCTAssertEqual(staging.profile.siteKind, .astro)
    XCTAssertEqual(staging.profile.repositoryProvider, .gitlab)
    XCTAssertEqual(staging.profile.repositoryPublishStrategy, .reviewRequest)
    XCTAssertEqual(staging.profile.localRepositoryRootPath, "/tmp/staged-site")
  }

  @MainActor
  func testRepositorySetupIsPersistedBeforeCompletionIsReported() throws {
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("FirstRunCommit-\(UUID().uuidString)", isDirectory: false)
    defer { try? FileManager.default.removeItem(at: fileURL) }
    let initialStore = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertTrue(initialStore.saveCurrentStateSynchronously())
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertFalse(store.hasUnsavedChanges)
    var stagedProfile = store.activeProfile
    stagedProfile.localRepositoryRootPath = "/tmp/committed-site"

    let result = FirstRunSetupPersistenceCommit.apply(
      FirstRunSetupCompletion(
        path: .connectExistingRepository,
        stagedProfile: stagedProfile
      ),
      to: store
    )

    XCTAssertEqual(result, .completed)
    XCTAssertFalse(store.hasUnsavedChanges)
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.activeProfile.localRepositoryRootPath, "/tmp/committed-site")
  }

  @MainActor
  func testRepositorySetupReportsFailureInsteadOfCompletingWhenPersistenceFails() {
    let invalidFileURL = URL(fileURLWithPath: "/dev/null/FirstRun-\(UUID().uuidString).json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: invalidFileURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    var repositoryDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "保留仓库绑定",
      slug: "keep-repository-binding",
      bodyMarkdown: "正文",
      repositoryPath: "content/post.md",
      repositorySHA: "known-remote-sha"
    )
    repositoryDraft.normalizeRepositoryBinding(for: store.activeProfile)
    store.setDrafts([repositoryDraft])
    let originalProfile = store.activeProfile
    let originalDraft = store.drafts[0]
    var stagedProfile = store.activeProfile
    stagedProfile.localRepositoryRootPath = "/tmp/not-persisted-site"
    stagedProfile.repositoryProvider = .gitlab
    stagedProfile.repositoryBaseURL = RepositoryProvider.gitlab.defaultBaseURL

    let result = FirstRunSetupPersistenceCommit.apply(
      FirstRunSetupCompletion(
        path: .connectExistingRepository,
        stagedProfile: stagedProfile
      ),
      to: store
    )

    guard case .failed(let message, let requiresSamePathRetry) = result else {
      return XCTFail("保存失败时不应报告首次设置完成")
    }
    XCTAssertTrue(message.contains("设置尚未标记为完成"))
    XCTAssertFalse(requiresSamePathRetry)
    XCTAssertTrue(store.hasUnsavedChanges)
    XCTAssertEqual(store.activeProfile, originalProfile)
    XCTAssertEqual(store.drafts, [originalDraft])
    XCTAssertEqual(store.drafts[0].repositorySHA, "known-remote-sha")
  }

  @MainActor
  func testLocalDraftPersistenceFailureRequiresRetryingTheSamePath() {
    let invalidFileURL = URL(fileURLWithPath: "/dev/null/FirstRunLocal-\(UUID().uuidString).json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: invalidFileURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())

    let result = FirstRunSetupPersistenceCommit.apply(
      FirstRunSetupCompletion(path: .localDrafts, stagedProfile: nil),
      to: store
    )

    guard case .failed(_, let requiresSamePathRetry) = result else {
      return XCTFail("本地草稿保存失败时不应报告首次设置完成")
    }
    XCTAssertTrue(requiresSamePathRetry)
    XCTAssertEqual(store.activeProfile.purpose, .generalDraftBackup)
  }

  func testDraftRecoveryDiscardIsTheOnlyDestructiveRecoveryAction() {
    XCTAssertFalse(DraftRecoveryAction.restore.requiresConfirmation)
    XCTAssertFalse(DraftRecoveryAction.deferHandling.requiresConfirmation)
    XCTAssertTrue(DraftRecoveryAction.discard.requiresConfirmation)
  }

  @MainActor
  func testLocalDraftWorkspaceReusesAnEmptyDefaultProfile() throws {
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("FirstRunLocalDrafts-\(UUID().uuidString)", isDirectory: false)
    defer { try? FileManager.default.removeItem(at: fileURL) }

    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )

    store.prepareLocalDraftWorkspace()

    XCTAssertEqual(store.profiles.count, 1)
    XCTAssertEqual(store.activeProfile.name, "本地草稿")
    XCTAssertEqual(store.activeProfile.purpose, SiteProfilePurpose.generalDraftBackup)
    XCTAssertTrue(store.activeProfile.localRepositoryRootPath.isEmpty)
    XCTAssertEqual(store.draftListContentScope, DraftListContentScope.general)
    XCTAssertEqual(store.selectedSection, WorkspaceSection.writing)
    XCTAssertTrue(store.selectedDraft?.isGeneralDraft == true)
  }

  @MainActor
  func testLocalDraftWorkspaceReusesLegacyPlaceholderDraft() throws {
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("FirstRunLegacyDrafts-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: fileURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    var initial = try XCTUnwrap(store.selectedDraft)
    initial.bodyMarkdown = "# 未命名文章\n\n从这里开始写作。\n"
    store.updateDraft(initial)

    store.prepareLocalDraftWorkspace()

    XCTAssertEqual(store.profiles.count, 1)
    XCTAssertTrue(store.drafts.first { $0.id == initial.id }?.isGeneralDraft == true)
  }

  @MainActor
  func testLocalDraftWorkspacePreservesUserEditedInitialBodyAndSite() throws {
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("FirstRunEditedDrafts-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: fileURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let profileID = store.activeProfileID
    var initial = try XCTUnwrap(store.selectedDraft)
    initial.bodyMarkdown = "My first paragraph"
    store.updateDraft(initial)

    store.prepareLocalDraftWorkspace()

    XCTAssertEqual(store.profiles.count, 2)
    let preserved = try XCTUnwrap(store.drafts.first { $0.id == initial.id })
    XCTAssertEqual(preserved.bodyMarkdown, "My first paragraph")
    XCTAssertEqual(preserved.siteProfileID, profileID)
    XCTAssertFalse(preserved.isGeneralDraft)
  }
}

/// Test credential stores never read or write the developer's login Keychain;
/// `check_test_isolation.py` requires them wherever production defaults would.
/// Shared by this test target, which is at its Workbench import ceiling.
extension KeychainTokenStore {
  static func inMemoryAI() -> KeychainTokenStore {
    inMemory(accountPrefix: "ai-provider")
  }

  static func inMemoryRepository() -> KeychainTokenStore {
    inMemory(accountPrefix: "repository-provider")
  }

  static func inMemoryDeployment() -> KeychainTokenStore {
    inMemory(accountPrefix: "deployment-provider")
  }

  private static func inMemory(accountPrefix: String) -> KeychainTokenStore {
    KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.\(accountPrefix).\(UUID().uuidString)",
      accountPrefix: accountPrefix, inMemory: true)
  }
}
