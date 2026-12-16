import Combine
import XCTest
import os

@testable import PublishingWorkbenchCore

@MainActor
final class WorkbenchPersistenceTests: XCTestCase {
  func testLargePreloadedSiteKeepsUnchangedStorageAndDoesNotScheduleLegacyCounts() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    var snapshot = makeSnapshot()
    let profileID = snapshot.activeProfileID
    snapshot.softwareGuideSeedVersion = ArticleDraft.currentSoftwareGuideSeedVersion
    snapshot.drafts = (0..<5_000).map {
      ArticleDraft(siteProfileID: profileID, title: "Article \($0)", bodyMarkdown: "Text \($0)")
    }
    let last = try XCTUnwrap(snapshot.drafts.last)
    let persistence = WorkbenchPersistence(fileURL: url)
    let journal = DraftRecoveryJournal(fileURL: persistence.draftRecoveryJournalURL)
    let missing = ArticleDraft(siteProfileID: profileID, title: "Missing")
    try journal.save([
      DraftRecoveryRecord(draft: last, recoveredBodyMarkdown: last.bodyMarkdown),
      DraftRecoveryRecord(draft: missing, recoveredBodyMarkdown: "Keep this edit"),
    ])
    let store = WorkbenchStore(
      persistence: persistence,
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      freshWorkspaceSeedPolicy: .softwareGuides, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertNil(store.draftWordCountBackfillTask)
    XCTAssertEqual(store.pendingDraftRecoveries.map(\.draftID), [missing.id])
    XCTAssertEqual(store.draft(for: last.id)?.bodyMarkdown, last.bodyMarkdown)
    XCTAssertTrue(store.drafts.allSatisfy(\.wordCountNeedsRefresh))
    // Both array lifetimes overlap. No scope or binding migration needed a copy.
    snapshot.drafts.withUnsafeBufferPointer { original in
      store.drafts.withUnsafeBufferPointer { loaded in
        XCTAssertEqual(original.baseAddress, loaded.baseAddress)
      }
    }
    await store.waitForPendingSave()
  }

  func testStartupBackfillsOnlyNewOrUpdatedGuideBodiesDuringMigration() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let profile = SiteProfile.defaultProfile
    var guides = ArticleDraft.samples(profile: profile)
    guides[0].softwareGuideTemplateVersion = 1
    guides[0].bodyMarkdown = "Old guide"
    let untouched = guides[1]
    let ordinary = ArticleDraft(siteProfileID: profile.id, title: "Article", bodyMarkdown: "Old")
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [ordinary, guides[0], untouched],
      softwareGuideSeedVersion: 0, releaseRecords: [])
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      freshWorkspaceSeedPolicy: .softwareGuides, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    await store.waitForPendingSave()
    let dirty = store.drafts.filter(\.wordCountNeedsRefresh)
    XCTAssertEqual(Set(dirty.map(\.id)), [ordinary.id, untouched.id])
    let refreshed = try XCTUnwrap(store.draft(for: guides[0].id))
    XCTAssertNotEqual(refreshed.bodyMarkdown, "Old guide")
    XCTAssertGreaterThan(refreshed.wordCount, 0)
    XCTAssertGreaterThan(store.drafts.count, snapshot.drafts.count)
  }

  func testStartupMigratesMissingScopeWithoutChangingGeneralOrRepositoryOwnership() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let profile = SiteProfile.defaultProfile
    var original = ArticleDraft.empty(profile: profile)
    original.repositoryPath = "content/legacy.md"
    original.repositorySHA = "saved-revision"
    var fields = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
    fields.removeValue(forKey: "scopeStorage")
    let legacy = try JSONDecoder().decode(
      ArticleDraft.self, from: JSONSerialization.data(withJSONObject: fields))
    var general = ArticleDraft.emptyGeneralDraft(editingProfile: profile)
    general.repositorySHA = "orphan"
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [legacy, general],
      releaseRecords: [])
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    original.normalizeRepositoryBinding(for: profile)
    XCTAssertEqual(store.draft(for: original.id), original)
    let local = try XCTUnwrap(store.draft(for: general.id))
    XCTAssertTrue(local.isGeneralDraft)
    XCTAssertNil(local.repositorySHA)
    XCTAssertEqual(snapshot.drafts[1].repositorySHA, "orphan")
  }

  func testLegacyStarterProgressDoesNotDiscardExistingSiteOrDrafts() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let snapshot = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self, from: JSONEncoder.workbench.encode(makeSnapshot()))
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder.workbench.encode(snapshot)) as? [String: Any])
    object["siteStarterProgress"] =
      [
        "profileID": snapshot.activeProfileID.uuidString,
        "initialDraftID": try XCTUnwrap(snapshot.drafts.first).id.uuidString,
        "repositoryRootPath": "/legacy/site",
        "templateID": "zola-blog",
        "createdFilePaths": ["content/welcome.md"],
        "initializedGit": true,
        "originConfigured": true,
        "firstPushStage": "committed",
        "localCommitSHA": String(repeating: "a", count: 40),
      ] as [String: Any]
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: object).write(to: url)

    let restored = try XCTUnwrap(WorkbenchPersistence(fileURL: url).load())
    XCTAssertEqual(restored.profiles, snapshot.profiles)
    XCTAssertEqual(restored.activeProfileID, snapshot.activeProfileID)
    XCTAssertEqual(restored.drafts, snapshot.drafts)
    XCTAssertEqual(restored.releaseRecords, snapshot.releaseRecords)
    let reencoded = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder.workbench.encode(restored)) as? [String: Any])
    XCTAssertNil(reencoded["siteStarterProgress"])
  }

  func testPreloadedSnapshotAvoidsReadingCorruptPersistenceOnMainActor() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data("{ corrupt persistence".utf8).write(to: url)
    var snapshot = makeSnapshot()
    snapshot.drafts[0].title = "后台预加载的工作台"

    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url),
      initialSnapshotSource: .preloaded(
        WorkbenchSnapshotLoadResult(snapshot: snapshot)
      ), keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )

    XCTAssertEqual(store.selectedDraft?.title, "后台预加载的工作台")
    XCTAssertFalse(store.isPersistenceRecoveryWriteProtected)
    XCTAssertNil(store.persistenceRecoveryMessage)
    XCTAssertEqual(try Data(contentsOf: url), Data("{ corrupt persistence".utf8))
  }

  func testDuplicateCachedSnapshotsKeepNewestValueWithoutCrashingStoreLoad() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft.empty(profile: profile)
    let releaseRecordID = UUID()
    let olderDeployment = DeploymentStatusSnapshot(
      profileID: profile.id,
      releaseRecordID: releaseRecordID,
      provider: .custom,
      level: .running,
      title: "Older",
      message: "Older status",
      siteURLText: nil,
      checkedAt: Date(timeIntervalSince1970: 1),
      signals: []
    )
    let newerDeployment = DeploymentStatusSnapshot(
      profileID: profile.id,
      releaseRecordID: releaseRecordID,
      provider: .custom,
      level: .success,
      title: "Newer",
      message: "Newer status",
      siteURLText: nil,
      checkedAt: Date(timeIntervalSince1970: 2),
      signals: []
    )
    let olderSEO = SEOSocialPreviewSnapshot(
      draftID: draft.id,
      signature: "older",
      markdownPath: "content/older.md",
      canonicalURLText: "https://example.com/older",
      titleCharacterCount: 5,
      descriptionCharacterCount: 5,
      imagePath: nil,
      cards: [],
      findings: [],
      generatedAt: Date(timeIntervalSince1970: 1)
    )
    let newerSEO = SEOSocialPreviewSnapshot(
      draftID: draft.id,
      signature: "newer",
      markdownPath: "content/newer.md",
      canonicalURLText: "https://example.com/newer",
      titleCharacterCount: 5,
      descriptionCharacterCount: 5,
      imagePath: nil,
      cards: [],
      findings: [],
      generatedAt: Date(timeIntervalSince1970: 2)
    )
    let persistence = WorkbenchPersistence(fileURL: url)
    _ = try persistence.save(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [draft],
        releaseRecords: [],
        seoSocialPreviewSnapshots: [olderSEO, newerSEO],
        deploymentStatusSnapshots: [olderDeployment, newerDeployment]
      )
    )

    let store = WorkbenchStore(
      persistence: persistence, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())

    XCTAssertEqual(store.deploymentStatusSnapshots[releaseRecordID]?.title, "Newer")
    XCTAssertEqual(store.seoSocialPreviewSnapshots[draft.id]?.signature, "newer")
  }

  func testSnapshotKeepsAIConversationsForLiveAndRecycledDraftsButDropsOrphans() throws {
    let profile = SiteProfile.defaultProfile
    let liveDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Live",
      slug: "live"
    )
    let recycledDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Recycled",
      slug: "recycled"
    )
    let liveConversation = AIConversation(draftID: liveDraft.id, title: "Live")
    let recycledConversation = AIConversation(draftID: recycledDraft.id, title: "Recycled")
    let orphanConversation = AIConversation(draftID: UUID(), title: "Orphan")
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [liveDraft],
      recycledDrafts: [RecycledDraft(draft: recycledDraft)],
      releaseRecords: [],
      aiConversations: [liveConversation, recycledConversation, orphanConversation],
      activeAIConversationIDsByDraftID: [
        liveDraft.id: liveConversation.id,
        recycledDraft.id: recycledConversation.id,
        try XCTUnwrap(orphanConversation.draftID): orphanConversation.id,
      ]
    )

    XCTAssertEqual(
      Set(snapshot.aiConversations.map(\.id)),
      Set([liveConversation.id, recycledConversation.id])
    )
    XCTAssertEqual(
      snapshot.activeAIConversationIDsByDraftID,
      [
        liveDraft.id: liveConversation.id,
        recycledDraft.id: recycledConversation.id,
      ]
    )

    var encodedObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder.workbench.encode(snapshot)) as? [String: Any]
    )
    encodedObject["aiConversations"] = try JSONSerialization.jsonObject(
      with: JSONEncoder.workbench.encode([
        liveConversation,
        recycledConversation,
        orphanConversation,
      ])
    )
    encodedObject["activeAIConversationIDsByDraftID"] = try JSONSerialization.jsonObject(
      with: JSONEncoder.workbench.encode([
        liveDraft.id: liveConversation.id,
        recycledDraft.id: recycledConversation.id,
        try XCTUnwrap(orphanConversation.draftID): orphanConversation.id,
      ])
    )

    let decoded = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self,
      from: JSONSerialization.data(withJSONObject: encodedObject)
    )

    XCTAssertEqual(
      Set(decoded.aiConversations.map(\.id)),
      Set([liveConversation.id, recycledConversation.id])
    )
    XCTAssertEqual(
      decoded.activeAIConversationIDsByDraftID,
      [
        liveDraft.id: liveConversation.id,
        recycledDraft.id: recycledConversation.id,
      ]
    )
  }

  func testSoftwareGuideSeedPolicyCreatesSafeGuidesForFreshWorkspace() async {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)

    let store = WorkbenchStore(
      persistence: persistence,
      freshWorkspaceSeedPolicy: .softwareGuides, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )

    XCTAssertEqual(
      store.drafts.map(\.slug),
      [
        "personal-site-publisher-getting-started",
        "personal-site-publisher-writing-preview",
        "personal-site-publisher-ai-assistant",
        "personal-site-publisher-knowledge-library",
        "personal-site-publisher-safe-publishing",
        "personal-site-publisher-maintenance",
      ]
    )
    XCTAssertEqual(store.selectedDraft?.id, store.drafts.first?.id)
    XCTAssertEqual(store.draftListContentScope, .general)
    XCTAssertTrue(store.drafts.allSatisfy(\.isGeneralDraft))
    XCTAssertTrue(store.drafts.allSatisfy(\.draft))
    XCTAssertTrue(store.drafts.allSatisfy { $0.status == .draft })
    XCTAssertTrue(store.drafts.allSatisfy { $0.repositoryPath == nil && $0.repositorySHA == nil })
    XCTAssertTrue(
      store.drafts.allSatisfy {
        $0.softwareGuideTemplateVersion == ArticleDraft.currentSoftwareGuideSeedVersion
      }
    )
    XCTAssertEqual(Set(store.drafts.map(\.slug)).count, store.drafts.count)
    XCTAssertEqual(Set(store.drafts.compactMap(\.softwareGuideID)).count, store.drafts.count)

    let initialIDs = store.drafts.map(\.id)
    await store.waitForPendingSave()
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

    let reloaded = WorkbenchStore(
      persistence: persistence,
      freshWorkspaceSeedPolicy: .softwareGuides, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    XCTAssertEqual(reloaded.drafts.map(\.id), initialIDs)
  }

  func testSoftwareGuidesFollowPreferredChineseAndEnglishLanguage() {
    var profile = SiteProfile.defaultProfile
    profile.defaultAuthor = "Guide Author"
    let now = Date(timeIntervalSince1970: 1_900_000_000)
    let chinese = ArticleDraft.samples(
      profile: profile,
      preferredLanguage: "zh-Hans",
      now: now
    )
    let english = ArticleDraft.samples(
      profile: profile,
      preferredLanguage: "en-US",
      now: now
    )

    XCTAssertEqual(chinese.map(\.slug), english.map(\.slug))
    XCTAssertEqual(chinese.map(\.softwareGuideID), english.map(\.softwareGuideID))
    XCTAssertEqual(chinese.first?.title, "开始使用：认识发布工作台")
    XCTAssertEqual(english.first?.title, "Getting Started: Meet Your Publishing Workbench")
    XCTAssertTrue(chinese[2].bodyMarkdown.contains("独立免费版中直接开放"))
    XCTAssertTrue(
      english[2].bodyMarkdown.contains("available directly in the free standalone edition"))
    XCTAssertTrue(chinese[3].bodyMarkdown.contains("网页地址"))
    XCTAssertTrue(english[3].bodyMarkdown.contains("webpage URL"))
    XCTAssertTrue(chinese[4].bodyMarkdown.contains("保存到本地"))
    XCTAssertTrue(english[4].bodyMarkdown.contains("Save Locally"))
    XCTAssertTrue(
      (chinese + english).allSatisfy { !$0.summary.isEmpty && !$0.bodyMarkdown.isEmpty })
    XCTAssertTrue((chinese + english).allSatisfy { $0.authors == [profile.defaultAuthor] })
    XCTAssertTrue((chinese + english).allSatisfy(\.isGeneralDraft))
    XCTAssertTrue(
      (chinese + english).allSatisfy {
        !$0.bodyMarkdown.contains("Site Starter") && !$0.bodyMarkdown.contains("建站")
      })
  }

  func testSoftwareGuidesDoNotInventAuthorsForUnconfiguredProfiles() {
    let profile = SiteProfile.defaultProfile
    XCTAssertTrue(profile.defaultAuthor.isEmpty)
    for language in ["zh-Hans", "en-US"] {
      let guides = ArticleDraft.samples(profile: profile, preferredLanguage: language)
      XCTAssertFalse(guides.isEmpty)
      XCTAssertTrue(guides.allSatisfy { $0.authors.isEmpty })
    }
  }

  func testRetiredBrowserGuideRefreshesOnlyManagedContent() throws {
    let profile = SiteProfile.defaultProfile
    let template = try XCTUnwrap(
      ArticleDraft.samples(profile: profile, preferredLanguage: "zh-Hans")
        .first { $0.softwareGuideID == "knowledge-library" }
    )
    var managed = template
    managed.softwareGuideTemplateVersion = 4
    managed.bodyMarkdown = "# 旧版资料库指南\n\n安装浏览器扩展并连接本机令牌。"

    let refreshed = ArticleDraft.synchronizeSoftwareGuides(
      in: [managed], profile: profile, previousSeedVersion: 4, preferredLanguage: "zh-Hans"
    )
    XCTAssertEqual(refreshed.addedGuideCount, 0)
    XCTAssertEqual(refreshed.refreshedGuideCount, 1)
    XCTAssertEqual(refreshed.drafts.first?.id, managed.id)
    XCTAssertEqual(refreshed.drafts.first?.bodyMarkdown, template.bodyMarkdown)

    var customized = managed
    customized.softwareGuideTemplateVersion = 0
    customized.bodyMarkdown = "# 我的网页资料工作流\n\n保留个人笔记。"
    let preserved = ArticleDraft.synchronizeSoftwareGuides(
      in: [customized], profile: profile, previousSeedVersion: 4, preferredLanguage: "zh-Hans"
    )
    XCTAssertEqual(preserved.addedGuideCount, 0)
    XCTAssertEqual(preserved.refreshedGuideCount, 0)
    XCTAssertEqual(preserved.drafts.first?.bodyMarkdown, customized.bodyMarkdown)
  }

  func testSoftwareGuideVersionUpgradeRefreshesManagedGuidesAndAddsOnlyNewGuide() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let profile = SiteProfile.defaultProfile
    var legacyGuides = ArticleDraft.samples(
      profile: profile,
      preferredLanguage: "zh-Hans"
    ).filter { $0.softwareGuideID != "ai-assistant" }
    let legacyIDs = legacyGuides.map(\.id)
    for index in legacyGuides.indices {
      legacyGuides[index].assignToSite(profile.id)
      legacyGuides[index].title = "旧版指南"
      legacyGuides[index].bodyMarkdown = "# 旧版指南\n"
      legacyGuides[index].softwareGuideTemplateVersion = 1
    }
    _ = try persistence.save(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: legacyGuides,
        softwareGuideSeedVersion: 1,
        releaseRecords: []
      )
    )

    let store = WorkbenchStore(
      persistence: persistence,
      freshWorkspaceSeedPolicy: .softwareGuides, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )

    XCTAssertEqual(Set(store.drafts.compactMap(\.softwareGuideID)).count, 6)
    XCTAssertEqual(
      store.drafts.compactMap(\.softwareGuideID),
      [
        "getting-started",
        "writing-preview",
        "ai-assistant",
        "knowledge-library",
        "safe-publishing",
        "maintenance-recovery",
      ]
    )
    XCTAssertTrue(legacyIDs.allSatisfy { legacyID in store.drafts.contains { $0.id == legacyID } })
    XCTAssertTrue(store.drafts.contains { $0.softwareGuideID == "ai-assistant" })
    XCTAssertTrue(store.drafts.allSatisfy(\.isGeneralDraft))
    XCTAssertNotEqual(
      try XCTUnwrap(
        store.drafts.first { $0.softwareGuideID == "getting-started" }
      ).bodyMarkdown,
      "# 旧版指南\n"
    )
    XCTAssertTrue(
      store.drafts.allSatisfy {
        $0.softwareGuideTemplateVersion == ArticleDraft.currentSoftwareGuideSeedVersion
      }
    )
    await store.waitForPendingSave()
  }

  func testSoftwareGuideVersionUpgradePreservesCustomizedAndRemovedGuides() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let profile = SiteProfile.defaultProfile
    var customizedGuide = ArticleDraft.samples(
      profile: profile,
      preferredLanguage: "zh-Hans"
    )[0]
    customizedGuide.bodyMarkdown = "# 我的发布手册\n"
    customizedGuide.softwareGuideTemplateVersion = 0
    _ = try persistence.save(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [customizedGuide],
        softwareGuideSeedVersion: 1,
        releaseRecords: []
      )
    )

    let store = WorkbenchStore(
      persistence: persistence,
      freshWorkspaceSeedPolicy: .softwareGuides, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let guideIDs = Set(store.drafts.compactMap(\.softwareGuideID))

    XCTAssertEqual(guideIDs, Set(["getting-started", "ai-assistant"]))
    XCTAssertFalse(guideIDs.contains("writing-preview"))
    XCTAssertEqual(
      store.drafts.first { $0.softwareGuideID == "getting-started" }?.bodyMarkdown,
      "# 我的发布手册\n"
    )
    XCTAssertEqual(
      store.drafts.first { $0.softwareGuideID == "getting-started" }?
        .softwareGuideTemplateVersion,
      0
    )
  }

  func testSoftwareGuideSeedPolicyInstallsGuidesOnceForExistingEmptySnapshot() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let profile = SiteProfile.defaultProfile
    _ = try persistence.save(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [],
        releaseRecords: []
      )
    )

    let store = WorkbenchStore(
      persistence: persistence,
      freshWorkspaceSeedPolicy: .softwareGuides, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )

    XCTAssertEqual(Set(store.drafts.compactMap(\.softwareGuideID)).count, 6)
    XCTAssertEqual(store.selectedDraft?.softwareGuideID, "getting-started")
    XCTAssertEqual(store.draftListContentScope, .general)
    XCTAssertTrue(store.drafts.allSatisfy(\.isGeneralDraft))
    XCTAssertEqual(
      store.softwareGuideSeedVersion,
      ArticleDraft.currentSoftwareGuideSeedVersion
    )
    await store.waitForPendingSave()

    _ = try persistence.save(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [],
        softwareGuideSeedVersion: ArticleDraft.currentSoftwareGuideSeedVersion,
        releaseRecords: []
      )
    )

    let reopenedAfterUserRemoval = WorkbenchStore(
      persistence: persistence,
      freshWorkspaceSeedPolicy: .softwareGuides, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    XCTAssertEqual(reopenedAfterUserRemoval.drafts.count, 1)
    XCTAssertEqual(reopenedAfterUserRemoval.selectedDraft?.title, "未命名文章")
    XCTAssertFalse(reopenedAfterUserRemoval.drafts.contains { $0.softwareGuideID != nil })
  }

  func testInstallingSoftwareGuidesIsIdempotentAndPreservesExistingDraft() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let originalDraftID = store.drafts[0].id

    XCTAssertEqual(store.installSoftwareGuides(), 6)
    await store.waitForPendingSave()

    XCTAssertEqual(store.drafts.count, 7)
    XCTAssertTrue(store.drafts.contains { $0.id == originalDraftID })
    XCTAssertEqual(store.selectedDraft?.softwareGuideID, "getting-started")
    XCTAssertEqual(store.selectedSection, .writing)
    XCTAssertEqual(store.draftListContentScope, .general)
    XCTAssertTrue(
      store.drafts.filter { $0.softwareGuideID != nil }.allSatisfy(\.isGeneralDraft)
    )
    XCTAssertEqual(
      store.softwareGuideSeedVersion,
      ArticleDraft.currentSoftwareGuideSeedVersion
    )

    XCTAssertEqual(store.installSoftwareGuides(), 0)
    XCTAssertEqual(store.drafts.count, 7)
    XCTAssertEqual(Set(store.drafts.map(\.slug)).count, store.drafts.count)

    var customizedGuide = try XCTUnwrap(
      store.drafts.first { $0.softwareGuideID == "getting-started" }
    )
    customizedGuide.bodyMarkdown = "# My customized guide\n"
    store.updateDraft(customizedGuide)
    XCTAssertEqual(
      store.drafts.first { $0.id == customizedGuide.id }?.softwareGuideTemplateVersion,
      0
    )
    XCTAssertEqual(store.installSoftwareGuides(), 0)
    XCTAssertEqual(
      store.drafts.first { $0.id == customizedGuide.id }?.bodyMarkdown,
      "# My customized guide\n"
    )
    await store.waitForPendingSave()

    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.drafts.count, 7)
    XCTAssertEqual(Set(reloaded.drafts.compactMap(\.softwareGuideID)).count, 6)
  }

  func testInstallingSoftwareGuidesResolvesUserSlugCollisionWithoutMisidentification() async throws
  {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    var userDraft = store.drafts[0]
    userDraft.title = "User-owned article"
    userDraft.slug = "personal-site-publisher-getting-started"
    store.updateDraft(userDraft)

    XCTAssertEqual(store.installSoftwareGuides(), 6)
    await store.waitForPendingSave()

    let preservedUserDraft = try XCTUnwrap(store.drafts.first(where: { $0.id == userDraft.id }))
    XCTAssertNil(preservedUserDraft.softwareGuideID)
    XCTAssertEqual(preservedUserDraft.slug, "personal-site-publisher-getting-started")
    let installedGuide = try XCTUnwrap(
      store.drafts.first(where: { $0.softwareGuideID == "getting-started" })
    )
    XCTAssertEqual(installedGuide.slug, "personal-site-publisher-getting-started-2")
    XCTAssertEqual(store.selectedDraft?.id, installedGuide.id)
    XCTAssertEqual(store.installSoftwareGuides(), 0)
  }

  func testInstallingSoftwareGuidesCompletesPartialGuideSet() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let profile = SiteProfile.defaultProfile
    let existingGuide = try XCTUnwrap(ArticleDraft.samples(profile: profile).first)
    _ = try persistence.save(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [ArticleDraft.empty(profile: profile), existingGuide],
        releaseRecords: []
      )
    )
    let store = WorkbenchStore(
      persistence: persistence, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())

    XCTAssertEqual(store.installSoftwareGuides(), 5)
    await store.waitForPendingSave()

    XCTAssertEqual(Set(store.drafts.compactMap(\.softwareGuideID)).count, 6)
    XCTAssertEqual(
      store.drafts.filter { $0.softwareGuideID == existingGuide.softwareGuideID }.count, 1)
    XCTAssertEqual(store.selectedDraft?.softwareGuideID, "getting-started")
  }

  func testReleaseHistoryIsBoundedInMemoryAndDuringSnapshotMigration() throws {
    let profile = SiteProfile.defaultProfile
    let records = (0..<(ReleaseRecord.maximumRetainedRecords + 25)).map { index in
      ReleaseRecord(
        title: "Release \(index)",
        summary: "Summary \(index)",
        siteProfileID: profile.id,
        createdAt: Date(timeIntervalSince1970: TimeInterval(index))
      )
    }
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [ArticleDraft.empty(profile: profile)],
      releaseRecords: records
    )

    XCTAssertEqual(snapshot.releaseRecords.count, ReleaseRecord.maximumRetainedRecords)
    XCTAssertEqual(snapshot.releaseRecords.first?.title, "Release 0")

    var encodedObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder.workbench.encode(snapshot)) as? [String: Any]
    )
    encodedObject["releaseRecords"] = try JSONSerialization.jsonObject(
      with: JSONEncoder.workbench.encode(records)
    )
    let migrated = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self,
      from: JSONSerialization.data(withJSONObject: encodedObject)
    )

    XCTAssertEqual(migrated.releaseRecords.count, ReleaseRecord.maximumRetainedRecords)
    XCTAssertEqual(migrated.releaseRecords.first?.title, "Release 0")

    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    store.setReleaseRecords(records)
    XCTAssertEqual(store.releaseRecords.count, ReleaseRecord.maximumRetainedRecords)
  }

  func testReleaseHistoryKeepsCallerOrderForEqualTimestamps() {
    let profile = SiteProfile.defaultProfile
    let timestamp = Date(timeIntervalSince1970: 1_900_000_000)
    let records = ["Running", "Failed", "Success"].map { title in
      ReleaseRecord(
        title: title,
        summary: title,
        siteProfileID: profile.id,
        createdAt: timestamp
      )
    }

    XCTAssertEqual(
      ReleaseRecord.limitedHistory(records).map(\.title), ["Running", "Failed", "Success"])
  }

  func testCorruptPrimaryRecoversLastKnownGoodSnapshot() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let snapshot = makeSnapshot()

    XCTAssertEqual(try persistence.save(snapshot), .saved)
    XCTAssertTrue(FileManager.default.fileExists(atPath: persistence.lastKnownGoodURL.path))
    try "{ not valid JSON".write(to: url, atomically: true, encoding: .utf8)

    let result = try persistence.loadWithRecovery()
    XCTAssertEqual(result.snapshot?.drafts.first?.id, snapshot.drafts.first?.id)
    XCTAssertEqual(result.snapshot?.drafts.first?.title, snapshot.drafts.first?.title)
    XCTAssertNotNil(result.recoveryMessage)
  }

  func testSemanticallyInvalidPrimaryRecoversLastKnownGoodSnapshot() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let snapshot = makeSnapshot()
    _ = try persistence.save(snapshot)
    var invalidSnapshot = snapshot
    invalidSnapshot.drafts.append(snapshot.drafts[0])
    try JSONEncoder.workbench.encode(invalidSnapshot).write(to: url, options: .atomic)

    let result = try persistence.loadWithRecovery()

    XCTAssertEqual(result.snapshot?.drafts.map(\.id), snapshot.drafts.map(\.id))
    XCTAssertNotNil(result.recoveryMessage)
  }

  func testSemanticallyInvalidPrimaryAndBackupAreUnrecoverable() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    var invalidSnapshot = makeSnapshot()
    invalidSnapshot.drafts.append(invalidSnapshot.drafts[0])
    let invalidData = try JSONEncoder.workbench.encode(invalidSnapshot)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try invalidData.write(to: url, options: .atomic)
    try invalidData.write(to: persistence.lastKnownGoodURL, options: .atomic)

    XCTAssertThrowsError(try persistence.loadWithRecovery()) { error in
      guard case WorkbenchPersistenceError.unrecoverableSnapshot(let primary, let backup) = error
      else {
        return XCTFail("Expected unrecoverable snapshot, got \(error)")
      }
      XCTAssertTrue(primary.contains("重复"))
      XCTAssertTrue(backup?.contains("重复") == true)
    }
  }

  func testOversizedPrimaryRecoversBackupWithoutReadingWholeFile() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let snapshot = makeSnapshot()
    _ = try persistence.save(snapshot)
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(
      atOffset: UInt64(WorkbenchFileReadLimits.maximumRecoverySnapshotByteCount) + 1
    )
    try handle.close()

    let result = try persistence.loadWithRecovery()

    XCTAssertEqual(result.snapshot?.drafts.map(\.id), snapshot.drafts.map(\.id))
    XCTAssertNotNil(result.recoveryMessage)
  }

  func testMissingPrimaryRecoversBackupWithoutInstallingSoftwareGuides() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    var snapshot = makeSnapshot()
    snapshot.drafts[0].title = "Only backup copy"
    _ = try persistence.save(snapshot)
    try FileManager.default.removeItem(at: url)

    let result = try persistence.loadWithRecovery()
    XCTAssertEqual(result.snapshot?.drafts.first?.title, "Only backup copy")
    XCTAssertNotNil(result.recoveryMessage)

    let store = WorkbenchStore(
      persistence: persistence,
      freshWorkspaceSeedPolicy: .softwareGuides, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    XCTAssertEqual(store.drafts.count, 1)
    XCTAssertEqual(store.selectedDraft?.title, "Only backup copy")
    XCTAssertNotNil(store.persistenceRecoveryMessage)
    XCTAssertFalse(store.drafts.contains { $0.softwareGuideID != nil })
  }

  func testUnrecoverableSnapshotWriteProtectsOriginalFilesUntilExplicitReset() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let primaryData = Data("{ corrupt primary".utf8)
    let backupData = Data("{ corrupt backup".utf8)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try primaryData.write(to: url, options: .atomic)
    try backupData.write(to: persistence.lastKnownGoodURL, options: .atomic)

    let store = WorkbenchStore(
      persistence: persistence, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertTrue(store.isPersistenceRecoveryWriteProtected)
    XCTAssertNotNil(store.persistenceRecoveryMessage)

    var edited = try XCTUnwrap(store.selectedDraft)
    edited.title = "Must not overwrite corrupt recovery files"
    store.updateDraft(edited)
    store.save()
    await store.waitForPendingSave()
    try await Task.sleep(nanoseconds: 900_000_000)

    XCTAssertTrue(
      store.flushPendingChanges(),
      "Recovery protection should allow quitting without overwriting data")
    XCTAssertEqual(try Data(contentsOf: url), primaryData)
    XCTAssertEqual(try Data(contentsOf: persistence.lastKnownGoodURL), backupData)
    XCTAssertTrue(store.hasUnsavedChanges)
    XCTAssertEqual(store.lastSaveStatus, "恢复保护中：原始数据尚未被覆盖")
  }

  func testExplicitResetArchivesCorruptFilesBeforeSavingBlankWorkspace() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let primaryData = Data("{ corrupt primary".utf8)
    let backupData = Data("{ corrupt backup".utf8)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try primaryData.write(to: url, options: .atomic)
    try backupData.write(to: persistence.lastKnownGoodURL, options: .atomic)

    let store = WorkbenchStore(
      persistence: persistence, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let archiveURL = try XCTUnwrap(store.resetPersistenceAfterUnrecoverableSnapshot())
    await store.waitForPendingSave()

    XCTAssertFalse(store.isPersistenceRecoveryWriteProtected)
    XCTAssertNil(store.persistenceRecoveryMessage)
    XCTAssertEqual(
      try Data(contentsOf: archiveURL.appendingPathComponent(url.lastPathComponent)),
      primaryData
    )
    XCTAssertEqual(
      try Data(
        contentsOf: archiveURL.appendingPathComponent(
          persistence.lastKnownGoodURL.lastPathComponent)),
      backupData
    )
    XCTAssertNotNil(try persistence.load())
  }

  func testInstallingChosenRecoverySnapshotArchivesCorruptFilesAndReplacesBothCopies() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let primaryData = Data("{ corrupt primary".utf8)
    let backupData = Data("{ corrupt backup".utf8)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try primaryData.write(to: url, options: .atomic)
    try backupData.write(to: persistence.lastKnownGoodURL, options: .atomic)
    var recoverySnapshot = makeSnapshot()
    recoverySnapshot.drafts[0].title = "Recovered snapshot"
    let chosenURL = url.deletingLastPathComponent().appendingPathComponent("chosen-recovery.json")
    try JSONEncoder.workbench.encode(recoverySnapshot).write(to: chosenURL, options: .atomic)

    let archiveURL = try persistence.installRecoverySnapshot(from: chosenURL)

    XCTAssertEqual(try persistence.load()?.drafts.first?.title, "Recovered snapshot")
    XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: persistence.lastKnownGoodURL))
    XCTAssertEqual(
      try Data(contentsOf: archiveURL.appendingPathComponent(url.lastPathComponent)),
      primaryData
    )
    XCTAssertEqual(
      try Data(
        contentsOf: archiveURL.appendingPathComponent(
          persistence.lastKnownGoodURL.lastPathComponent)),
      backupData
    )
  }

  func testExportingRecoveryFilesCopiesPrimaryAndBackupWithoutMutatingThem() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let primaryData = Data("{ corrupt primary".utf8)
    let backupData = Data("{ corrupt backup".utf8)
    let exportRoot = url.deletingLastPathComponent().appendingPathComponent(
      "Export", isDirectory: true)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try primaryData.write(to: url, options: .atomic)
    try backupData.write(to: persistence.lastKnownGoodURL, options: .atomic)

    let exportURL = try persistence.exportRecoveryFiles(to: exportRoot)

    XCTAssertEqual(
      try Data(contentsOf: exportURL.appendingPathComponent(url.lastPathComponent)), primaryData)
    XCTAssertEqual(
      try Data(
        contentsOf: exportURL.appendingPathComponent(persistence.lastKnownGoodURL.lastPathComponent)
      ),
      backupData
    )
    XCTAssertEqual(try Data(contentsOf: url), primaryData)
    XCTAssertEqual(try Data(contentsOf: persistence.lastKnownGoodURL), backupData)
  }

  func testLegacySnapshotWithoutFormatVersionMigratesOnLoad() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let encoded = try JSONEncoder.workbench.encode(makeSnapshot())
    var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object.removeValue(forKey: "formatVersion")
    object.removeValue(forKey: "softwareGuideSeedVersion")
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: object).write(to: url, options: .atomic)

    let loaded = try XCTUnwrap(persistence.load())
    XCTAssertEqual(loaded.formatVersion, WorkbenchSnapshot.currentFormatVersion)
    XCTAssertEqual(loaded.softwareGuideSeedVersion, 0)
  }

  func testSavingV2SnapshotArchivesRetiredFeatureDataBeforeUpgrade() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let legacyData = try makeV2SnapshotDataWithRetiredFields()
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try legacyData.write(to: url, options: .atomic)

    let loadedSnapshot = try XCTUnwrap(persistence.load())
    XCTAssertEqual(loadedSnapshot.formatVersion, WorkbenchSnapshot.currentFormatVersion)
    XCTAssertEqual(try Data(contentsOf: url), legacyData)

    XCTAssertEqual(try persistence.save(loadedSnapshot), .saved)

    let upgradedObject = try XCTUnwrap(
      try JSONSerialization.jsonObject(
        with: JSONEncoder.workbench.encode(persistence.loadPrimarySnapshot())) as? [String: Any]
    )
    XCTAssertEqual(upgradedObject["formatVersion"] as? Int, WorkbenchSnapshot.currentFormatVersion)
    XCTAssertNil(upgradedObject["contentPerformanceSnapshots"])
    XCTAssertNil(upgradedObject["externalVerificationEvidenceRecords"])

    let archiveURLs = try FileManager.default.contentsOfDirectory(
      at: persistence.retiredFeatureArchiveDirectoryURL,
      includingPropertiesForKeys: nil
    )
    XCTAssertEqual(archiveURLs.count, 1)
    let archiveObject = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: Data(contentsOf: try XCTUnwrap(archiveURLs.first)))
        as? [String: Any]
    )
    XCTAssertEqual(archiveObject["sourceFormatVersion"] as? Int, 2)
    let retiredFields = try XCTUnwrap(archiveObject["retiredFields"] as? [String: Any])
    let performanceRecords = try XCTUnwrap(
      retiredFields["contentPerformanceSnapshots"] as? [[String: Any]])
    let evidenceRecords = try XCTUnwrap(
      retiredFields["externalVerificationEvidenceRecords"] as? [[String: Any]])
    XCTAssertEqual(performanceRecords.first?["pageViews"] as? Int, 321)
    XCTAssertEqual(evidenceRecords.first?["summary"] as? String, "Redacted release evidence")
    XCTAssertEqual(evidenceRecords.first?["url"] as? String, "https://example.com/review/42")

    XCTAssertEqual(try persistence.save(loadedSnapshot), .saved)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(
        at: persistence.retiredFeatureArchiveDirectoryURL,
        includingPropertiesForKeys: nil
      ).count,
      1
    )
  }

  func testRetiredFeatureArchiveFailureDoesNotOverwriteV2Snapshot() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let legacyData = try makeV2SnapshotDataWithRetiredFields()
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try legacyData.write(to: url, options: .atomic)
    let loadedSnapshot = try XCTUnwrap(persistence.load())
    try "blocks archive directory".write(
      to: persistence.retiredFeatureArchiveDirectoryURL,
      atomically: true,
      encoding: .utf8
    )

    XCTAssertThrowsError(try persistence.save(loadedSnapshot))
    XCTAssertEqual(try Data(contentsOf: url), legacyData)
  }

  func testSnapshotRejectsFutureFormatVersion() throws {
    let encoded = try JSONEncoder.workbench.encode(makeSnapshot())
    var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object["formatVersion"] = WorkbenchSnapshot.currentFormatVersion + 1
    let futureData = try JSONSerialization.data(withJSONObject: object)

    XCTAssertThrowsError(try JSONDecoder.workbench.decode(WorkbenchSnapshot.self, from: futureData))
  }

  func testStoreKeepsDirtyStateAndShowsFailureWhenPrimaryWriteFails() async throws {
    let directoryURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacPersistenceFailure-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directoryURL) }
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    let blockingURL = directoryURL.appendingPathComponent("not-a-directory")
    try "blocking file".write(to: blockingURL, atomically: true, encoding: .utf8)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: blockingURL.appendingPathComponent("workbench.json")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())

    store.save()
    await store.waitForPendingSave()

    XCTAssertTrue(store.hasUnsavedChanges)
    XCTAssertNotNil(store.lastSaveError)
    XCTAssertTrue(store.lastSaveStatus.hasPrefix("保存失败："))
  }

  func testImmediateSaveDoesNotBlockMainActorWhileCommitIsInFlight() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let commitGate = ControlledPersistenceCommit()
    let persistenceStore = WorkbenchPersistenceStore(
      persistence: persistence,
      commitBackgroundSave: { persistence, preparedSave in
        try commitGate.commit(preparedSave, persistence: persistence)
      }
    )
    let probeReachedMainActor = DispatchSemaphore(value: 0)

    persistenceStore.saveImmediately(snapshot: makeSnapshot())
    let didStartCommit = await waitForSignal(commitGate.commitStarted)
    XCTAssertTrue(didStartCommit)

    Task { @MainActor in
      probeReachedMainActor.signal()
    }
    let didReachMainActor = await waitForSignal(probeReachedMainActor)
    XCTAssertTrue(didReachMainActor)
    XCTAssertTrue(persistenceStore.hasUnsavedChanges)
    XCTAssertEqual(persistenceStore.status, "正在后台保存…")

    commitGate.allowNextCommit()
    await persistenceStore.waitForCurrentBackgroundSave()
    XCTAssertFalse(persistenceStore.hasUnsavedChanges)
    XCTAssertFalse(commitGate.commitRanOnMainThread)
  }

  func testDraftEditsAutosaveAfterDebounceAndClearDirtyState() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    var firstEdit = try XCTUnwrap(store.selectedDraft)
    firstEdit.title = "First edit"
    store.updateDraft(firstEdit)
    var finalEdit = try XCTUnwrap(store.selectedDraft)
    finalEdit.title = "Final debounced edit"
    store.updateDraft(finalEdit)

    XCTAssertTrue(store.hasUnsavedChanges)
    await store.waitForPendingSave()

    XCTAssertFalse(store.hasUnsavedChanges)
    XCTAssertEqual(store.lastSaveStatus, "已保存")
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.selectedDraft?.title, "Final debounced edit")
  }

  func testEditDuringBackgroundSaveKeepsDirtyStateUntilLatestSnapshotIsSaved() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let preparationStarted = DispatchSemaphore(value: 0)
    let allowPreparation = DispatchSemaphore(value: 0)
    let persistenceStore = WorkbenchPersistenceStore(
      persistence: persistence,
      prepareBackgroundSave: { persistence, snapshot in
        preparationStarted.signal()
        allowPreparation.wait()
        return try persistence.prepareSave(snapshot, reclaimUnreferencedAttachments: false)
      }
    )
    var firstSnapshot = makeSnapshot()
    firstSnapshot.drafts[0].title = "First in-flight edit"
    var latestSnapshot = firstSnapshot
    latestSnapshot.drafts[0].title = "Latest edit"

    persistenceStore.scheduleAutosave { firstSnapshot }
    let didStartFirstSave = await waitForSignal(preparationStarted)
    XCTAssertTrue(didStartFirstSave)

    persistenceStore.scheduleAutosave { latestSnapshot }
    allowPreparation.signal()
    await persistenceStore.waitForCurrentBackgroundSave()

    XCTAssertTrue(persistenceStore.hasUnsavedChanges)
    XCTAssertEqual(persistenceStore.status, "有未保存修改")

    let didStartLatestSave = await waitForSignal(preparationStarted)
    XCTAssertTrue(didStartLatestSave)
    allowPreparation.signal()
    await persistenceStore.waitForCurrentBackgroundSave()

    XCTAssertFalse(persistenceStore.hasUnsavedChanges)
    XCTAssertEqual(persistenceStore.status, "已保存")
    XCTAssertEqual(try persistence.load()?.drafts.first?.title, "Latest edit")
  }

  func testBackgroundCommitDoesNotBlockMainActorOrClearNewerRevision() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let commitGate = ControlledPersistenceCommit()
    let mainActorProbe = DispatchSemaphore(value: 0)
    let probeSucceeded = DispatchSemaphore(value: 0)
    let probeFinished = DispatchSemaphore(value: 0)
    let persistenceStore = WorkbenchPersistenceStore(
      persistence: persistence,
      commitBackgroundSave: { persistence, preparedSave in
        try commitGate.commit(preparedSave, persistence: persistence)
      }
    )
    var firstSnapshot = makeSnapshot()
    firstSnapshot.drafts[0].title = "First commit in flight"
    var latestSnapshot = firstSnapshot
    latestSnapshot.drafts[0].title = "Latest snapshot wins"

    DispatchQueue.global(qos: .userInitiated).async {
      guard commitGate.firstCommitStartedForProbe.wait(timeout: .now() + 2) == .success else {
        commitGate.allowNextCommit()
        probeFinished.signal()
        return
      }
      if mainActorProbe.wait(timeout: .now() + 0.4) == .success {
        probeSucceeded.signal()
      }
      commitGate.allowNextCommit()
      probeFinished.signal()
    }

    persistenceStore.scheduleAutosave { firstSnapshot }
    let didStartFirstCommit = await waitForSignal(commitGate.commitStarted)
    XCTAssertTrue(didStartFirstCommit)

    // This edit must be accepted while the first atomic commit is deliberately
    // blocked. If commit still runs on MainActor, the probe times out first.
    persistenceStore.scheduleAutosave { latestSnapshot }
    mainActorProbe.signal()
    let didFinishProbe = await waitForSignal(probeFinished)
    XCTAssertTrue(didFinishProbe)
    XCTAssertEqual(probeSucceeded.wait(timeout: .now()), .success)
    await persistenceStore.waitForCurrentBackgroundSave()

    XCTAssertFalse(commitGate.commitRanOnMainThread)
    XCTAssertTrue(persistenceStore.hasUnsavedChanges)
    XCTAssertEqual(persistenceStore.status, "有未保存修改")

    let didStartLatestCommit = await waitForSignal(commitGate.commitStarted)
    XCTAssertTrue(didStartLatestCommit)
    commitGate.allowNextCommit()
    await persistenceStore.waitForCurrentBackgroundSave()

    XCTAssertFalse(persistenceStore.hasUnsavedChanges)
    XCTAssertEqual(persistenceStore.status, "已保存")
    XCTAssertEqual(try persistence.load()?.drafts.first?.title, "Latest snapshot wins")
  }

  func testImmediateSaveBurstPreparesOnlyActiveAndLatestSnapshots() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let observations = OSAllocatedUnfairLock(
      initialState: (titles: [String](), active: 0, maximum: 0, timedOut: false))
    let store = WorkbenchPersistenceStore(
      persistence: persistence,
      prepareBackgroundSave: { persistence, snapshot in
        let title = snapshot.drafts.first?.title ?? ""
        observations.withLock {
          $0.titles.append(title)
          $0.active += 1
          $0.maximum = max($0.maximum, $0.active)
        }
        defer { observations.withLock { $0.active -= 1 } }
        if title == "active" {
          started.signal()
          let timedOut = release.wait(timeout: .now() + 5) != .success
          observations.withLock { $0.timedOut = timedOut }
        }
        return try persistence.prepareSave(snapshot, reclaimUnreferencedAttachments: false)
      })
    var snapshot = makeSnapshot()
    snapshot.drafts[0].title = "active"
    store.saveImmediately(snapshot: snapshot)
    let didStart = await waitForSignal(started)
    XCTAssertTrue(didStart)
    for title in ["obsolete one", "obsolete two", "latest"] {
      snapshot.drafts[0].title = title
      store.saveImmediately(snapshot: snapshot)
    }

    release.signal()
    await store.waitForCurrentBackgroundSave()

    let result = observations.withLock { $0 }
    XCTAssertEqual(result.titles, ["active", "latest"])
    XCTAssertEqual(result.maximum, 1)
    XCTAssertFalse(result.timedOut)
    XCTAssertFalse(store.hasUnsavedChanges)
    XCTAssertEqual(try persistence.loadPrimarySnapshot().drafts.first?.title, "latest")
  }

  func testReplacedQueuedCheckpointReturnsSupersededBeforeActivePreparationFinishes() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let source = WorkbenchStore(
      persistence: persistence, safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let input = persistence.snapshotInput(from: source)
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let observations = OSAllocatedUnfairLock(initialState: (count: 0, timedOut: false))
    let store = WorkbenchPersistenceStore(
      persistence: persistence,
      prepareBackgroundSave: { persistence, snapshot in
        let isFirst = observations.withLock {
          $0.count += 1
          return $0.count == 1
        }
        if isFirst {
          started.signal()
          let timedOut = release.wait(timeout: .now() + 5) != .success
          observations.withLock { $0.timedOut = timedOut }
        }
        return try persistence.prepareSave(snapshot, reclaimUnreferencedAttachments: false)
      })
    store.saveImmediately(snapshot: makeSnapshot())
    let didStart = await waitForSignal(started)
    XCTAssertTrue(didStart)
    let enqueued = expectation(description: "Checkpoint entered pending slot")
    let observation = store.$status.dropFirst().filter { $0 == "正在后台保存…" }.prefix(1)
      .sink { _ in enqueued.fulfill() }
    defer { observation.cancel() }
    let checkpoint = Task { await store.checkpointInBackground(input: input) }
    await fulfillment(of: [enqueued], timeout: 2)
    var latest = makeSnapshot()
    latest.drafts[0].title = "replacement checkpoint"
    store.saveImmediately(snapshot: latest)

    let outcome = await checkpoint.value
    XCTAssertEqual(outcome, .superseded)
    XCTAssertEqual(observations.withLock { $0.count }, 1)
    XCTAssertFalse(observations.withLock { $0.timedOut })
    release.signal()
    await store.waitForCurrentBackgroundSave()
    XCTAssertEqual(
      try persistence.loadPrimarySnapshot().drafts.first?.title, "replacement checkpoint")
  }

  func testRecoveryProtectionDiscardsQueuedSnapshotBeforeItIsPrepared() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let observations = OSAllocatedUnfairLock(initialState: (count: 0, timedOut: false))
    let store = WorkbenchPersistenceStore(
      persistence: persistence,
      prepareBackgroundSave: { persistence, snapshot in
        observations.withLock { $0.count += 1 }
        started.signal()
        let timedOut = release.wait(timeout: .now() + 5) != .success
        observations.withLock { $0.timedOut = timedOut }
        return try persistence.prepareSave(snapshot, reclaimUnreferencedAttachments: false)
      })
    store.saveImmediately(snapshot: makeSnapshot())
    let didStart = await waitForSignal(started)
    XCTAssertTrue(didStart)
    store.saveImmediately(snapshot: makeSnapshot())
    store.protectWritesForUnrecoverableSnapshot(message: "fixture recovery protection")
    release.signal()
    await store.waitForCurrentBackgroundSave()

    XCTAssertEqual(observations.withLock { $0.count }, 1)
    XCTAssertFalse(observations.withLock { $0.timedOut })
    XCTAssertTrue(store.isRecoveryWriteProtected)
    XCTAssertTrue(store.hasUnsavedChanges)
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
  }

  func testSynchronousFlushDiscardsPendingSaveAndCannotBeOverwrittenByActivePreparation()
    async throws
  {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let observations = OSAllocatedUnfairLock(initialState: (count: 0, timedOut: false))
    let store = WorkbenchPersistenceStore(
      persistence: persistence,
      prepareBackgroundSave: { persistence, snapshot in
        observations.withLock { $0.count += 1 }
        started.signal()
        let timedOut = release.wait(timeout: .now() + 5) != .success
        observations.withLock { $0.timedOut = timedOut }
        return try persistence.prepareSave(snapshot, reclaimUnreferencedAttachments: false)
      })
    store.saveImmediately(snapshot: makeSnapshot())
    let didStart = await waitForSignal(started)
    XCTAssertTrue(didStart)
    store.saveImmediately(snapshot: makeSnapshot())
    var finalSnapshot = makeSnapshot()
    finalSnapshot.drafts[0].title = "final exit checkpoint"

    XCTAssertTrue(store.flush(snapshot: finalSnapshot))
    release.signal()
    await store.waitForCurrentBackgroundSave()

    XCTAssertEqual(observations.withLock { $0.count }, 1)
    XCTAssertFalse(observations.withLock { $0.timedOut })
    XCTAssertFalse(store.hasUnsavedChanges)
    XCTAssertNil(store.lastSaveError)
    XCTAssertEqual(
      try persistence.loadPrimarySnapshot().drafts.first?.title, "final exit checkpoint")
  }

  func testContinuousEditsPreserveTheFirstDeadlineAndRunOnlyTheLatestSave() async {
    let timer = WorkbenchSaveDebouncer(idle: .milliseconds(250), maximumWait: .seconds(1))
    let first = ContinuousClock.Instant.now.advanced(by: .seconds(-2))
    var writes: [Int] = []
    for step in 0...12 {
      timer.schedule(at: first.advanced(by: .milliseconds(step * 100))) {
        writes.append(step)
      }
      XCTAssertEqual(
        timer.deadline, first.advanced(by: .milliseconds(min(1_000, step * 100 + 250))))
    }
    await timer.wait()
    XCTAssertEqual(writes, [12])
    XCTAssertNil(timer.deadline)
  }

  func testSaveTimerCoalescesDuringIOAndCancellationResetsTheDeadline() async {
    let timer = WorkbenchSaveDebouncer(idle: .milliseconds(750), maximumWait: .seconds(5))
    let start = ContinuousClock.Instant.now.advanced(by: .seconds(-10))
    var writes: [String] = []
    timer.schedule { writes.append("cancelled") }
    timer.cancel()
    XCTAssertNil(timer.deadline)
    timer.schedule(at: start) {
      writes.append("first")
      timer.schedule(at: start) { writes.append("replaced") }
      await Task.yield()
      timer.schedule(at: start.advanced(by: .seconds(1))) { writes.append("latest") }
      XCTAssertEqual(timer.deadline, start.advanced(by: .milliseconds(1_750)))
    }
    await timer.wait()
    XCTAssertEqual(writes, ["first", "latest"])
  }

  func testExplicitSaveCancelsDebouncedSnapshotWithoutRebuildingIt() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let store = WorkbenchPersistenceStore(persistence: persistence)
    var snapshot = makeSnapshot()
    snapshot.drafts[0].title = "Explicit save"
    store.scheduleAutosave(snapshot: {
      XCTFail("Cancelled autosave should not create a snapshot")
      return nil
    })
    XCTAssertTrue(store.flush(snapshot: snapshot))
    await store.waitForPendingSave()
    XCTAssertEqual(try persistence.loadPrimarySnapshot().drafts.first?.title, "Explicit save")
  }

  func testAutosaveNormalizesFrozenInputOffMainActor() async throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: url)
    let sourceStore = WorkbenchStore(
      persistence: persistence,
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let frozenInput = persistence.snapshotInput(from: sourceStore)
    let preparationProbe = PersistencePreparationProbe()
    let persistenceStore = WorkbenchPersistenceStore(
      persistence: persistence,
      prepareBackgroundSave: { persistence, snapshot in
        preparationProbe.record()
        return try persistence.prepareSave(snapshot, reclaimUnreferencedAttachments: false)
      }
    )

    persistenceStore.scheduleAutosave(input: { frozenInput })
    await persistenceStore.waitForPendingSave()

    XCTAssertTrue(preparationProbe.didRun)
    XCTAssertFalse(preparationProbe.ranOnMainThread)
    XCTAssertFalse(persistenceStore.hasUnsavedChanges)
  }

  func testFlushPendingChangesWritesImmediatelyBeforeExit() throws {
    let url = temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    var edited = try XCTUnwrap(store.selectedDraft)
    edited.bodyMarkdown = "# Flush before exit"
    store.updateDraft(edited)

    XCTAssertTrue(store.hasUnsavedChanges)
    XCTAssertTrue(store.flushPendingChanges())
    XCTAssertFalse(store.hasUnsavedChanges)
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.selectedDraft?.bodyMarkdown, "# Flush before exit")
  }

  private func makeSnapshot() -> WorkbenchSnapshot {
    let profile = SiteProfile.defaultProfile
    return WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [ArticleDraft.empty(profile: profile)],
      releaseRecords: []
    )
  }

  private func temporaryPersistenceURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacPersistenceTests-\(UUID().uuidString)", isDirectory: true
      )
      .appendingPathComponent("workbench.json")
  }

  private func makeV2SnapshotDataWithRetiredFields() throws -> Data {
    let encoded = try JSONEncoder.workbench.encode(makeSnapshot())
    var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object["formatVersion"] = 2
    object["contentPerformanceSnapshots"] = [
      [
        "draftID": "11111111-1111-1111-1111-111111111111",
        "pageViews": 321,
        "visitors": 123,
      ]
    ]
    object["externalVerificationEvidenceRecords"] = [
      [
        "summary": "Redacted release evidence",
        "url": "https://example.com/review/42",
      ]
    ]
    return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  }

  private func waitForSignal(_ semaphore: DispatchSemaphore) async -> Bool {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(returning: semaphore.wait(timeout: .now() + 2) == .success)
      }
    }
  }
}

private final class ControlledPersistenceCommit: Sendable {
  private struct State: Sendable {
    var commitCount = 0
    var didRunOnMainThread = false
  }

  let commitStarted = DispatchSemaphore(value: 0)
  let firstCommitStartedForProbe = DispatchSemaphore(value: 0)

  private let allowCommit = DispatchSemaphore(value: 0)
  private let state = OSAllocatedUnfairLock(initialState: State())

  var commitRanOnMainThread: Bool {
    state.withLock { $0.didRunOnMainThread }
  }

  func allowNextCommit() {
    allowCommit.signal()
  }

  func commit(
    _ preparedSave: WorkbenchPreparedPersistenceSave,
    persistence: WorkbenchPersistence
  ) throws -> WorkbenchPersistenceSaveResult {
    let isFirstCommit = state.withLock { current -> Bool in
      current.commitCount += 1
      current.didRunOnMainThread = current.didRunOnMainThread || Thread.isMainThread
      return current.commitCount == 1
    }

    commitStarted.signal()
    if isFirstCommit {
      firstCommitStartedForProbe.signal()
    }
    _ = allowCommit.wait(timeout: .now() + 3)
    return try persistence.commit(preparedSave)
  }
}

private final class PersistencePreparationProbe: Sendable {
  private struct State: Sendable {
    var didRun = false
    var ranOnMainThread = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var didRun: Bool {
    state.withLock { $0.didRun }
  }

  var ranOnMainThread: Bool {
    state.withLock { $0.ranOnMainThread }
  }

  func record() {
    state.withLock { current in
      current.didRun = true
      current.ranOnMainThread = Thread.isMainThread
    }
  }
}

@MainActor
final class WorkbenchAsyncCheckpointTests: XCTestCase {
  func testExplicitCheckpointSuspendsWhileDiskCommitRunsOffMainThread() async throws {
    let (root, persistence, input) = makeInput()
    defer { try? FileManager.default.removeItem(at: root) }
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let observations = OSAllocatedUnfairLock(initialState: (mainThread: false, timedOut: false))
    let store = WorkbenchPersistenceStore(
      persistence: persistence,
      commitBackgroundSave: { persistence, prepared in
        observations.withLock { $0.mainThread = Thread.isMainThread }
        started.signal()
        let timedOut = release.wait(timeout: .now() + 5) != .success
        observations.withLock { $0.timedOut = timedOut }
        return try persistence.commit(prepared)
      })

    let task = Task { await store.flushInBackground(input: input) }
    let didStart = await waitForSignal(started)
    XCTAssertTrue(didStart)
    XCTAssertTrue(store.hasUnsavedChanges)
    XCTAssertEqual(store.status, "正在后台保存…")
    release.signal()
    let saved = await task.value

    XCTAssertTrue(saved)
    XCTAssertFalse(observations.withLock { $0.mainThread })
    XCTAssertFalse(observations.withLock { $0.timedOut })
    XCTAssertEqual(
      try persistence.loadPrimarySnapshot(), try normalized(persistence.snapshot(from: input)))
  }

  func testEditDuringExplicitCheckpointCannotReceiveStaleSuccess() async throws {
    let (root, persistence, input) = makeInput()
    defer { try? FileManager.default.removeItem(at: root) }
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let store = WorkbenchPersistenceStore(
      persistence: persistence,
      prepareBackgroundSave: { persistence, snapshot in
        started.signal()
        _ = release.wait(timeout: .now() + 5)
        return try persistence.prepareSave(snapshot)
      })

    let task = Task { await store.flushInBackground(input: input) }
    let didStart = await waitForSignal(started)
    XCTAssertTrue(didStart)
    store.markUnsavedChanges()
    release.signal()
    let saved = await task.value

    XCTAssertFalse(saved)
    XCTAssertTrue(store.hasUnsavedChanges)
    XCTAssertFalse(FileManager.default.fileExists(atPath: persistence.fileURL.path))
    release.signal()
    let retried = await store.flushInBackground(input: input)
    XCTAssertTrue(retried)
    XCTAssertFalse(store.hasUnsavedChanges)
  }

  func testCancelledCheckpointDoesNotReportSuccessOrLoseCommittedData() async throws {
    let (root, persistence, input) = makeInput()
    defer { try? FileManager.default.removeItem(at: root) }
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let store = WorkbenchPersistenceStore(
      persistence: persistence,
      commitBackgroundSave: { persistence, prepared in
        started.signal()
        _ = release.wait(timeout: .now() + 5)
        return try persistence.commit(prepared)
      })

    let task = Task { await store.flushInBackground(input: input) }
    let didStart = await waitForSignal(started)
    XCTAssertTrue(didStart)
    task.cancel()
    release.signal()
    let saved = await task.value

    XCTAssertFalse(saved)
    XCTAssertEqual(
      try persistence.loadPrimarySnapshot(), try normalized(persistence.snapshot(from: input)))
  }

  func testFailureAndRecoveryProtectionDoNotReportSuccess() async throws {
    let (root, persistence, input) = makeInput()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchPersistenceStore(
      persistence: persistence,
      commitBackgroundSave: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
    let saved = await store.flushInBackground(input: input)
    XCTAssertFalse(saved)
    XCTAssertTrue(store.hasUnsavedChanges)
    XCTAssertNotNil(store.lastSaveError)

    store.protectWritesForUnrecoverableSnapshot(message: "Keep original evidence")
    let protected = await store.flushInBackground(input: input)
    XCTAssertFalse(protected)
    XCTAssertFalse(FileManager.default.fileExists(atPath: persistence.fileURL.path))
  }

  private func makeInput() -> (URL, WorkbenchPersistence, WorkbenchPersistenceSnapshotInput) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "async-checkpoint-\(UUID().uuidString)")
    let persistence = WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json"))
    let source = WorkbenchStore(
      persistence: persistence, safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    return (root, persistence, persistence.snapshotInput(from: source))
  }

  private func waitForSignal(_ semaphore: DispatchSemaphore) async -> Bool {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        continuation.resume(returning: semaphore.wait(timeout: .now() + 5) == .success)
      }
    }
  }

  private func normalized(_ snapshot: WorkbenchSnapshot) throws -> WorkbenchSnapshot {
    try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self, from: JSONEncoder.workbench.encode(snapshot))
  }
}
