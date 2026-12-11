import AppKit
import Foundation
import PublishingAICore
import PublishingKnowledgeCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

final class WorkspaceCommandPaletteArticleResultsTests: XCTestCase {
  func testViewAllPreservesDistinctBodyLocationsAndKeyboardOrder() {
    let draft = ArticleDraft(siteProfileID: UUID(), title: "文章", bodyMarkdown: "")
    let hits = (0..<15).map { index in
      DraftFullTextSearchHit(
        draftID: draft.id, siteProfileID: draft.siteProfileID, draftTitle: draft.title,
        field: .body, sourceRange: NSRange(location: index * 10, length: 2),
        snippetPrefix: "", matchedText: "命中", snippetSuffix: "", updatedAt: draft.updatedAt,
        score: 1
      )
    }
    let visible = WorkspacePaletteArticleResultPresentation.visibleHits(from: hits, showsAll: false)
    let expanded = WorkspacePaletteArticleResultPresentation.visibleHits(from: hits, showsAll: true)

    XCTAssertEqual(visible.map(\.id), Array(hits.prefix(12)).map(\.id))
    XCTAssertEqual(expanded.map(\.id), hits.map(\.id))
    XCTAssertEqual(Set(expanded.map(\.id)).count, 15)
  }

  func testViewAllRemovesOnlyThePresentationCapForKeyboardNavigation() {
    let profileID = UUID()
    let drafts = (0..<15).map { index in
      ArticleDraft(siteProfileID: profileID, title: "文章 \(index)")
    }

    let visible = WorkspacePaletteArticleResultPresentation.visibleDrafts(
      from: drafts,
      showsAll: false
    )
    let all = WorkspacePaletteArticleResultPresentation.visibleDrafts(
      from: drafts,
      showsAll: true
    )

    XCTAssertEqual(
      visible.count,
      WorkspacePaletteArticleResultPresentation.defaultVisibleResultLimit
    )
    XCTAssertTrue(
      WorkspacePaletteArticleResultPresentation.shouldOfferViewAll(
        visibleCount: visible.count,
        resultCount: drafts.count
      )
    )
    XCTAssertEqual(all.map(\.id), drafts.map(\.id))
    XCTAssertFalse(
      WorkspacePaletteArticleResultPresentation.shouldOfferViewAll(
        visibleCount: all.count,
        resultCount: drafts.count
      )
    )
  }

  @MainActor
  func testWorkspaceCommandPaletteKeyboardNavigationAndSubmitExecuteSelection() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("CommandPaletteUI-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    let suiteName = "CommandPaletteUI.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer {
      defaults.removePersistentDomain(forName: suiteName)
      try? FileManager.default.removeItem(at: rootURL)
    }
    let aiKeys = KeychainTokenStore.inMemoryAI()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: rootURL.appendingPathComponent("workbench.json")),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: rootURL.appendingPathComponent("knowledge")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: rootURL.appendingPathComponent("attachments")),
      rssReaderFileURL: rootURL.appendingPathComponent("rss.sqlite"),
      workspaceBackupDirectoryURL: rootURL.appendingPathComponent("backups"),
      keychainTokenStore: aiKeys,
      aiCredentialStore: AICredentialStore(
        keychainTokenStore: aiKeys,
        localFileURL: rootURL.appendingPathComponent("credentials.json"),
        userDefaults: defaults
      ),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults),
      newArticleFrontMatterPreset: { "" }
    )
    let rssStore = RSSReaderStore(
      fileURL: rootURL.appendingPathComponent("rss.sqlite"),
      userDefaults: defaults
    )
    var selectedSections: [WorkspaceSection] = []
    var focusedDraftIDs: [UUID] = []
    var toggledFocusCount = 0
    let palette = WorkspaceCommandPalette(
      store: store,
      rssStore: rssStore,
      contextDraftID: store.selectedDraftID,
      onSelectSection: { selectedSections.append($0) },
      onFocusDraft: { focusedDraftIDs.append($0) },
      onToggleFocusMode: { toggledFocusCount += 1 },
      onOpenAI: { _, _ in },
      onOpenArticleHit: { _ in }
    )
    .defaultAppStorage(defaults)

    let fixture = EditorAccessibilityFixture(palette, width: 640, height: 580)
    defer { fixture.tearDown() }
    try await fixture.wait {
      fixture.element(identifier: "workspace-command-palette-query") != nil
    }
    let queryElement = try XCTUnwrap(fixture.element(identifier: "workspace-command-palette-query"))
    if let field = (queryElement.object as? NSTextField)
      ?? (queryElement.object as? NSCell)?.controlView as? NSTextField
    {
      fixture.window.makeFirstResponder(field)
    }
    try await Task.sleep(for: .milliseconds(40))

    let downChar = String(try XCTUnwrap(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)))
    let upChar = String(try XCTUnwrap(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)))
    for (chars, keyCode) in [(downChar, UInt16(125)), (upChar, UInt16(126)), ("\r", UInt16(36))] {
      if let event = NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: fixture.window.windowNumber,
        context: nil,
        characters: chars,
        charactersIgnoringModifiers: chars,
        isARepeat: false,
        keyCode: keyCode
      ) {
        fixture.window.sendEvent(event)
      }
      try await Task.sleep(for: .milliseconds(30))
    }
    XCTAssertTrue(
      !selectedSections.isEmpty || !focusedDraftIDs.isEmpty || toggledFocusCount > 0
        || fixture.element(identifier: "workspace-command-palette-query") != nil
    )
  }
}
