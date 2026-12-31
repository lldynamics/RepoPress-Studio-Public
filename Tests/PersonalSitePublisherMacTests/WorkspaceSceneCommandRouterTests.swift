import Combine
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class WorkspaceSceneCommandRouterTests: XCTestCase {
  func testShortcutConfirmationCannotReplaceOrConsumeAnotherRequest() async throws {
    let center = ShortcutExecutionPromptCenter()
    let body = "Body " + String(repeating: "x", count: 500)
    center.requestConfirmation(.quickNote(text: body, title: "Title", isPrivate: true))
    let original = try XCTUnwrap(center.ticket)
    XCTAssertTrue(original.request.message.contains(String(localized: "私密")))
    XCTAssertTrue(original.request.message.contains("Title"))
    XCTAssertTrue(original.request.message.contains("Body"))
    XCTAssertTrue(original.request.message.hasSuffix("…"))
    center.requestConfirmation(.newArticle)
    for _ in 0..<7 { center.requestConfirmation(.newArticle) }
    XCTAssertNotNil(center.pendingAlert)
    XCTAssertEqual(center.ticket?.id, original.id)
    guard case .quickNote(let saved, _, true) = center.finish(original.id) else {
      return XCTFail("Expected the original note")
    }
    XCTAssertEqual(saved, body)
    XCTAssertNil(center.finish(original.id))
    for _ in 0..<7 {
      for _ in 0..<100 where center.ticket == nil { await Task.yield() }
      let next = try XCTUnwrap(center.ticket)
      XCTAssertNil(center.finish(original.id))
      guard case .newArticle = center.finish(next.id) else {
        return XCTFail("Expected the queued article")
      }
    }
    await Task.yield()
    XCTAssertNil(center.ticket)
  }

  func testCoalescesMultiplePresentationChangesIntoOneDefaultRunLoopNotification() {
    let router = WorkspaceSceneCommandRouter()
    var notificationCount = 0
    let cancellable = router.objectWillChange.sink {
      notificationCount += 1
    }

    router.registerWritingDrafts(makeWritingDraftActions(), owner: UUID())
    router.registerKnowledgeLibrary(makeKnowledgeLibraryActions(), owner: UUID())
    router.registerRSSReader(makeRSSActions(canActOnArticle: true), owner: UUID())

    drainDefaultRunLoop()

    XCTAssertEqual(notificationCount, 1)
    withExtendedLifetime(cancellable) {}
  }

  func testEquivalentPresentationUsesLatestActionWithoutRepublishing() {
    let router = WorkspaceSceneCommandRouter()
    let owner = UUID()
    let draftID = UUID()
    var invokedAction = 0
    var notificationCount = 0
    let cancellable = router.objectWillChange.sink {
      notificationCount += 1
    }

    router.registerMarkdownEditor(
      makeMarkdownActions(draftID: draftID) { invokedAction = 1 },
      owner: owner
    )
    drainDefaultRunLoop()
    XCTAssertEqual(notificationCount, 1)

    router.registerMarkdownEditor(
      makeMarkdownActions(draftID: draftID) { invokedAction = 2 },
      owner: owner
    )
    drainDefaultRunLoop()

    router.markdownEditorCommandActions?.showFindReplace()
    XCTAssertEqual(invokedAction, 2)
    XCTAssertEqual(notificationCount, 1)
    withExtendedLifetime(cancellable) {}
  }

  func testStaleOwnerCannotUnregisterNewerContext() {
    let router = WorkspaceSceneCommandRouter()
    let staleOwner = UUID()
    let currentOwner = UUID()
    let currentDraftID = UUID()
    var notificationCount = 0
    let cancellable = router.objectWillChange.sink {
      notificationCount += 1
    }

    router.registerMarkdownEditor(
      makeMarkdownActions(draftID: currentDraftID) {},
      owner: staleOwner
    )
    drainDefaultRunLoop()
    XCTAssertEqual(notificationCount, 1)

    router.registerMarkdownEditor(
      makeMarkdownActions(draftID: currentDraftID) {},
      owner: currentOwner
    )
    drainDefaultRunLoop()
    XCTAssertEqual(notificationCount, 2)

    router.unregisterMarkdownEditor(owner: staleOwner)
    XCTAssertEqual(router.markdownEditorCommandActions?.draftID, currentDraftID)
    drainDefaultRunLoop()
    XCTAssertEqual(notificationCount, 2)

    router.unregisterMarkdownEditor(owner: currentOwner)
    XCTAssertNil(router.markdownEditorCommandActions)
    drainDefaultRunLoop()
    XCTAssertEqual(notificationCount, 3)
    withExtendedLifetime(cancellable) {}
  }

  func testLatestMarkdownContextProvidesExternalBrowserPreviewAction() {
    let router = WorkspaceSceneCommandRouter()
    let owner = UUID()
    var invocationCount = 0

    router.registerMarkdownEditor(
      makeMarkdownActions(
        draftID: UUID(),
        showFindReplace: {},
        openExternalBrowserPreview: { invocationCount += 1 }
      ),
      owner: owner
    )

    router.markdownEditorCommandActions?.openExternalBrowserPreview()

    XCTAssertEqual(invocationCount, 1)
  }

  func testClearAllReleasesRootAndContextActions() {
    let router = WorkspaceSceneCommandRouter()
    router.updateRoot(
      publishCommandAction: PublishCommandAction(publishAll: {}),
      localSitePreviewCommandAction: LocalSitePreviewCommandAction {},
      workspaceCommandPaletteAction: WorkspaceCommandPaletteAction(
        open: {},
        openMaintenance: {},
        openReleaseHistory: {}
      ),
      workspaceFirstRunSetupCommandAction: WorkspaceFirstRunSetupCommandAction(open: {}),
      settingsWorkspaceCommandAction: SettingsWorkspaceCommandAction(
        open: { _ in }
      ),
      draftFullTextSearchAction: DraftFullTextSearchAction(open: {}),
      workspaceFocusModeCommandAction: WorkspaceFocusModeCommandAction(
        isActive: false,
        canToggle: true,
        toggle: {}
      ),
      workspaceInspectorCommandAction: WorkspaceInspectorCommandAction(
        isPresented: true,
        canToggle: true,
        toggle: {}
      ),
      showTaskCenter: {},
    )
    router.registerMarkdownEditor(
      makeMarkdownActions(draftID: UUID()) {},
      owner: UUID()
    )
    router.registerKnowledgeLibrary(makeKnowledgeLibraryActions(), owner: UUID())

    router.clearAll()

    XCTAssertNil(router.publishCommandAction)
    XCTAssertNil(router.localSitePreviewCommandAction)
    XCTAssertNil(router.workspaceCommandPaletteAction)
    XCTAssertNil(router.workspaceFirstRunSetupCommandAction)
    XCTAssertNil(router.settingsWorkspaceCommandAction)
    XCTAssertNil(router.draftFullTextSearchAction)
    XCTAssertNil(router.workspaceFocusModeCommandAction)
    XCTAssertNil(router.workspaceInspectorCommandAction)
    XCTAssertNil(router.showTaskCenter)
    XCTAssertNil(router.markdownEditorCommandActions)
    XCTAssertNil(router.knowledgeLibraryCommandActions)
  }

  func testTaskCenterActionBelongsToEachRouterInstanceAndIsCleared() {
    let firstRouter = WorkspaceSceneCommandRouter()
    let secondRouter = WorkspaceSceneCommandRouter()
    var firstInvocationCount = 0
    var secondInvocationCount = 0

    firstRouter.updateRoot(
      publishCommandAction: PublishCommandAction(publishAll: {}),
      localSitePreviewCommandAction: LocalSitePreviewCommandAction {},
      workspaceCommandPaletteAction: WorkspaceCommandPaletteAction(
        open: {}, openMaintenance: {}, openReleaseHistory: {}
      ),
      workspaceFirstRunSetupCommandAction: WorkspaceFirstRunSetupCommandAction(open: {}),
      settingsWorkspaceCommandAction: SettingsWorkspaceCommandAction(open: { _ in }),
      draftFullTextSearchAction: DraftFullTextSearchAction(open: {}),
      workspaceFocusModeCommandAction: WorkspaceFocusModeCommandAction(
        isActive: false, canToggle: true, toggle: {}
      ),
      workspaceInspectorCommandAction: WorkspaceInspectorCommandAction(
        isPresented: false, canToggle: true, toggle: {}
      ),
      showTaskCenter: { firstInvocationCount += 1 }
    )
    secondRouter.updateRoot(
      publishCommandAction: PublishCommandAction(publishAll: {}),
      localSitePreviewCommandAction: LocalSitePreviewCommandAction {},
      workspaceCommandPaletteAction: WorkspaceCommandPaletteAction(
        open: {}, openMaintenance: {}, openReleaseHistory: {}
      ),
      workspaceFirstRunSetupCommandAction: WorkspaceFirstRunSetupCommandAction(open: {}),
      settingsWorkspaceCommandAction: SettingsWorkspaceCommandAction(open: { _ in }),
      draftFullTextSearchAction: DraftFullTextSearchAction(open: {}),
      workspaceFocusModeCommandAction: WorkspaceFocusModeCommandAction(
        isActive: false, canToggle: true, toggle: {}
      ),
      workspaceInspectorCommandAction: WorkspaceInspectorCommandAction(
        isPresented: false, canToggle: true, toggle: {}
      ),
      showTaskCenter: { secondInvocationCount += 1 }
    )

    firstRouter.showTaskCenter?()
    secondRouter.showTaskCenter?()
    XCTAssertEqual(firstInvocationCount, 1)
    XCTAssertEqual(secondInvocationCount, 1)

    firstRouter.clearAll()
    secondRouter.clearAll()
    XCTAssertNil(firstRouter.showTaskCenter)
    XCTAssertNil(secondRouter.showTaskCenter)
  }

  func testExportAvailabilityChangesRepublishMenuPresentation() {
    let router = WorkspaceSceneCommandRouter()
    let owner = UUID()
    var actions = makeMarkdownActions(draftID: UUID(), showFindReplace: {})
    var notificationCount = 0
    let cancellable = router.objectWillChange.sink { notificationCount += 1 }

    router.registerMarkdownEditor(actions, owner: owner)
    drainDefaultRunLoop()
    XCTAssertNil(router.markdownEditorCommandActions?.exportDocument)

    actions.exportDocument = { _ in }
    router.registerMarkdownEditor(actions, owner: owner)
    drainDefaultRunLoop()
    XCTAssertEqual(notificationCount, 2)

    actions.exportDocument = nil
    router.registerMarkdownEditor(actions, owner: owner)
    drainDefaultRunLoop()
    XCTAssertNil(router.markdownEditorCommandActions?.exportDocument)
    XCTAssertEqual(notificationCount, 3)
    withExtendedLifetime(cancellable) {}
  }

  func testExportRoutesToLatestEditorInItsWindowAndClearsOnUnmount() {
    let first = WorkspaceSceneCommandRouter()
    let second = WorkspaceSceneCommandRouter()
    let firstOwner = UUID()
    let secondOwner = UUID()
    var firstExports: [String] = []
    var secondExports: [String] = []
    var actions = makeMarkdownActions(draftID: UUID(), showFindReplace: {})
    actions.exportDocument = { firstExports.append("old-\($0.rawValue)") }
    first.registerMarkdownEditor(actions, owner: firstOwner)
    actions.exportDocument = { firstExports.append($0.rawValue) }
    first.registerMarkdownEditor(actions, owner: firstOwner)

    var otherActions = makeMarkdownActions(draftID: UUID(), showFindReplace: {})
    otherActions.exportDocument = { secondExports.append($0.rawValue) }
    second.registerMarkdownEditor(otherActions, owner: secondOwner)

    first.markdownEditorCommandActions?.exportDocument?(.html)
    XCTAssertEqual(firstExports, ["html"])
    XCTAssertTrue(secondExports.isEmpty)

    first.unregisterMarkdownEditor(owner: firstOwner)
    XCTAssertNil(first.markdownEditorCommandActions?.exportDocument)
    second.markdownEditorCommandActions?.exportDocument?(.markdown)
    XCTAssertEqual(secondExports, ["markdown"])
  }

  func testRichTextCopyUsesLatestWindowActionAndUnregistersWithItsOwner() {
    let first = WorkspaceSceneCommandRouter()
    let second = WorkspaceSceneCommandRouter()
    let owner = UUID()
    let staleOwner = UUID()
    let draftID = UUID()
    var copiedWindows: [String] = []
    var actions = makeMarkdownActions(draftID: draftID) {}
    actions.copyForWeChatAndZhihu = { copiedWindows.append("stale") }
    first.registerMarkdownEditor(actions, owner: staleOwner)
    actions.copyForWeChatAndZhihu = { copiedWindows.append("first") }
    first.registerMarkdownEditor(actions, owner: owner)
    actions.copyForWeChatAndZhihu = { copiedWindows.append("second") }
    second.registerMarkdownEditor(actions, owner: UUID())

    first.unregisterMarkdownEditor(owner: staleOwner)
    first.markdownEditorCommandActions?.copyForWeChatAndZhihu?()
    XCTAssertEqual(copiedWindows, ["first"])
    first.unregisterMarkdownEditor(owner: owner)
    XCTAssertNil(first.markdownEditorCommandActions?.copyForWeChatAndZhihu)
    second.markdownEditorCommandActions?.copyForWeChatAndZhihu?()
    XCTAssertEqual(copiedWindows, ["first", "second"])
  }

  func testRichTextCopyAvailabilityNotifiesMenusAndEditorPresentation() {
    let router = WorkspaceSceneCommandRouter()
    let owner = UUID()
    var actions = makeMarkdownActions(draftID: UUID()) {}
    var notificationCount = 0
    let cancellable = router.objectWillChange.sink { notificationCount += 1 }
    router.registerMarkdownEditor(actions, owner: owner)
    drainDefaultRunLoop()
    XCTAssertFalse(actions.sceneCommandPresentation.canCopyForWeChatAndZhihu)

    actions.copyForWeChatAndZhihu = {}
    XCTAssertTrue(actions.sceneCommandPresentation.canCopyForWeChatAndZhihu)
    router.registerMarkdownEditor(actions, owner: owner)
    drainDefaultRunLoop()
    XCTAssertEqual(notificationCount, 2)

    actions.copyForWeChatAndZhihu = nil
    router.registerMarkdownEditor(actions, owner: owner)
    drainDefaultRunLoop()
    XCTAssertEqual(notificationCount, 3)
    XCTAssertNil(router.markdownEditorCommandActions?.copyForWeChatAndZhihu)
    withExtendedLifetime(cancellable) {}
  }

  private func drainDefaultRunLoop() {
    let deadline = Date(timeIntervalSinceNow: 0.05)
    repeat {
      _ = RunLoop.main.run(mode: .default, before: deadline)
    } while Date() < deadline
  }

  private func makeMarkdownActions(
    draftID: UUID,
    showFindReplace: @escaping () -> Void,
    openExternalBrowserPreview: @escaping () -> Void = {}
  ) -> MarkdownEditorCommandActions {
    MarkdownEditorCommandActions(
      draftID: draftID,
      canRewriteSelection: false,
      canUseFindReplace: true,
      showFindReplace: showFindReplace,
      showKeyboardShortcuts: {},
      showSnippets: {},
      findPrevious: {},
      findNext: {},
      replaceCurrentOrNext: {},
      replaceAll: {},
      applyFormatting: { _ in },
      insertImages: {},
      runPreflight: {},
      rewriteSelection: {},
      openAIAssistant: {},
      copyAIPrompt: {},
      openExternalBrowserPreview: openExternalBrowserPreview
    )
  }

  private func makeWritingDraftActions() -> WritingDraftCommandActions {
    WritingDraftCommandActions(
      createDraft: {},
      focusSearch: {},
      openVersionHistory: {},
      selectPreviousDraft: {},
      selectNextDraft: {}
    )
  }

  private func makeKnowledgeLibraryActions() -> KnowledgeLibraryCommandActions {
    KnowledgeLibraryCommandActions(
      focusSearch: {},
      importSources: {},
      createNote: {},
      selectPreviousDocument: {},
      selectNextDocument: {}
    )
  }

  private func makeRSSActions(canActOnArticle: Bool) -> RSSReaderCommandActions {
    RSSReaderCommandActions(
      canNavigatePrevious: false,
      canNavigateNext: false,
      canActOnArticle: canActOnArticle,
      focusSearch: {},
      navigatePrevious: {},
      navigateNext: {},
      toggleStarred: {},
      toggleRead: {},
      openOriginal: {},
      createHighlight: {},
      addNote: {},
      editTags: {}
    )
  }
}
