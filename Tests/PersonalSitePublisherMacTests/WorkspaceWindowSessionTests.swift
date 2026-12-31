import Combine
import Foundation
import Observation
import SwiftUI
import XCTest
import os

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

@MainActor
final class WorkspaceWindowSessionTests: XCTestCase {
  func testIndexedReconciliationLooksUpEachReferencedDraftOnceAndSkipsUnchangedWrites() {
    let primary = UUID()
    let comparison = UUID()
    let fallback = UUID()
    let session = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: primary)
    let tabs = session.writingTabsState
    tabs.openInSecondaryPane(comparison, pinPrimary: true)
    session.synchronizeActiveTabSelection { _ in }
    var reads: [UUID: Int] = [:]
    var changes = 0
    let observer = tabs.objectWillChange.sink { changes += 1 }
    session.reconcileDraftSelection(fallbackDraftID: fallback) { id in
      reads[id, default: 0] += 1
      return true
    }
    XCTAssertEqual(reads, [primary: 1, comparison: 1, fallback: 1])
    XCTAssertEqual(changes, 0)
    XCTAssertEqual(session.selectedDraftID, comparison)

    session.reconcileDraftSelection(fallbackDraftID: fallback) { $0 != comparison }
    XCTAssertEqual(tabs.primaryDraftID, primary)
    XCTAssertNil(tabs.secondaryDraftID)
    XCTAssertEqual(session.selectedDraftID, primary)
    XCTAssertTrue(tabs.isPinned(primary))
    XCTAssertGreaterThan(changes, 0)
    changes = 0
    session.reconcileDraftSelection(fallbackDraftID: primary) { $0 == primary }
    XCTAssertEqual(changes, 0)
    session.reconcileDraftSelection(fallbackDraftID: fallback) { $0 == fallback }
    XCTAssertEqual(session.selectedDraftID, fallback)
    XCTAssertEqual(tabs.activeDraftID, fallback)
    observer.cancel()
  }

  func testIndexedReconciliationLeavesAnEmptyWindowUnselected() {
    let session = WorkspaceWindowSession(selectedSection: .writing)
    session.reconcileDraftSelection(fallbackDraftID: UUID()) { _ in true }
    XCTAssertNil(session.selectedDraftID)
    XCTAssertNil(session.writingTabsState.activeDraftID)
  }

  func testRestoredComparisonTabAndWindowSelectionStayAligned() {
    let primary = UUID()
    let comparison = UUID()
    let saved = WorkspaceWritingTabsState(initialDraftID: primary)
    saved.openInSecondaryPane(comparison, pinPrimary: true)
    let session = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: primary)
    session.restoreWritingTabs(from: saved.encodedStorageString)
    XCTAssertEqual(session.writingTabsState.primaryDraftID, primary)
    XCTAssertEqual(session.writingTabsState.secondaryDraftID, comparison)
    XCTAssertEqual(session.writingTabsState.activePane, .comparison)
    XCTAssertEqual(session.selectedDraftID, comparison)
  }

  func testWindowAndTabsRestoreInEitherOrderWithoutChangingActivePane() {
    let primary = UUID()
    let comparison = UUID()
    let saved = WorkspaceWritingTabsState(initialDraftID: primary)
    saved.openInSecondaryPane(comparison, pinPrimary: true)
    for tabsFirst in [false, true] {
      let session = WorkspaceWindowSession(selectedSection: .writing)
      if tabsFirst { session.restoreWritingTabs(from: saved.encodedStorageString) }
      session.restoreStorageIfNeeded(
        windowIDRawValue: UUID().uuidString, selectedSectionRawValue: "writing",
        fallbackSection: .writing, selectedDraftIDRawValue: primary.uuidString)
      if !tabsFirst { session.restoreWritingTabs(from: saved.encodedStorageString) }
      XCTAssertEqual(session.selectedDraftID, comparison)
      XCTAssertEqual(session.writingTabsState.activeDraftID, comparison)
    }
    let empty = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: UUID())
    empty.restoreWritingTabs(from: "")
    empty.restoreStorageIfNeeded(
      windowIDRawValue: UUID().uuidString, selectedSectionRawValue: "writing",
      fallbackSection: .writing, selectedDraftIDRawValue: primary.uuidString)
    XCTAssertEqual(empty.selectedDraftID, primary)
    XCTAssertEqual(empty.writingTabsState.activeDraftID, primary)
  }

  func testEmptyAndMalformedTabSnapshotsRespectRestoreOrder() {
    let primary = UUID()
    let empty = WorkspaceWritingTabsState().encodedStorageString
    for encoded in [empty, "not-json"] {
      for tabsFirst in [false, true] {
        let session = WorkspaceWindowSession(selectedSection: .writing)
        if tabsFirst { session.restoreWritingTabs(from: encoded) }
        session.restoreStorageIfNeeded(
          windowIDRawValue: UUID().uuidString, selectedSectionRawValue: "writing",
          fallbackSection: .writing, selectedDraftIDRawValue: primary.uuidString)
        if !tabsFirst { session.restoreWritingTabs(from: encoded) }
        let expected: UUID? = encoded == empty ? nil : primary
        XCTAssertEqual(session.selectedDraftID, expected)
        XCTAssertEqual(session.writingTabsState.activeDraftID, expected)
      }
    }
  }

  func testRecoveryWindowRemainsOwnedUntilEveryComposerDisappears() {
    let registry = MarkdownFrontMatterRecoveryWindowRegistry()
    let window = UUID()
    let first = UUID()
    let second = UUID()
    registry.register(window, composerID: first)
    registry.register(window, composerID: first)
    registry.register(window, composerID: second)
    registry.unregister(window, composerID: first)
    XCTAssertEqual(registry.activeOwners, [window])
    registry.unregister(window, composerID: first)
    XCTAssertEqual(registry.activeOwners, [window])
    registry.unregister(window, composerID: second)
    XCTAssertTrue(registry.activeOwners.isEmpty)
  }

  func testCompactInspectorRevealIsTransientPerWindow() {
    let first = WorkspaceWindowSession(selectedSection: .writing)
    let second = WorkspaceWindowSession(selectedSection: .writing)
    let storedValues = first.storageValues

    first.revealsInspectorInCompactWorkspace = true
    XCTAssertTrue(first.revealsInspectorInCompactWorkspace)
    XCTAssertFalse(second.revealsInspectorInCompactWorkspace)
    XCTAssertEqual(first.storageValues, storedValues)

    let reopened = WorkspaceWindowSession(selectedSection: .writing)
    _ = reopened.restoreStorageIfNeeded(
      windowIDRawValue: storedValues.windowIDRawValue,
      selectedSectionRawValue: storedValues.selectedSectionRawValue,
      fallbackSection: .writing,
      selectedDraftIDRawValue: storedValues.selectedDraftIDRawValue,
      fallbackDraftID: nil
    )
    XCTAssertFalse(reopened.revealsInspectorInCompactWorkspace)
  }

  func testBodyEditingOnlyCollapsesTheActiveMatchingWindowInspector() {
    let draftID = UUID()
    let active = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: draftID)
    let background = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: draftID)
    active.setKeyWindow(true) { _, _ in }

    active.collapseInspectorForBodyEditing(draftID: UUID())
    XCTAssertFalse(active.isInspectorCollapsedForEditing)
    background.collapseInspectorForBodyEditing(draftID: draftID)
    XCTAssertFalse(background.isInspectorCollapsedForEditing)

    active.collapseInspectorForBodyEditing(draftID: draftID)
    XCTAssertTrue(active.isInspectorCollapsedForEditing)
    active.selectSection(.sync) { _ in }
    XCTAssertFalse(active.isInspectorCollapsedForEditing)
    active.selectSection(.writing) { _ in }
    XCTAssertTrue(active.isInspectorCollapsedForEditing)
    XCTAssertFalse(background.isInspectorCollapsedForEditing)
    active.revealInspectorForUserRequest()
    XCTAssertFalse(active.isInspectorCollapsedForEditing)
    active.collapseInspectorForBodyEditing(draftID: draftID)
    XCTAssertFalse(active.isInspectorCollapsedForEditing)
  }

  func testExplicitInspectorRevealSurvivesEditingInEveryTabAndLayoutPerWindow() {
    let draftID = UUID()
    for isCompact in [false, true] {
      for tab in WorkspaceInspectorTab.allCases {
        let session = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: draftID)
        let other = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: draftID)
        session.setKeyWindow(true) { _, _ in }
        session.inspectorTab = tab
        session.revealsInspectorInCompactWorkspace = isCompact
        session.revealInspectorForUserRequest()

        session.collapseInspectorForBodyEditing(draftID: draftID)
        XCTAssertFalse(session.isInspectorCollapsedForEditing)
        XCTAssertEqual(session.inspectorTab, tab)
        XCTAssertEqual(session.revealsInspectorInCompactWorkspace, isCompact)

        session.selectSection(.sync) { _ in }
        session.selectSection(.writing) { _ in }
        session.collapseInspectorForBodyEditing(draftID: draftID)
        XCTAssertFalse(session.isInspectorCollapsedForEditing)

        session.setKeyWindow(false) { _, _ in }
        other.setKeyWindow(true) { _, _ in }
        other.collapseInspectorForBodyEditing(draftID: draftID)
        XCTAssertTrue(other.isInspectorCollapsedForEditing)
        XCTAssertFalse(session.isInspectorCollapsedForEditing)
      }
    }
  }

  func testNonWritingEditorCannotCollapseWorkspaceInspector() {
    let draftID = UUID()
    let session = WorkspaceWindowSession(selectedSection: .sync, selectedDraftID: draftID)
    session.setKeyWindow(true) { _, _ in }
    session.collapseInspectorForBodyEditing(draftID: draftID)
    XCTAssertFalse(session.isInspectorCollapsedForEditing)
  }

  func testEditorHistoryKeepsItsArticleWhenAnotherWindowChangesSharedSelection() {
    let store = makeHistoryStore()
    let first = ArticleDraft(siteProfileID: store.activeProfileID, title: "窗口 A")
    let second = ArticleDraft(siteProfileID: store.activeProfileID, title: "窗口 B")
    store.setDrafts([first, second])
    XCTAssertTrue(store.createManualVersion(for: first.id))
    XCTAssertTrue(store.createManualVersion(for: second.id))
    let history = DraftLifecycleCenterView(
      store: store, presentation: .articleHistory(draftID: first.id))

    store.selectDraft(second.id)
    XCTAssertEqual(history.selectedDraft?.id, first.id)
    XCTAssertEqual(history.selectedDraftVersions.map(\.draftID), [first.id])

    store.setSelectedDraftID(nil)
    XCTAssertEqual(history.selectedDraft?.id, first.id)
    XCTAssertEqual(history.selectedDraftVersions.map(\.draftID), [first.id])
  }

  func testMissingEditorArticleDoesNotFallBackToAnotherSelectedArticle() {
    let store = makeHistoryStore()
    let remaining = ArticleDraft(siteProfileID: store.activeProfileID, title: "其他文章")
    store.setDrafts([remaining])
    store.selectDraft(remaining.id)
    let history = DraftLifecycleCenterView(
      store: store, presentation: .articleHistory(draftID: UUID()))

    XCTAssertNil(history.selectedDraft)
    XCTAssertTrue(history.selectedDraftVersions.isEmpty)
  }

  func testExistingLifecycleEntryContinuesFollowingSharedSelectionAndEmptyState() {
    let store = makeHistoryStore()
    let draft = ArticleDraft(siteProfileID: store.activeProfileID, title: "原入口")
    store.setDrafts([draft])
    store.selectDraft(draft.id)
    XCTAssertTrue(store.createManualVersion(for: draft.id))
    let history = DraftLifecycleCenterView(store: store, presentation: .embedded)
    XCTAssertEqual(history.selectedDraft?.id, draft.id)
    XCTAssertEqual(history.selectedDraftVersions.map(\.draftID), [draft.id])

    store.setSelectedDraftID(nil)
    XCTAssertEqual(history.selectedDraft?.id, draft.id)
    XCTAssertTrue(history.selectedDraftVersions.isEmpty)

    store.setDrafts([])
    store.setSelectedDraftID(nil)
    XCTAssertNil(history.selectedDraft)
    XCTAssertTrue(history.selectedDraftVersions.isEmpty)
  }

  private func makeHistoryStore() -> WorkbenchStore {
    WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: FileManager.default.temporaryDirectory
          .appendingPathComponent("draft-history-scope-\(UUID().uuidString).json")
      ),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
  }

  func testWritingListRestorationKeepsFiltersAndFolderExpansionPerWindow() {
    let firstListState = WritingListWindowPresentationState()
    let secondListState = WritingListWindowPresentationState()
    let first = WorkspaceWindowSession(
      selectedSection: .writing,
      writingListState: firstListState
    )
    let second = WorkspaceWindowSession(
      selectedSection: .writing,
      writingListState: secondListState
    )

    _ = first.writingListState.restoreStorageIfNeeded(
      searchText: "发布计划",
      filterRawValue: DraftListFilter.ready.rawValue,
      displayModeRawValue: WritingDraftListDisplayMode.folders.rawValue,
      sortOrderRawValue: WritingDraftSortOrder.titleAscending.rawValue,
      expandedFolderIDsData: "[\"posts\",\"posts/2026\"]"
    )
    _ = second.writingListState.restoreStorageIfNeeded(
      searchText: "",
      filterRawValue: DraftListFilter.privateArticles.rawValue,
      displayModeRawValue: WritingDraftListDisplayMode.flat.rawValue,
      sortOrderRawValue: WritingDraftSortOrder.updatedNewest.rawValue,
      expandedFolderIDsData: "[\"private\"]"
    )

    XCTAssertEqual(first.writingListState.searchText, "发布计划")
    XCTAssertEqual(first.writingListState.filter, .ready)
    XCTAssertEqual(first.writingListState.displayMode, .folders)
    XCTAssertEqual(first.writingListState.sortOrder, .titleAscending)
    XCTAssertEqual(first.writingListState.userExpandedFolderIDs, ["posts", "posts/2026"])
    XCTAssertTrue(first.writingListState.hasPersistedFolderExpansion)
    XCTAssertEqual(second.writingListState.filter, .privateArticles)
    XCTAssertEqual(second.writingListState.userExpandedFolderIDs, ["private"])
  }

  func testWritingListRestorationRejectsInvalidLegacyValuesWithoutOverwritingLaterState() {
    let state = WritingListWindowPresentationState()
    _ = state.restoreStorageIfNeeded(
      searchText: "保留查询",
      filterRawValue: "retired-filter",
      displayModeRawValue: "retired-display",
      sortOrderRawValue: "retired-sort",
      expandedFolderIDsData: "not-json"
    )
    _ = state.restoreStorageIfNeeded(
      searchText: "不应覆盖",
      filterRawValue: DraftListFilter.ready.rawValue,
      displayModeRawValue: WritingDraftListDisplayMode.folders.rawValue,
      sortOrderRawValue: WritingDraftSortOrder.titleAscending.rawValue,
      expandedFolderIDsData: "[\"later\"]"
    )

    XCTAssertEqual(state.searchText, "保留查询")
    XCTAssertEqual(state.filter, .all)
    XCTAssertEqual(state.displayMode, .flat)
    XCTAssertEqual(state.sortOrder, .updatedNewest)
    XCTAssertTrue(state.userExpandedFolderIDs.isEmpty)
    XCTAssertFalse(state.hasPersistedFolderExpansion)
    XCTAssertEqual(state.restorationRevision, 1)
  }

  func testWritingListPresentationStateTracksFineGrainedObservation() {
    let state = WritingListWindowPresentationState()
    let searchChanged = OSAllocatedUnfairLock(initialState: false)
    let displayModeChanged = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
      _ = state.searchText
    } onChange: {
      searchChanged.withLock { $0 = true }
    }
    withObservationTracking {
      _ = state.displayMode
    } onChange: {
      displayModeChanged.withLock { $0 = true }
    }

    state.searchText = "Swift"
    XCTAssertTrue(searchChanged.withLock { $0 })
    XCTAssertFalse(displayModeChanged.withLock { $0 })

    state.displayMode = .folders
    XCTAssertTrue(displayModeChanged.withLock { $0 })
  }

  func testRestoresStableWindowIdentityAndSectionFromSceneStorage() throws {
    let expectedWindowID = UUID()
    let expectedDraftID = UUID()
    let session = WorkspaceWindowSession(selectedSection: .writing)

    let restored = session.restoreStorageIfNeeded(
      windowIDRawValue: expectedWindowID.uuidString,
      selectedSectionRawValue: WorkspaceSection.library.rawValue,
      fallbackSection: .writing,
      selectedDraftIDRawValue: expectedDraftID.uuidString
    )

    XCTAssertEqual(session.windowID, expectedWindowID)
    XCTAssertEqual(session.selectedSection, .library)
    XCTAssertEqual(session.selectedDraftID, expectedDraftID)
    XCTAssertEqual(restored.windowIDRawValue, expectedWindowID.uuidString)
    XCTAssertEqual(restored.selectedSectionRawValue, WorkspaceSection.library.rawValue)
    XCTAssertEqual(restored.selectedDraftIDRawValue, expectedDraftID.uuidString)
  }

  func testRetiredSiteStarterSceneStorageFallsBackToRepositoryWorkspace() {
    let session = WorkspaceWindowSession(selectedSection: .writing)

    let restored = session.restoreStorageIfNeeded(
      windowIDRawValue: UUID().uuidString,
      selectedSectionRawValue: "siteStarter",
      fallbackSection: .sync
    )

    XCTAssertEqual(session.selectedSection, .sync)
    XCTAssertEqual(restored.selectedSectionRawValue, WorkspaceSection.sync.rawValue)
  }

  func testInvalidSceneStorageFallsBackWithoutReplacingGeneratedIdentityLater() {
    let generatedWindowID = UUID()
    let session = WorkspaceWindowSession(
      windowID: generatedWindowID,
      selectedSection: .writing
    )

    let restored = session.restoreStorageIfNeeded(
      windowIDRawValue: "not-a-uuid",
      selectedSectionRawValue: "retired-section",
      fallbackSection: .rss
    )
    _ = session.restoreStorageIfNeeded(
      windowIDRawValue: UUID().uuidString,
      selectedSectionRawValue: WorkspaceSection.sync.rawValue,
      fallbackSection: .writing
    )

    XCTAssertEqual(session.windowID, generatedWindowID)
    XCTAssertEqual(session.selectedSection, .rss)
    XCTAssertEqual(restored.windowIDRawValue, generatedWindowID.uuidString)
  }

  func testOnlyKeyWindowReceivesSharedChangesAndReactivatesItsOwnSection() {
    let first = WorkspaceWindowSession(selectedSection: .writing)
    let second = WorkspaceWindowSession(selectedSection: .library)
    var sharedSection = WorkspaceSection.writing

    first.setKeyWindow(true) { section, _ in sharedSection = section }
    first.selectSection(.sync) { sharedSection = $0 }
    second.receiveSharedSection(sharedSection)

    XCTAssertEqual(first.selectedSection, .sync)
    XCTAssertEqual(second.selectedSection, .library)
    XCTAssertEqual(sharedSection, .sync)

    first.setKeyWindow(false) { section, _ in sharedSection = section }
    second.setKeyWindow(true) { section, _ in sharedSection = section }

    XCTAssertEqual(sharedSection, .library)
    XCTAssertEqual(first.selectedSection, .sync)
    XCTAssertEqual(second.selectedSection, .library)

    first.receiveSharedSection(.contentHealth)
    second.receiveSharedSection(.contentHealth)

    XCTAssertEqual(first.selectedSection, .sync)
    XCTAssertEqual(second.selectedSection, .contentHealth)
  }

  func testInactiveSelectionWaitsUntilWindowBecomesKeyBeforeActivation() {
    let session = WorkspaceWindowSession(selectedSection: .writing)
    var activations: [WorkspaceSection] = []

    session.selectSection(.images) { activations.append($0) }
    XCTAssertTrue(activations.isEmpty)

    session.setKeyWindow(true) { section, _ in activations.append(section) }
    XCTAssertEqual(activations, [.images])
  }

  func testInactiveDraftSelectionWaitsUntilWindowBecomesKeyBeforeActivation() {
    let draftID = UUID()
    let session = WorkspaceWindowSession(selectedSection: .writing)
    var activations: [UUID?] = []

    session.selectDraft(draftID) { activations.append($0) }

    XCTAssertEqual(session.selectedDraftID, draftID)
    XCTAssertTrue(activations.isEmpty)

    session.setKeyWindow(true) { _, selectedDraftID in
      activations.append(selectedDraftID)
    }

    XCTAssertEqual(activations, [draftID])
  }

  func testPaletteCreatedDraftRemainsThePresentingWindowIntentAfterSheetDismissal() {
    let originalDraftID = UUID()
    let createdDraftID = UUID()
    let secondDraftID = UUID()
    let first = WorkspaceWindowSession(
      selectedSection: .writing,
      selectedDraftID: originalDraftID
    )
    let second = WorkspaceWindowSession(
      selectedSection: .writing,
      selectedDraftID: secondDraftID
    )
    var activatedByFirst: (WorkspaceSection, UUID?)?

    first.setKeyWindow(false) { _, _ in }
    // This is the sheet path used by WorkspaceCommandPalette after
    // createDraft() has updated the shared compatibility Store.
    first.selectContext(section: .writing, draftID: createdDraftID) { _, _ in
      XCTFail("A sheet-presenting non-key window must not activate the shared Store early.")
    }
    second.setKeyWindow(true) { _, _ in }

    first.setKeyWindow(true) { section, draftID in
      activatedByFirst = (section, draftID)
    }

    XCTAssertEqual(first.selectedDraftID, createdDraftID)
    XCTAssertEqual(second.selectedDraftID, secondDraftID)
    XCTAssertEqual(activatedByFirst?.0, .writing)
    XCTAssertEqual(activatedByFirst?.1, createdDraftID)
  }

  func testSheetSearchFocusIsDeliveredOnlyOnceToItsPresentingWindow() {
    let delivery = WorkspaceEditorFocusRequestDelivery()
    let targetDraftID = UUID()
    let requestID = UUID()
    let presenting = WorkspaceWindowSession(
      selectedSection: .writing,
      selectedDraftID: UUID(),
      editorFocusRequestDelivery: delivery
    )
    let otherWindow = WorkspaceWindowSession(
      selectedSection: .writing,
      selectedDraftID: targetDraftID,
      editorFocusRequestDelivery: delivery
    )
    var restoredContext: (WorkspaceSection, UUID?)?

    // Full-text search updates the presenting window before it creates the
    // shared request, while the sheet has made that window non-key.
    presenting.selectContext(section: .writing, draftID: targetDraftID) { _, _ in
      XCTFail("The sheet-presenting window is not key yet.")
    }
    presenting.registerEditorFocusRequest(requestID)

    otherWindow.setKeyWindow(true) { _, _ in }
    XCTAssertFalse(
      otherWindow.consumeEditorFocusRequest(requestID),
      "Another key window on the same draft must not steal the request."
    )

    presenting.setKeyWindow(true) { section, draftID in
      restoredContext = (section, draftID)
    }
    XCTAssertEqual(restoredContext?.0, .writing)
    XCTAssertEqual(restoredContext?.1, targetDraftID)
    XCTAssertTrue(presenting.consumeEditorFocusRequest(requestID))
    XCTAssertFalse(
      presenting.consumeEditorFocusRequest(requestID),
      "Re-mounting the presenting editor must not restore an old selection."
    )
    XCTAssertFalse(otherWindow.consumeEditorFocusRequest(requestID))
  }

  func testLegacyFocusRequestCanRetryWhenItsEditorBecomesKey() {
    let delivery = WorkspaceEditorFocusRequestDelivery()
    let requestID = UUID()
    let session = WorkspaceWindowSession(
      selectedSection: .writing,
      editorFocusRequestDelivery: delivery
    )

    XCTAssertFalse(
      session.consumeEditorFocusRequest(requestID),
      "A legacy request must remain available while its editor is behind a sheet."
    )
    session.setKeyWindow(true) { _, _ in }
    XCTAssertTrue(session.consumeEditorFocusRequest(requestID))
    XCTAssertFalse(
      session.consumeEditorFocusRequest(requestID),
      "The retry consumes the request exactly once."
    )
  }

  func testFocusRequestDeliveryLedgerRetainsAtMost128Entries() {
    let delivery = WorkspaceEditorFocusRequestDelivery()
    let session = WorkspaceWindowSession(
      selectedSection: .writing,
      editorFocusRequestDelivery: delivery
    )

    for _ in 0...128 {
      session.registerEditorFocusRequest(UUID())
    }

    XCTAssertEqual(delivery.entryCount, 128)
  }

  func testContextSelectionActivatesSectionAndDraftAtomicallyForKeyWindow() {
    let draftID = UUID()
    let session = WorkspaceWindowSession(selectedSection: .writing)
    var activations: [(WorkspaceSection, UUID?)] = []

    session.setKeyWindow(true) { section, selectedDraftID in
      activations.append((section, selectedDraftID))
    }
    session.selectContext(
      section: .sync,
      draftID: draftID
    ) { section, selectedDraftID in
      activations.append((section, selectedDraftID))
    }

    XCTAssertEqual(session.selectedSection, .sync)
    XCTAssertEqual(session.selectedDraftID, draftID)
    XCTAssertEqual(activations.count, 2)
    XCTAssertEqual(activations.last?.0, .sync)
    XCTAssertEqual(activations.last?.1, draftID)
  }

  func testKeyWindowsRememberIndependentDraftsAndReactivateTheirOwnContext() {
    let draftA = UUID()
    let draftB = UUID()
    let first = WorkspaceWindowSession(
      selectedSection: .writing,
      selectedDraftID: draftA
    )
    let second = WorkspaceWindowSession(
      selectedSection: .writing,
      selectedDraftID: draftB
    )
    var sharedDraftID: UUID?

    first.setKeyWindow(true) { _, draftID in sharedDraftID = draftID }
    second.receiveSharedDraft(sharedDraftID)
    XCTAssertEqual(sharedDraftID, draftA)
    XCTAssertEqual(second.selectedDraftID, draftB)

    first.setKeyWindow(false) { _, draftID in sharedDraftID = draftID }
    second.setKeyWindow(true) { _, draftID in sharedDraftID = draftID }
    XCTAssertEqual(sharedDraftID, draftB)
    XCTAssertEqual(first.selectedDraftID, draftA)
  }

  func testDeletedRememberedDraftFallsBackBeforeWindowActivation() {
    let deletedDraftID = UUID()
    let fallbackDraftID = UUID()
    let session = WorkspaceWindowSession(
      selectedSection: .writing,
      selectedDraftID: deletedDraftID
    )
    var activatedDraftID: UUID?

    session.reconcileDraftSelection(
      validDraftIDs: [fallbackDraftID],
      fallbackDraftID: fallbackDraftID
    )
    session.setKeyWindow(true) { _, draftID in activatedDraftID = draftID }

    XCTAssertEqual(session.selectedDraftID, fallbackDraftID)
    XCTAssertEqual(activatedDraftID, fallbackDraftID)
  }

  func testUnifiedInspectorTabSelectionIsWindowLocalAndKeepsDraftIdentity() {
    let firstID = UUID()
    let secondID = UUID()
    let first = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: firstID)
    let second = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: secondID)
    first.inspectorTab = .assistant
    second.inspectorTab = .publish
    XCTAssertEqual(first.inspectorTab, .assistant)
    XCTAssertEqual(second.inspectorTab, .publish)
    first.closeAssistantInspector()
    XCTAssertEqual(first.inspectorTab, .information)
    second.closeAssistantInspector()
    XCTAssertEqual(second.inspectorTab, .publish)
    XCTAssertEqual(first.selectedDraftID, firstID)
    XCTAssertEqual(second.selectedDraftID, secondID)
    XCTAssertEqual(first.storageValues.selectedDraftIDRawValue, firstID.uuidString)
  }

  func testImageFocusRevealsInformationOnlyForTheOwningActiveWindow() {
    let draftID = UUID()
    let window = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: draftID)
    window.setKeyWindow(true) { _, _ in }
    let request = ImageInspectorFocusRequest(draftID: draftID, attachmentID: UUID())
    for tab in [WorkspaceInspectorTab.assistant, .publish] {
      window.inspectorTab = tab
      XCTAssertTrue(window.revealImageInspector(for: request))
      XCTAssertEqual(window.inspectorTab, .information)
    }
    window.inspectorTab = .publish
    XCTAssertFalse(
      window.revealImageInspector(
        for: ImageInspectorFocusRequest(
          draftID: UUID(), attachmentID: UUID()
        )))
    XCTAssertEqual(window.inspectorTab, .publish)
    window.setKeyWindow(false) { _, _ in }
    XCTAssertFalse(window.revealImageInspector(for: request))
    XCTAssertEqual(window.inspectorTab, .publish)
  }

  func testSiteIssueSelectionIsIndependentInEachWindow() {
    let first = WorkspaceWindowSession(selectedSection: .contentHealth)
    let second = WorkspaceWindowSession(selectedSection: .contentHealth)
    let issue = ContentHealthIssueSelection(
      id: "error:title", section: .errors, title: "Missing title", detail: "Add title",
      subgroup: nil, articles: [], siteIssues: [], maintenanceItems: []
    )
    first.selectedContentHealthIssue = issue
    XCTAssertEqual(first.selectedContentHealthIssue?.id, issue.id)
    XCTAssertNil(second.selectedContentHealthIssue)
    second.inspectorTab = .assistant
    XCTAssertEqual(first.selectedContentHealthIssue?.id, issue.id)
  }

  func testAIInspectorDraftResolverKeepsEachWindowSelectionIndependent() {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: FileManager.default.temporaryDirectory
          .appendingPathComponent("window-inspector-\(UUID().uuidString).json")
      ),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let first = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "窗口 A",
      slug: "window-a"
    )
    let second = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "窗口 B",
      slug: "window-b"
    )
    store.setDrafts([first, second])
    store.selectDraft(second.id)

    XCTAssertEqual(
      AIChatInspectorDraftResolver.resolve(
        selectedDraftID: first.id,
        usesWindowDraftSelection: true,
        ai: store.ai
      )?.id,
      first.id
    )
    XCTAssertEqual(
      AIChatInspectorDraftResolver.resolve(
        selectedDraftID: second.id,
        usesWindowDraftSelection: true,
        ai: store.ai
      )?.id,
      second.id
    )
    XCTAssertNil(
      AIChatInspectorDraftResolver.resolve(
        selectedDraftID: nil,
        usesWindowDraftSelection: true,
        ai: store.ai
      )
    )
  }

  func testGeneralInspectorCanPresentWithoutAnyWindowOrSharedDraftSelection() {
    XCTAssertTrue(
      AIChatInspectorContextPresentationPolicy.canPresentConversation(
        mode: .general,
        hasDraft: false
      )
    )
    XCTAssertFalse(
      AIChatInspectorContextPresentationPolicy.canPresentConversation(
        mode: .site,
        hasDraft: false
      )
    )
  }

  func testGeneralInspectorStateKeepsHistoryWhenWindowAndSharedDraftSelectionsAreNil() {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: FileManager.default.temporaryDirectory
          .appendingPathComponent("general-inspector-state-\(UUID().uuidString).json")
      ),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    store.setDrafts([])
    store.setSelectedDraftID(nil)
    XCTAssertNil(store.selectedDraftID)
    XCTAssertNil(store.ai.selectedChatDraft)
    store.setAIChatContextMode(.general)

    let conversation = AIConversation(
      scope: .general,
      connectionProfileID: store.activeAIConnectionProfile.id,
      messages: [
        AIPublishingChatMessage(role: .user, content: "没有文章时仍可提问", contextMode: .general),
        AIPublishingChatMessage(role: .assistant, content: "通用历史仍会显示", contextMode: .general),
      ]
    )
    store.aiStore.aiConversations = [conversation]
    store.aiStore.activeAIConversationIDsByScope = [
      AIConversationScope.general.storageKey: conversation.id
    ]

    let inspector = AIChatContextInspectorView(
      store: store,
      selectedDraftID: nil,
      usesWindowDraftSelection: true,
      surfaceState: .constant(
        AIChatSurfaceState(surface: .inspector, selectedConversationID: conversation.id)
      ),
      operationSession: AIChatSurfaceOperationSession()
    )

    XCTAssertNil(inspector.inspectorDraft)
    XCTAssertNil(inspector.state.conversation?.draft)
    XCTAssertEqual(
      inspector.state.conversation?.messages.map(\.content),
      ["没有文章时仍可提问", "通用历史仍会显示"]
    )
  }
}

@MainActor
final class WorkspaceModuleRoutingTests: XCTestCase {
  private let disabled = WorkspaceModuleVisibility(
    rssEnabled: false, libraryEnabled: false, imagesEnabled: false
  )

  func testRestorationNeverReopensDisabledModulesAndPreservesDraft() {
    for section in [WorkspaceSection.rss, .library, .images] {
      let draftID = UUID()
      let session = WorkspaceWindowSession(
        selectedSection: section, selectedDraftID: draftID, moduleVisibility: disabled
      )
      XCTAssertEqual(session.selectedSection, .writing)

      let values = session.restoreStorageIfNeeded(
        windowIDRawValue: "",
        selectedSectionRawValue: section.rawValue,
        fallbackSection: section,
        selectedDraftIDRawValue: draftID.uuidString
      )
      XCTAssertEqual(values.selectedSectionRawValue, "writing")
      XCTAssertEqual(session.selectedDraftID, draftID)
    }
  }

  func testDisablingActiveModuleFallsBackWithoutChangingDraftOrStealingWindowFocus() {
    let draftID = UUID()
    let active = WorkspaceWindowSession(selectedSection: .rss, selectedDraftID: draftID)
    let inactive = WorkspaceWindowSession(selectedSection: .library, selectedDraftID: draftID)
    active.setKeyWindow(true) { _, _ in }
    var sharedSelections: [WorkspaceSection] = []

    active.updateModuleVisibility(disabled) { sharedSelections.append($0) }
    inactive.updateModuleVisibility(disabled) { _ in
      XCTFail("Inactive windows must not change the shared command context")
    }

    XCTAssertEqual(sharedSelections, [.writing])
    XCTAssertEqual(active.selectedSection, .writing)
    XCTAssertEqual(inactive.selectedSection, .writing)
    XCTAssertEqual(active.selectedDraftID, draftID)
    XCTAssertEqual(inactive.selectedDraftID, draftID)
    XCTAssertTrue(active.isKeyWindow)
    XCTAssertFalse(inactive.isKeyWindow)
  }

  func testLegacyCommandsAndDeferredNavigationCannotSelectDisabledModule() {
    let session = WorkspaceWindowSession(selectedSection: .sync, moduleVisibility: disabled)
    session.setKeyWindow(true) { _, _ in }
    var routedSections: [WorkspaceSection] = []
    session.selectSection(.rss) { routedSections.append($0) }
    session.receiveSharedSection(.library)
    let draftID = UUID()
    session.selectContext(section: .images, draftID: draftID) { section, selectedDraftID in
      routedSections.append(section)
      XCTAssertEqual(selectedDraftID, draftID)
    }
    XCTAssertEqual(routedSections, [.writing, .writing])
    XCTAssertEqual(session.selectedSection, .writing)
    XCTAssertEqual(session.selectedDraftID, draftID)

    session.updateModuleVisibility(.init()) { _ in
      XCTFail("Re-enabling a module must not navigate away from the current page")
    }
    session.selectSection(.library) { routedSections.append($0) }
    XCTAssertEqual(session.selectedSection, .library)
    XCTAssertEqual(routedSections.last, .library)
  }

  func testHiddenRSSSettingsRouteToModuleSwitchesWhileBackupRemainsAvailable() {
    XCTAssertEqual(disabled.resolvedSettingsRoute(.tab(.rss)), .subsection(.appearanceModules))
    XCTAssertEqual(
      disabled.resolvedSettingsRoute(.subsection(.rssRefresh)), .subsection(.appearanceModules)
    )
    XCTAssertEqual(disabled.resolvedSettingsRoute(.tab(.dataManagement)), .tab(.dataManagement))
    XCTAssertTrue(disabled.allowsSettingsTab(.appearance))
  }

  func testWindowSessionCoordinatesWritingTabsAndLinkedTranslationSplitComparison() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "WindowSessionTabs-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var sourceDraft = try XCTUnwrap(store.selectedDraft)
    sourceDraft.title = "中文原稿"
    sourceDraft.bodyMarkdown = "第一段正文。"
    sourceDraft.translationKey = "series-post-01"
    XCTAssertTrue(store.updateDraftFromEditor(sourceDraft))

    let secondDraftID = store.createDraftWithoutChangingSelection()
    var translatedDraft = try XCTUnwrap(store.draft(for: secondDraftID))
    translatedDraft.title = "English Edition"
    translatedDraft.bodyMarkdown = "Paragraph one."
    translatedDraft.translationKey = "series-post-01"
    XCTAssertTrue(store.updateDraftFromEditor(translatedDraft))

    let session = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: sourceDraft.id)
    session.setKeyWindow(true) { _, _ in }

    var activatedIDs: [UUID?] = []
    session.openDraftInTab(sourceDraft.id, pinned: true) { _, activeID in
      activatedIDs.append(activeID)
    }
    XCTAssertTrue(session.writingTabsState.isPinned(sourceDraft.id))
    XCTAssertEqual(activatedIDs.last, sourceDraft.id)

    let sectionView = TranslationCreationSection(draft: sourceDraft, store: store)
      .environment(\.workspaceWindowSession, session)
    let fixture = EditorAccessibilityFixture(sectionView, width: 360, height: 220)
    defer { fixture.tearDown() }

    let splitButtonID = "translation-open-split-\(translatedDraft.id.uuidString)"
    try await fixture.wait {
      fixture.element(identifier: splitButtonID) != nil
    }
    try fixture.press(identifier: splitButtonID)

    XCTAssertTrue(session.writingTabsState.isSplitActive)
    XCTAssertEqual(session.writingTabsState.primaryDraftID, sourceDraft.id)
    XCTAssertEqual(session.writingTabsState.secondaryDraftID, translatedDraft.id)
    XCTAssertEqual(session.selectedDraftID, translatedDraft.id)

    session.writingTabsState.setActivePane(.primary)
    session.synchronizeActiveTabSelection { activatedIDs.append($0) }
    XCTAssertEqual(session.selectedDraftID, sourceDraft.id)
  }

}
