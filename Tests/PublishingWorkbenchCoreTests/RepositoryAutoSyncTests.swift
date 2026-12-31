import Combine
import Foundation
import PublishingDomainContracts
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class RepositoryAutoSyncTests: XCTestCase {
  func testLegacySnapshotDecodesWithDefaultAutoSyncSettings() throws {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(siteProfileID: profile.id, title: "Legacy", slug: "legacy")
    let encoded = try JSONEncoder.workbench.encode(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [draft],
        releaseRecords: [],
        repositoryAutoSyncSettings: RepositoryAutoSyncSettings(isEnabled: true, intervalMinutes: 30)
      )
    )
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object["formatVersion"] = 12
    object.removeValue(forKey: "repositoryAutoSyncSettings")
    object.removeValue(forKey: "repositoryAutoSyncSettingsByProfileID")
    object.removeValue(forKey: "repositoryAutoSyncStateByProfileID")
    let json = try JSONSerialization.data(withJSONObject: object)

    let snapshot = try JSONDecoder.workbench.decode(WorkbenchSnapshot.self, from: json)

    XCTAssertFalse(snapshot.repositoryAutoSyncSettings.isEnabled)
    XCTAssertEqual(snapshot.repositoryAutoSyncSettings.normalizedIntervalMinutes, 15)
    XCTAssertTrue(snapshot.repositoryAutoSyncSettings.fetchBeforeScan)
    XCTAssertFalse(snapshot.repositoryAutoSyncSettings.autoImportRemoteArticles)
    XCTAssertEqual(snapshot.repositoryAutoSyncState.status, .idle)
    XCTAssertTrue(snapshot.repositoryAutoSyncState.remoteChangedPaths.isEmpty)
  }

  func testLegacyAutomationSnapshotMigratesOnlyToActiveProfile() throws {
    let active = SiteProfile.defaultProfile
    let secondary = SiteProfile(id: UUID(), name: "Secondary")
    let draft = ArticleDraft(siteProfileID: active.id, title: "Legacy", slug: "legacy")
    let legacyState = RepositoryAutoSyncState(
      status: .scanned,
      lastRunAt: Date(timeIntervalSince1970: 1_800_000_001),
      remoteChangedFileCount: 2,
      message: "legacy"
    )
    let encoded = try JSONEncoder.workbench.encode(
      WorkbenchSnapshot(
        profiles: [active, secondary],
        activeProfileID: active.id,
        drafts: [draft],
        releaseRecords: [],
        repositoryAutoSyncSettings: RepositoryAutoSyncSettings(
          isEnabled: true,
          intervalMinutes: 30,
          fetchBeforeScan: false,
          autoImportRemoteArticles: true
        ),
        repositoryAutoSyncState: legacyState,
        deploymentPollingSettings: DeploymentPollingSettings(isEnabled: true, intervalMinutes: 20),
        deploymentPollingState: DeploymentPollingState(status: .checked, checkedRecordCount: 3)
      )
    )
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object["formatVersion"] = 12
    object.removeValue(forKey: "repositoryAutoSyncSettingsByProfileID")
    object.removeValue(forKey: "repositoryAutoSyncStateByProfileID")
    object.removeValue(forKey: "deploymentPollingSettingsByProfileID")
    object.removeValue(forKey: "deploymentPollingStateByProfileID")
    let snapshot = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self,
      from: JSONSerialization.data(withJSONObject: object)
    )

    XCTAssertEqual(
      Set(snapshot.repositoryAutoSyncSettingsByProfileID.keys),
      Set([active.id, secondary.id])
    )
    XCTAssertTrue(snapshot.repositoryAutoSyncSettingsByProfileID[active.id]?.isEnabled == true)
    XCTAssertEqual(
      snapshot.repositoryAutoSyncSettingsByProfileID[secondary.id],
      Optional(RepositoryAutoSyncSettings.default)
    )
    XCTAssertEqual(snapshot.repositoryAutoSyncStateByProfileID[active.id], legacyState)
    XCTAssertEqual(
      snapshot.repositoryAutoSyncStateByProfileID[secondary.id],
      Optional(RepositoryAutoSyncState.idle)
    )
    XCTAssertTrue(snapshot.deploymentPollingSettingsByProfileID[active.id]?.isEnabled == true)
    XCTAssertEqual(
      snapshot.deploymentPollingSettingsByProfileID[secondary.id],
      Optional(DeploymentPollingSettings.default)
    )
    XCTAssertEqual(snapshot.deploymentPollingStateByProfileID[active.id]?.checkedRecordCount, 3)
    XCTAssertEqual(
      snapshot.deploymentPollingStateByProfileID[secondary.id],
      Optional(DeploymentPollingState.idle)
    )
  }

  func testAutomationSnapshotRoundTripDropsOrphanProfileIDs() throws {
    let first = SiteProfile.defaultProfile
    let second = SiteProfile(id: UUID(), name: "Secondary")
    let orphan = UUID()
    let snapshot = WorkbenchSnapshot(
      profiles: [first, second],
      activeProfileID: first.id,
      drafts: [ArticleDraft(siteProfileID: first.id, title: "Draft", slug: "draft")],
      releaseRecords: [],
      repositoryAutoSyncSettingsByProfileID: [
        first.id: RepositoryAutoSyncSettings(isEnabled: true, intervalMinutes: 25),
        orphan: RepositoryAutoSyncSettings(isEnabled: true, intervalMinutes: 60),
      ],
      repositoryAutoSyncStateByProfileID: [orphan: RepositoryAutoSyncState(status: .scanned)],
      deploymentPollingSettingsByProfileID: [
        second.id: DeploymentPollingSettings(isEnabled: true, intervalMinutes: 15),
        orphan: DeploymentPollingSettings(isEnabled: true, intervalMinutes: 60),
      ],
      deploymentPollingStateByProfileID: [orphan: DeploymentPollingState(status: .checked)]
    )

    let reloaded = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self,
      from: try JSONEncoder.workbench.encode(snapshot)
    )

    XCTAssertEqual(Set(reloaded.repositoryAutoSyncSettingsByProfileID.keys), [first.id, second.id])
    XCTAssertEqual(Set(reloaded.repositoryAutoSyncStateByProfileID.keys), [first.id, second.id])
    XCTAssertEqual(Set(reloaded.deploymentPollingSettingsByProfileID.keys), [first.id, second.id])
    XCTAssertEqual(Set(reloaded.deploymentPollingStateByProfileID.keys), [first.id, second.id])
    XCTAssertEqual(
      reloaded.repositoryAutoSyncSettingsByProfileID[second.id],
      Optional(RepositoryAutoSyncSettings.default)
    )
    XCTAssertEqual(
      reloaded.deploymentPollingStateByProfileID[first.id],
      Optional(DeploymentPollingState.idle)
    )
  }

  func testLegacyAIChatSnapshotDefaultsToEmptyPersistentConversations() throws {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(siteProfileID: profile.id, title: "Legacy", slug: "legacy")
    let encoded = try JSONEncoder.workbench.encode(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [draft],
        releaseRecords: []
      )
    )
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object["formatVersion"] = 8
    object.removeValue(forKey: "aiConversations")
    object.removeValue(forKey: "activeAIConversationIDsByDraftID")
    object["aiChatSessionsByDraftID"] = [draft.id.uuidString: ["messages": []]]
    let json = try JSONSerialization.data(withJSONObject: object)

    let snapshot = try JSONDecoder.workbench.decode(WorkbenchSnapshot.self, from: json)

    XCTAssertTrue(snapshot.aiConversations.isEmpty)
    XCTAssertTrue(snapshot.activeAIConversationIDsByDraftID.isEmpty)
    let reencoded = try JSONEncoder.workbench.encode(snapshot)
    XCTAssertFalse(String(decoding: reencoded, as: UTF8.self).contains("aiChatSessionsByDraftID"))
  }

  func testStorePersistsAutoSyncSettings() async throws {
    let url = try temporaryPersistenceURL()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())

    store.updateRepositoryAutoSyncSettings(
      RepositoryAutoSyncSettings(
        isEnabled: true,
        intervalMinutes: 25,
        fetchBeforeScan: false,
        autoImportRemoteArticles: true
      )
    )
    await store.waitForPendingSave()

    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertTrue(reloaded.repositoryAutoSyncSettings.isEnabled)
    XCTAssertEqual(reloaded.repositoryAutoSyncSettings.normalizedIntervalMinutes, 25)
    XCTAssertFalse(reloaded.repositoryAutoSyncSettings.fetchBeforeScan)
    XCTAssertTrue(reloaded.repositoryAutoSyncSettings.autoImportRemoteArticles)
  }

  func testAutomationSettingsAndStatesStayBoundWhenSwitchingProfiles() async throws {
    let url = try temporaryPersistenceURL()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let firstID = store.activeProfileID
    let second = store.createProfile(named: "Secondary")
    let secondID = second.id

    store.updateRepositoryAutoSyncSettings(
      RepositoryAutoSyncSettings(isEnabled: true, intervalMinutes: 25),
      for: firstID
    )
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 15),
      for: firstID
    )
    store.setRepositoryAutoSyncState(
      RepositoryAutoSyncState(status: .scanned, message: "first"),
      for: firstID
    )
    store.selectProfile(secondID)
    store.updateRepositoryAutoSyncSettings(
      RepositoryAutoSyncSettings(isEnabled: false, intervalMinutes: 40),
      for: secondID
    )
    store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: true, intervalMinutes: 30),
      for: secondID
    )
    store.setRepositoryAutoSyncState(
      RepositoryAutoSyncState(status: .fetchFailed, message: "second"),
      for: secondID
    )
    store.selectProfile(firstID)
    XCTAssertEqual(store.repositoryAutoSyncSettings(for: firstID).normalizedIntervalMinutes, 25)
    XCTAssertEqual(store.repositoryAutoSyncState.message, "first")
    XCTAssertEqual(store.deploymentPollingSettings.normalizedIntervalMinutes, 15)

    store.save()
    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.repositoryAutoSyncSettings(for: firstID).normalizedIntervalMinutes, 25)
    XCTAssertEqual(reloaded.repositoryAutoSyncState(for: firstID).message, "first")
    XCTAssertEqual(reloaded.repositoryAutoSyncSettings(for: secondID).normalizedIntervalMinutes, 40)
    XCTAssertEqual(reloaded.repositoryAutoSyncState(for: secondID).message, "second")
    XCTAssertEqual(reloaded.deploymentPollingSettings(for: firstID).normalizedIntervalMinutes, 15)
    XCTAssertEqual(reloaded.deploymentPollingSettings(for: secondID).normalizedIntervalMinutes, 30)
  }

  func testBackgroundTickUsesExplicitSecondaryProfileWithoutImportingIntoActiveSite() async throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let firstID = store.activeProfileID
    let secondID = store.createProfile(named: "Secondary").id
    store.selectProfile(firstID)
    store.updateRepositoryAutoSyncSettings(
      RepositoryAutoSyncSettings(
        isEnabled: true,
        intervalMinutes: 5,
        autoImportRemoteArticles: true
      ),
      for: secondID
    )

    let didRun = await store.tickRepositoryAutoSync(
      for: secondID,
      now: Date(timeIntervalSince1970: 1_900_000_000)
    )

    XCTAssertTrue(didRun)
    XCTAssertEqual(store.activeProfileID, firstID)
    XCTAssertEqual(store.repositoryAutoSyncState(for: firstID), .idle)
    XCTAssertEqual(
      store.repositoryAutoSyncState(for: secondID).status,
      .waitingForRepository
    )
    XCTAssertTrue(
      store.repositoryAutoSyncState(for: secondID).message.contains(
        "该站点未处于前台，已跳过自动导入；切换到该站点后可手动处理。"
      )
    )
    XCTAssertEqual(store.repositoryAutoSyncState(for: secondID).lastAutoImportedArticleCount, 0)
    XCTAssertEqual(store.drafts.filter { $0.siteProfileID == firstID }.count, 1)
  }

  #if DEBUG
    func testBackgroundReplacementDropsLateResultAndKeepsItsOwnTaskSlot() async throws {
      let store = try makeLifecycleStore()
      let firstID = store.activeProfileID
      let secondID = store.createProfile(named: "Secondary").id
      store.selectProfile(firstID)
      let initial = RepositoryAutoSyncSettings(isEnabled: true, intervalMinutes: 5)
      store.updateRepositoryAutoSyncSettings(initial, for: secondID)
      store.setRepositoryAutoSyncState(
        RepositoryAutoSyncState(status: .idle, message: "before"), for: secondID)

      let original = RepositoryAutoSyncTestGate(description: "original check registered")
      let replacement = RepositoryAutoSyncTestGate(description: "replacement check registered")
      var starts = 0
      store.repositoryStore.repositoryAutoSyncBeforeRunTestHook = { profileID in
        guard profileID == secondID else { return }
        starts += 1
        if starts == 1 {
          await original.wait()
        } else if starts == 2 {
          await replacement.wait()
        }
      }

      let originalRun = Task {
        await store.runRepositoryAutoSync(
          for: secondID, now: Date(timeIntervalSince1970: 1_900_000_500))
      }
      await fulfillment(of: [original.entered], timeout: 3)
      store.updateRepositoryAutoSyncSettings(.init(isEnabled: false), for: secondID)
      let disabled = store.repositoryAutoSyncState(for: secondID)
      XCTAssertEqual(disabled.status, .disabled)
      store.updateRepositoryAutoSyncSettings(initial, for: secondID)
      let expectedStateBeforeResult = store.repositoryAutoSyncState(for: secondID)

      let replacementTime = Date(timeIntervalSince1970: 1_900_000_600)
      let replacementRun = Task {
        await store.runRepositoryAutoSync(for: secondID, now: replacementTime)
      }
      await fulfillment(of: [replacement.entered], timeout: 3)
      original.release()
      let originalDidRun = await originalRun.value
      XCTAssertFalse(originalDidRun)
      XCTAssertEqual(store.repositoryAutoSyncState(for: secondID), expectedStateBeforeResult)

      // A tick skips an already-running check. It must not start a third task
      // after the original task's late cleanup.
      let didStartThirdCheck = await store.tickRepositoryAutoSync(
        for: secondID, now: replacementTime)
      XCTAssertFalse(didStartThirdCheck)
      replacement.release()
      let replacementDidRun = await replacementRun.value
      XCTAssertTrue(replacementDidRun)
      XCTAssertEqual(starts, 2)
      XCTAssertEqual(store.activeProfileID, firstID)
      XCTAssertEqual(store.repositoryAutoSyncState(for: firstID), .idle)
      XCTAssertEqual(store.repositoryAutoSyncState(for: secondID).lastRunAt, replacementTime)
    }

    func testEditingSecondSiteSettingsDoesNotCancelFirstSiteForegroundCheck() async throws {
      let store = try makeLifecycleStore()
      let firstID = store.activeProfileID
      let secondID = store.createProfile(named: "Secondary").id
      store.selectProfile(firstID)
      store.updateRepositoryAutoSyncSettings(.init(isEnabled: true), for: firstID)
      let first = RepositoryAutoSyncTestGate(description: "first site check registered")
      store.repositoryStore.repositoryAutoSyncBeforeRunTestHook = { profileID in
        if profileID == firstID { await first.wait() }
      }
      let now = Date(timeIntervalSince1970: 1_900_000_700)
      let firstRun = Task { await store.runRepositoryAutoSync(for: firstID, now: now) }
      await fulfillment(of: [first.entered], timeout: 3)
      store.updateRepositoryAutoSyncSettings(.init(isEnabled: false), for: secondID)
      first.release()

      let didRun = await firstRun.value
      XCTAssertTrue(didRun)
      XCTAssertEqual(store.repositoryAutoSyncState(for: firstID).lastRunAt, now)
      XCTAssertEqual(store.repositoryAutoSyncState(for: secondID).status, .disabled)
    }

    func testSwitchingAwayAndBackDiscardsForegroundCheckButKeepsOtherSitePolling() async throws {
      let store = try makeLifecycleStore()
      let firstID = store.activeProfileID
      let secondID = store.createProfile(named: "Secondary").id
      store.selectProfile(firstID)
      let settings = RepositoryAutoSyncSettings(isEnabled: true)
      store.updateRepositoryAutoSyncSettings(settings, for: firstID)
      store.updateRepositoryAutoSyncSettings(settings, for: secondID)
      let firstState = store.repositoryAutoSyncState(for: firstID)
      let first = RepositoryAutoSyncTestGate(description: "foreground check registered")
      let second = RepositoryAutoSyncTestGate(description: "background check registered")
      store.repositoryStore.repositoryAutoSyncBeforeRunTestHook = { profileID in
        await (profileID == firstID ? first : second).wait()
      }
      let now = Date(timeIntervalSince1970: 1_900_000_800)
      let firstRun = Task { await store.runRepositoryAutoSync(for: firstID, now: now) }
      let secondRun = Task { await store.runRepositoryAutoSync(for: secondID, now: now) }
      await fulfillment(of: [first.entered, second.entered], timeout: 3)
      store.selectProfile(secondID)
      store.selectProfile(firstID)
      first.release()
      second.release()

      let firstDidRun = await firstRun.value
      let secondDidRun = await secondRun.value
      XCTAssertFalse(firstDidRun)
      XCTAssertTrue(secondDidRun)
      XCTAssertEqual(store.repositoryAutoSyncState, firstState)
      XCTAssertEqual(store.repositoryAutoSyncState(for: secondID).lastRunAt, now)
    }

    func testCancelledScanCannotPublishItsCompletedSnapshot() async throws {
      let store = try makeLifecycleStore()
      let gate = RepositoryAutoSyncTestGate(description: "scan snapshot ready")
      store.repositoryStore.repositoryScanBeforeApplyingTestHook = { await gate.wait() }
      let scan = Task { await store.refreshRepositoryReportAsync() }
      await fulfillment(of: [gate.entered], timeout: 3)
      store.cancelRepositoryScan()
      gate.release()
      await scan.value

      XCTAssertNil(store.repositoryReport(for: store.activeProfile))
      XCTAssertEqual(store.repositoryScanState.message, RepositoryScanState.cancelled().message)
    }

    func testLateScanCleanupDoesNotPreventCancellingItsReplacement() async throws {
      let store = try makeLifecycleStore()
      let original = RepositoryAutoSyncTestGate(
        description: "original scan awaiting reconciliation")
      store.repositoryStore.repositoryScanBeforeReconcileTestHook = { await original.wait() }
      let originalScan = Task { await store.refreshRepositoryReportAsync() }
      await fulfillment(of: [original.entered], timeout: 3)
      let reportFromOriginalScan = store.repositoryReport(for: store.activeProfile)
      XCTAssertNotNil(reportFromOriginalScan)

      let replacement = RepositoryAutoSyncTestGate(description: "replacement scan snapshot ready")
      var replacementWasCancelled = false
      store.repositoryStore.repositoryScanBeforeApplyingTestHook = {
        await replacement.wait()
        replacementWasCancelled = Task.isCancelled
      }
      let replacementScan = Task { await store.refreshRepositoryReportAsync() }
      await fulfillment(of: [replacement.entered], timeout: 3)
      original.release()
      await originalScan.value

      XCTAssertTrue(store.repositoryScanState.isScanning)
      store.cancelRepositoryScan()
      replacement.release()
      await replacementScan.value
      XCTAssertTrue(replacementWasCancelled)
      XCTAssertEqual(store.repositoryReport(for: store.activeProfile), reportFromOriginalScan)
      XCTAssertEqual(store.repositoryScanState.message, RepositoryScanState.cancelled().message)
    }

    func testSafeSyncWaitsForAnAlreadyCancelledScanToExit() async throws {
      let store = try makeLifecycleStore()
      let scanReady = RepositoryAutoSyncTestGate(description: "scan snapshot ready")
      store.repositoryStore.repositoryScanBeforeApplyingTestHook = { await scanReady.wait() }
      let scan = Task { await store.refreshRepositoryReportAsync() }
      await fulfillment(of: [scanReady.entered], timeout: 3)
      store.cancelRepositoryScan()

      var safeSyncCanProceed = false
      let drainStarted = expectation(description: "safe sync entered the drain")
      let drain = Task {
        drainStarted.fulfill()
        await store.repositoryStore.cancelAndAwaitRepositoryBackgroundWorkForSafeSync(store: store)
        safeSyncCanProceed = true
      }
      await fulfillment(of: [drainStarted], timeout: 3)
      XCTAssertFalse(safeSyncCanProceed)
      scanReady.release()
      await scan.value
      await drain.value
      XCTAssertTrue(safeSyncCanProceed)
      XCTAssertNil(store.repositoryReport(for: store.activeProfile))
    }

    func testScanAndRememberRootCannotImportIntoTheSiteSelectedWhileWaiting() async throws {
      let roots = try temporaryPersistenceURL().deletingLastPathComponent()
      defer { try? FileManager.default.removeItem(at: roots) }
      let firstRoot = roots.appendingPathComponent("first", isDirectory: true)
      let secondRoot = roots.appendingPathComponent("second", isDirectory: true)
      for root in [firstRoot, secondRoot] {
        let articles = root.appendingPathComponent("content/posts", isDirectory: true)
        try FileManager.default.createDirectory(at: articles, withIntermediateDirectories: true)
        try "---\ntitle: Late Discovery\n---\n\nBody.\n".write(
          to: articles.appendingPathComponent("late-discovery.md"), atomically: true,
          encoding: .utf8)
      }

      for rememberRoot in [false, true] {
        let store = try makeLifecycleStore()
        let firstID = store.activeProfileID
        let secondID = store.createProfile(named: "Secondary").id
        store.updateActiveProfile { profile in
          profile.rememberLocalRepositoryRoot(secondRoot)
          profile.markdownPathPattern = "content/posts/{slug}.md"
        }
        store.selectProfile(firstID)
        if !rememberRoot {
          store.updateActiveProfile { $0.rememberLocalRepositoryRoot(firstRoot) }
        }
        let gate = RepositoryAutoSyncTestGate(
          description: "scan published and waiting to reconcile")
        store.repositoryStore.repositoryScanBeforeReconcileTestHook = { await gate.wait() }

        let run = Task {
          if rememberRoot {
            await store.rememberRepositoryRootAsync(firstRoot)
          } else {
            await store.scanRepositoryAsync()
          }
        }
        await fulfillment(of: [gate.entered], timeout: 3)
        store.selectProfile(secondID)
        gate.release()
        await run.value

        XCTAssertFalse(
          store.drafts.contains { $0.repositoryPath == "content/posts/late-discovery.md" })
        store.repositoryStore.repositoryScanBeforeReconcileTestHook = nil
        await store.scanRepositoryAsync()
        XCTAssertTrue(
          store.drafts.contains {
            $0.siteProfileID == secondID && $0.repositoryPath == "content/posts/late-discovery.md"
          })
      }
    }

    func testWritingPreparationDoesNotUseItsReportAfterSwitchingAwayAndBack() async throws {
      let store = try makeLifecycleStore()
      let firstID = store.activeProfileID
      let secondID = store.createProfile(named: "Secondary").id
      store.selectProfile(firstID)
      let profile = store.activeProfile
      let gate = RepositoryAutoSyncTestGate(description: "writing scan waiting to reconcile")
      store.repositoryStore.repositoryScanBeforeReconcileTestHook = { await gate.wait() }
      let preparation = Task { await store.prepareRepositoryForWriting(expectedProfile: profile) }
      await fulfillment(of: [gate.entered], timeout: 3)
      store.selectProfile(secondID)
      store.selectProfile(firstID)
      gate.release()
      let result = await preparation.value

      XCTAssertEqual(result.outcome, .cancelled)
      XCTAssertEqual(result.summary.insertedCount, 0)
    }

    private func makeLifecycleStore() throws -> WorkbenchStore {
      WorkbenchStore(
        persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
        safeMode: true,
        keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
        deploymentTokenStore: .inMemoryDeployment()
      )
    }
  #endif

  func testStorePersistsAutoSyncRunState() async throws {
    let url = try temporaryPersistenceURL()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let now = Date(timeIntervalSince1970: 1_800_000_222)
    store.updateRepositoryAutoSyncSettings(
      RepositoryAutoSyncSettings(isEnabled: true, intervalMinutes: 5)
    )

    let didRun = await store.runRepositoryAutoSync(now: now)
    XCTAssertTrue(didRun)
    await store.waitForPendingSave()

    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertTrue(reloaded.repositoryAutoSyncSettings.isEnabled)
    XCTAssertEqual(reloaded.repositoryAutoSyncState.status, .waitingForRepository)
    XCTAssertEqual(reloaded.repositoryAutoSyncState.lastRunAt, now)
    XCTAssertEqual(reloaded.repositoryAutoSyncState.nextRunAt, now.addingTimeInterval(5 * 60))
    XCTAssertEqual(reloaded.repositoryAutoSyncState.message, "自动检查远端等待本地仓库路径。")
  }

  func testAutoSyncTickRunsOnlyWhenDue() async throws {
    let persistenceURL = try temporaryPersistenceURL()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    store.updateRepositoryAutoSyncSettings(
      RepositoryAutoSyncSettings(isEnabled: true, intervalMinutes: 5)
    )
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    let didRunAtStart = await store.tickRepositoryAutoSync(now: start)
    XCTAssertTrue(didRunAtStart)
    XCTAssertEqual(store.repositoryAutoSyncState.status, .waitingForRepository)
    XCTAssertEqual(store.repositoryAutoSyncState.lastRunAt, start)

    let didRunBeforeDue = await store.tickRepositoryAutoSync(now: start.addingTimeInterval(60))
    XCTAssertFalse(didRunBeforeDue)
    XCTAssertEqual(store.repositoryAutoSyncState.lastRunAt, start)

    let due = start.addingTimeInterval(
      TimeInterval(RepositoryAutoSyncSettings.minimumIntervalMinutes * 60))
    let didRunWhenDue = await store.tickRepositoryAutoSync(now: due)
    XCTAssertTrue(didRunWhenDue)
    XCTAssertEqual(store.repositoryAutoSyncState.lastRunAt, due)
  }

  func testAutoSyncStateDecodesLegacyPayloadWithoutRemoteChangedPaths() throws {
    let data = """
      {
        "status": "scanned",
        "remoteChangedFileCount": 2,
        "message": "自动检查远端已扫描：发现 2 个远端待拉取变化。"
      }
      """.data(using: .utf8)!

    let state = try JSONDecoder.workbench.decode(RepositoryAutoSyncState.self, from: data)

    XCTAssertEqual(state.status, .scanned)
    XCTAssertEqual(state.remoteChangedFileCount, 2)
    XCTAssertEqual(state.remoteChangedPaths, [])
    XCTAssertEqual(state.importableRemoteArticleCount, 0)
    XCTAssertEqual(state.nonArticleRemoteChangedFileCount, 0)
    XCTAssertNil(state.lastAutoImportAt)
    XCTAssertEqual(state.lastAutoImportedArticleCount, 0)
    XCTAssertEqual(state.lastAutoImportConflictCount, 0)
    XCTAssertEqual(state.lastAutoImportDeletionCount, 0)
  }

  func testAutoSyncStatePersistsRemoteChangedPathQueue() throws {
    let state = RepositoryAutoSyncState(
      status: .scanned,
      remoteChangedFileCount: 2,
      remoteChangedPaths: [
        "content/posts/remote-one.md",
        "static/images/cover.png",
      ],
      importableRemoteArticleCount: 1,
      nonArticleRemoteChangedFileCount: 1,
      lastFetchAt: Date(timeIntervalSince1970: 1_800_000_123),
      fetchSucceeded: true,
      fetchMessage: "已 fetch origin，upstream origin/main 已刷新。",
      message: "自动检查远端已扫描：发现 2 个远端待拉取变化。"
    )

    let reloaded = try JSONDecoder.workbench.decode(
      RepositoryAutoSyncState.self,
      from: try JSONEncoder.workbench.encode(state)
    )

    XCTAssertEqual(
      reloaded.remoteChangedPaths,
      [
        "content/posts/remote-one.md",
        "static/images/cover.png",
      ])
    XCTAssertEqual(reloaded.importableRemoteArticleCount, 1)
    XCTAssertEqual(reloaded.nonArticleRemoteChangedFileCount, 1)
    XCTAssertEqual(reloaded.lastFetchAt, Date(timeIntervalSince1970: 1_800_000_123))
    XCTAssertEqual(reloaded.fetchSucceeded, true)
    XCTAssertEqual(reloaded.fetchMessage, "已 fetch origin，upstream origin/main 已刷新。")
  }

  func testBatchImportPublishesOnceAndSameRemoteRevisionsLeaveBuffersAndVersionsAlone() throws {
    let persistenceURL = try temporaryPersistenceURL()
    defer { try? FileManager.default.removeItem(at: persistenceURL.deletingLastPathComponent()) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    store.updateActiveProfile {
      $0.localRepositoryRootPath = persistenceURL.deletingLastPathComponent().path
    }
    store.setDrafts([])
    let paths = (0..<12).map { "content/posts/2027/item-\($0).md" }
    let files = paths.map { RepositoryChangedFile(status: "A", path: $0, kind: .added) }
    func run(_ revision: Int) -> RemoteArticleAutoImportSummary {
      let snapshots = paths.enumerated().map { index, path in
        RepositoryFileSnapshot(
          refName: "origin/main", repositoryPath: path,
          content:
            "---\ntitle: Item \(index)\ndate: 2027-01-15T08:00:00Z\n---\n\nBody \(revision).\n",
          repositorySHA: "sha-\(index)-\(revision)")
      }
      return store.autoImportRemoteArticleDrafts(
        remoteFiles: files + files, snapshots: snapshots, locallyChangedPaths: [],
        profileID: store.activeProfileID)
    }
    let documents = store.publishingStore.documents
    var publications: [Int] = []
    var versionChanges = 0
    let draftsObserver = documents.$drafts.dropFirst().sink { publications.append($0.count) }
    let versionsObserver = documents.$draftVersions.dropFirst().sink { _ in versionChanges += 1 }
    defer {
      draftsObserver.cancel()
      versionsObserver.cancel()
    }
    XCTAssertEqual(run(1).insertedCount, paths.count)
    XCTAssertEqual(publications, [paths.count])
    let ids = store.drafts.map(\.id)
    XCTAssertEqual(run(2).updatedCount, paths.count)
    XCTAssertEqual(publications, [paths.count, paths.count])
    XCTAssertEqual(versionChanges, 1)
    XCTAssertEqual(Set(documents.draftVersions.map(\.draftID)), Set(ids))
    XCTAssertEqual(store.drafts.map(\.id), ids)
    let buffers = ids.map { store.draftBodyEditorBuffer(for: $0) }
    XCTAssertTrue(buffers.allSatisfy { $0.bodyMarkdown == "Body 2." && !$0.isDirty })
    XCTAssertEqual(run(2).unchangedCount, paths.count)
    XCTAssertEqual(publications.count, 2)
    XCTAssertEqual(versionChanges, 1)
    XCTAssertEqual(ids.map { store.draftBodyEditorBuffer(for: $0) }, buffers)
  }

  func testAutomaticRemoteArticleImportNeverDeletesLocalDraft() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Keep Me",
      slug: "keep-me",
      bodyMarkdown: "Local body.",
      repositoryPath: "content/posts/keep-me.md"
    )
    store.setDrafts([draft])

    let summary = store.autoImportRemoteArticleDrafts(
      remoteFiles: [
        RepositoryChangedFile(
          status: "D",
          path: "content/posts/keep-me.md",
          kind: .deleted
        )
      ],
      snapshots: [],
      locallyChangedPaths: [],
      profileID: store.activeProfileID
    )

    XCTAssertEqual(summary.importedCount, 0)
    XCTAssertEqual(summary.deletionPaths, ["content/posts/keep-me.md"])
    let retained = try XCTUnwrap(store.drafts.first)
    XCTAssertEqual(store.drafts.count, 1)
    XCTAssertEqual(retained.id, draft.id)
    XCTAssertEqual(retained.bodyMarkdown, draft.bodyMarkdown)
    XCTAssertEqual(retained.repositoryPath, draft.repositoryPath)
    XCTAssertEqual(
      retained.repositoryBinding?.identity,
      DraftRepositoryIdentity(profile: store.activeProfile)
    )
  }

  func testAutomaticRemoteArticleImportRecordsAnAllFailedBatch() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let path = "content/posts/missing-snapshot.md"

    let summary = store.autoImportRemoteArticleDrafts(
      remoteFiles: [
        RepositoryChangedFile(status: "A", path: path, kind: .added)
      ],
      snapshots: [],
      locallyChangedPaths: [],
      profileID: store.activeProfileID
    )

    XCTAssertEqual(summary.importedCount, 0)
    XCTAssertEqual(summary.failedPaths, [path])
    let operationEvent = try XCTUnwrap(store.operationHistory.records.first)
    XCTAssertEqual(store.operationHistory.records.count, 1)
    XCTAssertEqual(operationEvent.kind, .remoteContentImport)
    XCTAssertEqual(operationEvent.outcome, .failed)
    XCTAssertEqual(operationEvent.actor, .background)
    XCTAssertEqual(operationEvent.skippedItemCount, 1)
  }

  func testAutomaticRemoteDeletionCompletesMatchingUnpublishRequest() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Expected deletion",
      slug: "expected-deletion",
      bodyMarkdown: "Local body.",
      repositoryPath: "content/posts/expected-deletion.md",
      repositorySHA: "known-sha"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    store.deleteDraft(id: draft.id)
    guard
      let requestIndex = store.draftRepositoryCleanupRequests.firstIndex(where: {
        $0.draftID == draft.id
      })
    else {
      XCTFail("Expected local deletion cleanup request")
      return
    }
    store.publishingStore.draftRepositoryCleanupRequests[requestIndex].enqueueRemoteCleanup()

    let summary = store.autoImportRemoteArticleDrafts(
      remoteFiles: [
        RepositoryChangedFile(
          status: "D",
          path: "content/posts/expected-deletion.md",
          kind: .deleted
        )
      ],
      snapshots: [],
      locallyChangedPaths: [],
      profileID: store.activeProfileID
    )

    XCTAssertEqual(summary.deletionPaths, [])
    XCTAssertEqual(summary.resolvedPaths, ["content/posts/expected-deletion.md"])
    XCTAssertEqual(
      store.draftRepositoryCleanupRequests.first?.remoteStatus,
      .completed
    )
    XCTAssertEqual(store.draftRepositoryCleanupRequests.first?.status, .pending)
  }

  func testAutomaticRemoteArticleImportIncludesPrivateDirectory() throws {
    let persistenceURL = try temporaryPersistenceURL()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    var profile = store.activeProfile
    profile.rememberLocalRepositoryRoot(persistenceURL.deletingLastPathComponent())
    store.updateActiveProfile(profile)
    let path = "private/posts/remote-secret.md"
    let summary = store.autoImportRemoteArticleDrafts(
      remoteFiles: [
        RepositoryChangedFile(status: "A", path: path, kind: .added)
      ],
      snapshots: [
        RepositoryFileSnapshot(
          refName: "origin/main",
          repositoryPath: path,
          content: """
            +++
            title = "Remote Secret"
            draft = false
            +++

            Private remote body.
            """,
          repositorySHA: "private-sha"
        )
      ],
      locallyChangedPaths: [],
      profileID: store.activeProfileID
    )

    XCTAssertEqual(summary.importedCount, 1)
    let draft = try XCTUnwrap(store.drafts.first { $0.repositoryPath == path })
    XCTAssertEqual(draft.title, "Remote Secret")
    XCTAssertEqual(draft.visibility, .private)
    XCTAssertEqual(draft.repositorySHA, "private-sha")
  }

  func testAutomaticRemoteArticleImportProtectsPendingOrFailedSiteDraftSave() throws {
    let path = "content/posts/2027/save-state-protected.md"
    let remoteDocument = """
      ---
      title: Save State Protected
      date: 2027-01-15T08:00:00Z
      ---

      Local body.
      """

    for saveState in [
      SiteDraftFileSaveState.pending(repositoryPath: path),
      .failed(repositoryPath: path, message: "disk unavailable"),
    ] {
      let persistenceURL = try temporaryPersistenceURL()
      defer {
        try? FileManager.default.removeItem(at: persistenceURL.deletingLastPathComponent())
      }
      let store = WorkbenchStore(
        persistence: WorkbenchPersistence(fileURL: persistenceURL),
        keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
        deploymentTokenStore: .inMemoryDeployment()
      )
      store.updateActiveProfile { profile in
        profile.localRepositoryRootPath = persistenceURL.deletingLastPathComponent().path
      }
      let draft = ArticleDraft(
        siteProfileID: store.activeProfileID,
        title: "Save State Protected",
        date: Date(timeIntervalSince1970: 1_800_000_000),
        slug: "save-state-protected",
        bodyMarkdown: "Local body.",
        repositoryPath: path,
        repositorySHA: "old-sha"
      )
      var importedBaseline = draft
      importedBaseline.repositoryImportFingerprint = importedBaseline.repositoryContentFingerprint
      store.setDrafts([importedBaseline])
      if case .pending = saveState {
        var locallyEdited = importedBaseline
        // The SHA is repository metadata, so this still exercises the
        // autosave race without making the fingerprint guard the reason for
        // the conflict.
        locallyEdited.repositorySHA = "edited-before-write"
        store.updateDraft(locallyEdited)
        XCTAssertEqual(
          store.siteDraftFileSaveStates[locallyEdited.id],
          .pending(repositoryPath: path)
        )
        // Keep the synthetic race window open without sleeping or letting
        // the delayed fixture write complete during this synchronous check.
        store.cancelSiteDraftFileAutosave(for: locallyEdited.id)
        store.siteDraftFileSaveStates[locallyEdited.id] = saveState
      } else {
        store.siteDraftFileSaveStates[draft.id] = saveState
      }

      let summary = store.autoImportRemoteArticleDrafts(
        remoteFiles: [
          RepositoryChangedFile(status: "M", path: path, kind: .modified)
        ],
        snapshots: [
          RepositoryFileSnapshot(
            refName: "origin/main",
            repositoryPath: path,
            content: remoteDocument,
            repositorySHA: "new-sha"
          )
        ],
        locallyChangedPaths: [],
        profileID: store.activeProfileID
      )

      XCTAssertEqual(summary.importedCount, 0)
      XCTAssertEqual(summary.updatedCount, 0)
      XCTAssertEqual(summary.unchangedCount, 0)
      XCTAssertEqual(summary.conflictPaths, [path])
      XCTAssertEqual(store.drafts.first?.bodyMarkdown, "Local body.")
      XCTAssertEqual(store.siteDraftFileSaveStates[draft.id], saveState)
    }
  }

  func testRepositoryContentFingerprintTracksEditableContentButIgnoresRuntimeIDs() {
    let profileID = UUID()
    let firstAttachment = DraftAttachment(
      originalFilename: "cover.jpg",
      relativePublishPath: "/images/cover.jpg",
      repositoryPath: "static/images/cover.jpg",
      altText: "Cover"
    )
    var first = ArticleDraft(
      siteProfileID: profileID,
      title: "Fingerprint",
      date: Date(timeIntervalSince1970: 1_800_000_000),
      slug: "fingerprint",
      coverAttachmentID: firstAttachment.id,
      bodyMarkdown: "Body",
      attachments: [firstAttachment],
      repositoryPath: "content/posts/fingerprint.md"
    )
    var secondAttachment = firstAttachment
    secondAttachment.id = UUID()
    var second = first
    second.id = UUID()
    second.coverAttachmentID = secondAttachment.id
    second.attachments = [secondAttachment]
    second.createdAt = second.createdAt.addingTimeInterval(100)
    second.updatedAt = second.updatedAt.addingTimeInterval(100)
    second.repositorySHA = "different-runtime-sha"

    XCTAssertEqual(first.repositoryContentFingerprint, second.repositoryContentFingerprint)

    first.bodyMarkdown = "Locally edited body"
    XCTAssertNotEqual(first.repositoryContentFingerprint, second.repositoryContentFingerprint)
  }

  func testAutoSyncFetchesUpstreamBeforeScanningRemoteChanges() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RepositoryAutoSyncGitTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    let remoteURL = rootURL.appendingPathComponent("remote.git", isDirectory: true)
    let localURL = rootURL.appendingPathComponent("local", isDirectory: true)
    let contributorURL = rootURL.appendingPathComponent("contributor", isDirectory: true)

    try git(["init", "--bare", "--initial-branch=main", remoteURL.path], rootURL: rootURL)
    try git(["clone", remoteURL.path, "local"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: localURL)
    try git(["config", "user.name", "Tests"], rootURL: localURL)
    try "base\n".write(
      to: localURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try git(["add", "README.md"], rootURL: localURL)
    try git(["commit", "-m", "Initial"], rootURL: localURL)
    try git(["push", "-u", "origin", "main"], rootURL: localURL)

    try git(["clone", remoteURL.path, "contributor"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: contributorURL)
    try git(["config", "user.name", "Tests"], rootURL: contributorURL)
    try FileManager.default.createDirectory(
      at: contributorURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try """
    ---
    title: Remote Draft
    ---

    Remote body.
    """.write(
      to: contributorURL.appendingPathComponent("content/posts/remote.md"),
      atomically: true,
      encoding: .utf8
    )
    try git(["add", "content/posts/remote.md"], rootURL: contributorURL)
    try git(["commit", "-m", "Remote draft"], rootURL: contributorURL)
    try git(["push", "origin", "main"], rootURL: contributorURL)

    let persistenceURL = try temporaryPersistenceURL()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    store.updateActiveProfile { profile in
      profile.repositoryBaseURL = remoteURL.absoluteString
      profile.markdownPathPattern = "content/posts/{slug}.md"
    }
    await store.rememberRepositoryRootAsync(localURL)
    store.updateRepositoryAutoSyncSettings(
      RepositoryAutoSyncSettings(
        isEnabled: true,
        intervalMinutes: 5,
        fetchBeforeScan: true,
        autoImportRemoteArticles: true
      )
    )
    let now = Date(timeIntervalSince1970: 1_800_000_456)

    let didRun = await store.runRepositoryAutoSync(now: now)
    XCTAssertTrue(didRun)

    XCTAssertEqual(store.repositoryAutoSyncState.status, .scanned)
    XCTAssertEqual(store.repositoryAutoSyncState.fetchSucceeded, true)
    XCTAssertEqual(store.repositoryAutoSyncState.lastFetchAt, now)
    XCTAssertTrue(store.repositoryAutoSyncState.fetchMessage?.contains("已 fetch origin") == true)
    XCTAssertEqual(store.repositoryAutoSyncState.remoteChangedPaths, [])
    XCTAssertEqual(store.repositoryAutoSyncState.importableRemoteArticleCount, 0)
    XCTAssertEqual(store.repositoryAutoSyncState.lastAutoImportedArticleCount, 1)
    XCTAssertEqual(store.repositoryAutoSyncState.lastAutoImportConflictCount, 0)
    let imported = try XCTUnwrap(
      store.drafts.first { $0.repositoryPath == "content/posts/remote.md" }
    )
    XCTAssertEqual(imported.title, "Remote Draft")
    XCTAssertEqual(imported.bodyMarkdown, "Remote body.")
    XCTAssertEqual(imported.repositoryImportFingerprint, imported.repositoryContentFingerprint)

    try """
    ---
    title: Remote Draft Updated
    ---

    New remote body.
    """.write(
      to: contributorURL.appendingPathComponent("content/posts/remote.md"),
      atomically: true,
      encoding: .utf8
    )
    try git(["add", "content/posts/remote.md"], rootURL: contributorURL)
    try git(["commit", "-m", "Update remote draft"], rootURL: contributorURL)
    try git(["push", "origin", "main"], rootURL: contributorURL)

    let secondRunAt = now.addingTimeInterval(300)
    let didRunSecondCheck = await store.runRepositoryAutoSync(now: secondRunAt)
    XCTAssertTrue(didRunSecondCheck)
    let automaticallyUpdated = try XCTUnwrap(
      store.drafts.first { $0.repositoryPath == "content/posts/remote.md" }
    )
    XCTAssertEqual(automaticallyUpdated.title, "Remote Draft Updated")
    XCTAssertEqual(automaticallyUpdated.bodyMarkdown, "New remote body.")
    XCTAssertEqual(store.repositoryAutoSyncState.lastAutoImportedArticleCount, 1)
    XCTAssertEqual(store.repositoryAutoSyncState.lastAutoImportConflictCount, 0)

    var locallyEdited = automaticallyUpdated
    locallyEdited.bodyMarkdown = "Local work must remain."
    store.updateDraft(locallyEdited)
    await store.waitForPendingSiteDraftFileWrites()

    try """
    ---
    title: Remote Draft Final
    ---

    Final remote body.
    """.write(
      to: contributorURL.appendingPathComponent("content/posts/remote.md"),
      atomically: true,
      encoding: .utf8
    )
    try git(["add", "content/posts/remote.md"], rootURL: contributorURL)
    try git(["commit", "-m", "Update remote draft again"], rootURL: contributorURL)
    try git(["push", "origin", "main"], rootURL: contributorURL)

    let thirdRunAt = secondRunAt.addingTimeInterval(300)
    let didRunThirdCheck = await store.runRepositoryAutoSync(now: thirdRunAt)
    XCTAssertTrue(didRunThirdCheck)
    await store.waitForPendingSave()
    let retained = try XCTUnwrap(
      store.drafts.first { $0.repositoryPath == "content/posts/remote.md" }
    )
    XCTAssertEqual(retained.bodyMarkdown, "Local work must remain.")
    XCTAssertEqual(store.repositoryAutoSyncState.lastAutoImportedArticleCount, 0)
    XCTAssertEqual(store.repositoryAutoSyncState.lastAutoImportConflictCount, 1)
    XCTAssertEqual(store.repositoryAutoSyncState.remoteChangedPaths, ["content/posts/remote.md"])
    XCTAssertTrue(store.repositoryAutoSyncState.message.contains("保留手动审阅"))
    await store.waitForPendingSave()

    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.repositoryAutoSyncState.status, .scanned)
    XCTAssertEqual(reloaded.repositoryAutoSyncState.fetchSucceeded, true)
    XCTAssertEqual(reloaded.repositoryAutoSyncState.lastFetchAt, thirdRunAt)
    XCTAssertEqual(reloaded.repositoryAutoSyncState.remoteChangedPaths, ["content/posts/remote.md"])
    XCTAssertEqual(reloaded.repositoryAutoSyncState.importableRemoteArticleCount, 1)
    XCTAssertTrue(reloaded.repositoryAutoSyncSettings.autoImportRemoteArticles)
    XCTAssertEqual(
      reloaded.drafts.first { $0.repositoryPath == "content/posts/remote.md" }?.bodyMarkdown,
      "Local work must remain."
    )
  }

  func testAutoSyncReportsFetchFailureInsteadOfClaimingScanCompleted() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "RepositoryAutoSyncFetchFailure-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    try git(["init", "--initial-branch=main"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: rootURL)
    try git(["config", "user.name", "Tests"], rootURL: rootURL)
    try "initial\n".write(
      to: rootURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try git(["add", "README.md"], rootURL: rootURL)
    try git(["commit", "-m", "Initial"], rootURL: rootURL)
    try git(
      ["remote", "add", "origin", rootURL.appendingPathComponent("missing.git").path],
      rootURL: rootURL)
    try git(["config", "branch.main.remote", "origin"], rootURL: rootURL)
    try git(["config", "branch.main.merge", "refs/heads/main"], rootURL: rootURL)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    store.updateActiveProfile { profile in
      profile.repositoryBaseURL = rootURL.appendingPathComponent("missing.git").absoluteString
    }
    await store.rememberRepositoryRootAsync(rootURL)
    store.updateRepositoryAutoSyncSettings(
      RepositoryAutoSyncSettings(isEnabled: true, intervalMinutes: 5, fetchBeforeScan: true)
    )
    let now = Date(timeIntervalSince1970: 1_800_000_789)

    let didRun = await store.runRepositoryAutoSync(now: now)

    XCTAssertTrue(didRun)
    XCTAssertEqual(store.repositoryAutoSyncState.status, .fetchFailed)
    XCTAssertEqual(store.repositoryAutoSyncState.fetchSucceeded, false)
    XCTAssertEqual(store.repositoryAutoSyncState.lastRunAt, now)
    XCTAssertTrue(store.repositoryAutoSyncState.message.contains("Fetch 失败"))
    XCTAssertFalse(store.repositoryAutoSyncState.message.contains("自动检查远端完成"))
  }

  private func temporaryPersistenceURL() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("RepositoryAutoSyncTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("workbench.json")
  }

  @discardableResult
  private func git(_ arguments: [String], rootURL: URL) throws -> String {
    try gitTestCommand(
      arguments,
      rootURL: rootURL,
      errorDomain: "RepositoryAutoSyncTests"
    )
  }
}

#if DEBUG
  @MainActor
  private final class RepositoryAutoSyncTestGate {
    let entered: XCTestExpectation
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(description: String) {
      entered = XCTestExpectation(description: description)
    }

    func wait() async {
      entered.fulfill()
      if released { return }
      await withCheckedContinuation { continuation = $0 }
    }

    func release() {
      released = true
      continuation?.resume()
      continuation = nil
    }
  }
#endif
