import Foundation
import PublishingAICore
import PublishingCoreSupport

@testable import PublishingWorkbenchCore

/// Builds a fresh workbench without touching application support, Keychain, or
/// the process-wide AI consent preferences.
@MainActor
final class TestWorkbenchFixture {
  let store: WorkbenchStore

  private let persistenceURL: URL
  private let defaults: UserDefaults
  private let suiteName: String

  private init(
    store: WorkbenchStore,
    persistenceURL: URL,
    defaults: UserDefaults,
    suiteName: String
  ) {
    self.store = store
    self.persistenceURL = persistenceURL
    self.defaults = defaults
    self.suiteName = suiteName
  }

  convenience init() {
    let suiteName = "PublishingWorkbenchCoreTests.WorkbenchFixture.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchFixture-\(UUID().uuidString)", isDirectory: true)
      .appendingPathComponent("workbench.json")

    let consentStore = AIDataSharingConsentStore(defaults: defaults)
    let tokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.WorkbenchFixture.\(UUID().uuidString)",
      accountPrefix: "workbench-fixture",
      inMemory: true
    )
    let configuredStore = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: nil)),
      freshWorkspaceSeedPolicy: .blank,
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: consentStore
    )
    // The blank preloaded snapshot intentionally has no selected document;
    // create one explicitly for tests that exercise article-scoped behavior.
    configuredStore.createDraft()
    self.init(
      store: configuredStore,
      persistenceURL: persistenceURL,
      defaults: defaults,
      suiteName: suiteName
    )
  }

  static func makeAI(transport: AIChatTransport, modelName: String = "stub-model") throws
    -> TestWorkbenchFixture
  {
    let suiteName = "BrowserParityWave2AI." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName: suiteName) else {
      throw NSError(domain: "TestWorkbenchFixture", code: 1)
    }
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("BrowserParityWave2AI-\(UUID().uuidString)", isDirectory: true)
      .appendingPathComponent("workbench.json")
    var profile = SiteProfile.defaultProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .local, baseURL: "http://127.0.0.1:11434/v1", model: modelName,
      requiresAPIKey: false)
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "AI Stream Draft", slug: "ai-stream-draft",
      bodyMarkdown: "Draft paragraph for budget and streaming.")
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [draft], releaseRecords: [])
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      keychainTokenStore: KeychainTokenStore(
        service: "BrowserParityWave2AI.\(UUID().uuidString)",
        accountPrefix: "ai-wave2-test", inMemory: true),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults)
    )
    store.aiStore.grantAIDataSharingConsent(
      for: store.activeAIConnectionProfile.config, enablingRemoteAI: false)
    return TestWorkbenchFixture(
      store: store,
      persistenceURL: persistenceURL,
      defaults: defaults,
      suiteName: suiteName
    )
  }

  static func makeMediaAudit(
    repositoryRoot rootURL: URL, visibleBody: String, privateBody: String
  ) throws -> (fixture: TestWorkbenchFixture, visibleDraftID: UUID, secretDraftID: UUID) {
    let suiteName = "BrowserParityWave2Media." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName: suiteName) else {
      throw NSError(domain: "TestWorkbenchFixture", code: 2)
    }
    var profile = SiteProfile(
      name: "Audit Site", localRepositoryRootPath: rootURL.path,
      assetRoot: "static", markdownPathPattern: "content/posts/{slug}.md")
    profile.automaticallyImportsNewRepositoryArticles = false
    let visibleDraft = ArticleDraft(
      siteProfileID: profile.id, title: "Visible Article", slug: "visible",
      bodyMarkdown: visibleBody, repositoryPath: "content/posts/visible.md")
    let secretDraft = ArticleDraft(
      siteProfileID: profile.id, title: "Private Article", slug: "secret",
      visibility: .private, bodyMarkdown: privateBody, repositoryPath: "content/posts/secret.md")
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id,
      drafts: [visibleDraft, secretDraft], releaseRecords: [])
    let persistenceURL = rootURL.appendingPathComponent("app-data/workbench.json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      keychainTokenStore: KeychainTokenStore(
        service: "BrowserParityWave2Media.\(UUID().uuidString)",
        accountPrefix: "media-audit-test", inMemory: true),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults))
    let fixture = TestWorkbenchFixture(
      store: store,
      persistenceURL: persistenceURL,
      defaults: defaults,
      suiteName: suiteName
    )
    return (fixture, visibleDraft.id, secretDraft.id)
  }

  func addReleaseRecord(_ record: ReleaseRecord) {
    store.publishingStore.prependReleaseRecord(record)
  }

  func setPreparingSafeTermination(_ value: Bool) {
    store.isPreparingSafeTermination = value
  }

  deinit {
    UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    try? FileManager.default.removeItem(at: persistenceURL.deletingLastPathComponent())
  }
}
