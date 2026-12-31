import SwiftUI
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
      ["拖入或选择博客文件夹", "从 GitHub/GitLab 克隆", "先写一篇本地草稿"]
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

extension FirstRunSetupPresentationTests {
  @MainActor
  func testGeneratedCoverKeepsBodyAndPriorAttachmentAndRejectsOldRevision() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("store.json")),
      safeMode: true, knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("attachments")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    var original = try XCTUnwrap(store.selectedDraft)
    original.title = "湖边手记"
    original.bodyMarkdown = "保留这段正文。"
    store.updateDraft(original)
    let initial = try XCTUnwrap(store.selectedDraft)
    let first = ArticleCoverImport(draft: .constant(initial), store: store)
    let png = try StudioCoverCard(theme: .lake, title: initial.title, site: "示例站点").png()
    try await first.save(png)
    let one = try XCTUnwrap(store.selectedDraft)
    let previous = try XCTUnwrap(one.attachments.last)
    XCTAssertEqual(one.coverAttachmentID, previous.id)
    XCTAssertEqual(previous.altText, initial.title)
    try await ArticleCoverImport(draft: .constant(one), store: store).save(
      StudioCoverCard(theme: .camp, title: initial.title, site: "示例站点").png())
    let two = try XCTUnwrap(store.selectedDraft)
    XCTAssertEqual(two.bodyMarkdown, initial.bodyMarkdown)
    XCTAssertEqual(two.attachments.count, initial.attachments.count + 2)
    XCTAssertTrue(two.attachments.contains(previous))
    XCTAssertEqual(two.coverAttachmentID, two.attachments.last?.id)
    XCTAssertNotEqual(two.coverAttachmentID, previous.id)
    for attachment in two.attachments.suffix(2) {
      let path = try XCTUnwrap(attachment.sourceFilePath)
      XCTAssertTrue(FileManager.default.isReadableFile(atPath: path))
      let temporaryURL = FileManager.default.temporaryDirectory
        .appendingPathComponent(attachment.originalFilename)
      XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryURL.path))
    }
    do {
      try await first.save(png)
      XCTFail("A stale cover must not overwrite a later edit")
    } catch let error as CocoaError {
      XCTAssertEqual(error.code, .userCancelled)
    }
    XCTAssertEqual(store.selectedDraft?.coverAttachmentID, two.coverAttachmentID)
    XCTAssertEqual(store.selectedDraft?.attachments, two.attachments)
  }

  #if DEBUG
    func testShowcaseUsesIsolatedCopiesAndLeavesAutomationArticleAlone() throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let assets = (StudioArtwork.covers + StudioArtwork.diagrams).compactMap(\.url)
      let persistence = WorkbenchPersistence(fileURL: root.appendingPathComponent("studio.json"))
      try ScreenshotDemoDataService.preparePersistence(
        persistence, resetsDraftRecovery: false, editorialAssets: assets)
      let initial = try XCTUnwrap(persistence.load())
      let showcase = try XCTUnwrap(initial.drafts.first { $0.title.hasPrefix("湖边手记") })
      XCTAssertEqual(showcase.coverAttachmentID, showcase.attachments.first?.id)
      XCTAssertFalse(showcase.bodyMarkdown.hasPrefix("# "))
      XCTAssertEqual(showcase.slug, "morning-at-the-lake")
      XCTAssertEqual(initial.drafts.flatMap(\.attachments).count, 14)
      for image in initial.drafts.flatMap(\.attachments) {
        let path = try XCTUnwrap(image.sourceFilePath)
        XCTAssertTrue(path.hasPrefix(root.path + "/"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)).count, Int(image.byteSize))
      }
      try ScreenshotDemoDataService.preparePersistence(
        persistence, resetsDraftRecovery: true, editorialAssets: assets)
      let fixture = try XCTUnwrap(
        persistence.load()?.drafts.first { $0.title == "RepoPress Studio 发布流程" })
      XCTAssertTrue(fixture.bodyMarkdown.hasPrefix("# RepoPress Studio 发布流程"))
    }
  #endif
}

@MainActor
final class StudioEntryPointTests: XCTestCase {
  private func makeStore(at root: URL) -> WorkbenchStore {
    WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("studio.json")),
      safeMode: true, knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("attachments")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
  }

  func testFirstRunShowsAllWritingPathsAndForwardsLocalDraftOnce() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(at: root)
    var choices: [FirstRunSetupPath] = []
    let view = FirstRunSetupView(
      store: store,
      finish: {
        choices.append($0.path)
        return .completed
      }, skip: { XCTFail("Writing must not skip setup") })
    let fixture = EditorAccessibilityFixture(view, width: 740, height: 620)
    defer { fixture.tearDown() }
    let identifiers = [
      "first-run-choose-blog-folder", "first-run-write-local-draft", "first-run-open-clone",
      "first-run-open-publishing-rehearsal", "first-run-experience-simple",
      "first-run-experience-blog", "first-run-experience-professional",
    ]
    try await fixture.wait {
      identifiers.allSatisfy { fixture.element(identifier: $0) != nil }
    }
    XCTAssertTrue(choices.isEmpty)
    try fixture.press(identifier: "first-run-write-local-draft")
    try await fixture.wait { choices == [.localDrafts] }
  }

  func testReturningFromHomePreservesBothOpenArticles() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(at: root)
    let primary = ArticleDraft(siteProfileID: store.activeProfileID, title: "First", slug: "first")
    let second = ArticleDraft(siteProfileID: store.activeProfileID, title: "Second", slug: "second")
    store.setDrafts([primary, second])
    let tabs = WorkspaceWritingTabsState(initialDraftID: primary.id)
    tabs.openInSecondaryPane(second.id, pinPrimary: true)
    let selected = tabs.activeDraftID
    let original = tabs.tabs
    let session = WorkspaceWindowSession(
      selectedSection: .writing, selectedDraftID: selected, writingTabsState: tabs)
    let router = WorkspaceSceneCommandRouter()
    let sidebar = EditorAccessibilityFixture(
      WritingDraftColumn(
        store: store, isCompact: true, selectedDraftID: selected,
        onSelectDraft: { _ in XCTFail("Home must preserve the selected article") },
        onFocusDraft: { _, _ in }, writingListState: session.writingListState
      )
      .environmentObject(router)
      .environment(\.workspaceWindowSession, session), width: 320, height: 850)
    defer { sidebar.tearDown() }
    try await sidebar.wait { sidebar.element(identifier: "writing-open-home") != nil }
    XCTAssertFalse(tabs.isShowingWritingHome)
    try sidebar.press(identifier: "writing-open-home")
    try await sidebar.wait { tabs.isShowingWritingHome }
    let view = WritingMultiDocumentWorkspaceView(
      store: store, selectedDraftID: selected, windowSession: session, tabsState: tabs
    )
    .environment(\.workspaceWindowID, session.windowID)
    .environment(\.workspaceWindowSession, session)
    .environmentObject(WorkbenchLocalSitePreviewFeatureFacade(store: store))
    .environmentObject(router)
    let fixture = EditorAccessibilityFixture(view, width: 960, height: 720)
    defer { fixture.tearDown() }
    try await fixture.wait { fixture.element(identifier: "writing-home-resume") != nil }
    try fixture.press(identifier: "writing-home-resume")
    try await fixture.wait { !tabs.isShowingWritingHome }
    XCTAssertEqual(tabs.tabs, original)
    XCTAssertEqual(tabs.primaryDraftID, primary.id)
    XCTAssertEqual(tabs.secondaryDraftID, second.id)
    XCTAssertEqual(tabs.activeDraftID, selected)
  }

  func testWritingHomeDoesNotStartPreflightOrReuseStaleResults() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = makeStore(at: root)
    let site = store.activeProfileID
    let draft = ArticleDraft(siteProfileID: site, title: "Home", slug: "home")
    store.setDrafts([draft])
    let current = try XCTUnwrap(store.draft(for: draft.id))
    let queue = store.draftTaskQueue
    queue.invalidateAll()
    let priorAudit = store.siteLinkAuditRefreshKey
    XCTAssertEqual(store.writingHomeDrafts().map { $0.draft.id }, [draft.id])
    XCTAssertNil(queue.cachedState(for: current, profileID: site))
    XCTAssertEqual(store.siteLinkAuditRefreshKey, priorAudit)

    let projected = try XCTUnwrap(store.draftTaskQueueStates(for: [current])[draft.id])
    XCTAssertEqual(queue.cachedState(for: current, profileID: site), projected)
    XCTAssertNil(queue.cachedState(for: current, profileID: UUID()))
    var edited = current
    edited.updatedAt = current.updatedAt.addingTimeInterval(1)
    XCTAssertNil(queue.cachedState(for: edited, profileID: site))
    var restricted = current
    restricted.visibility = .private
    XCTAssertNil(queue.cachedState(for: restricted, profileID: site))
  }

  func testSocialPreviewClearsThePreviousImageWhenThePathIsRemoved() async throws {
    let url = try XCTUnwrap(StudioArtwork.lake.url)
    let fixture = EditorAccessibilityFixture(
      PreviewProbe(path: url.path), width: 360, height: 180)
    defer { fixture.tearDown() }
    try await fixture.wait { fixture.element(identifier: "preview-loaded") != nil }
    try fixture.press(identifier: "preview-clear")
    try await fixture.wait { fixture.element(identifier: "preview-empty") != nil }
    XCTAssertNil(fixture.element(identifier: "preview-loaded"))
  }

  private struct PreviewProbe: View {
    @State var path: String?

    var body: some View {
      VStack {
        SocialPreviewImageLoader(path: path, revision: .distantPast) { image in
          Text(verbatim: image == nil ? "Empty" : "Loaded")
            .accessibilityIdentifier(image == nil ? "preview-empty" : "preview-loaded")
        }
        Button("Clear") { path = nil }.accessibilityIdentifier("preview-clear")
      }
    }
  }
}
