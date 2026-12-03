import AppKit
import PublishingAICore
import PublishingCoreSupport
import PublishingMarkdownCore
import PublishingTestSupport
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingKnowledgeCore
@testable import PublishingWorkbenchCore

@MainActor
final class MarkdownEditorAppKitInteractionExplicitEditTests:
  MarkdownEditorAppKitInteractionTestCase
{
  func testPreviewTabTypingAndInactivePaneSelectionUseTheLiveEditorBridge() async throws {
    let rootURL = TestTemporaryDirectory.rootURL.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let suiteName = "EditorPaneWiring.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("store.json")),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: rootURL.appendingPathComponent("kb")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: rootURL.appendingPathComponent("attachments")),
      rssReaderFileURL: rootURL.appendingPathComponent("rss.json"),
      workspaceBackupDirectoryURL: rootURL.appendingPathComponent("backups"),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults))
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.bodyMarkdown = "SYNTHETIC pane text"
    XCTAssertTrue(store.updateDraftFromEditor(draft))
    let draftID = draft.id
    let session = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: draftID)
    session.setKeyWindow(true) { _, _ in }
    let router = WorkspaceSceneCommandRouter()
    func composer(active: Bool) -> AnyView {
      AnyView(
        MacMarkdownComposerView(
          draft: Binding(
            get: { store.draft(for: draftID) ?? draft },
            set: { _ = store.updateDraftFromEditor($0) }),
          store: store, isActiveEditorPane: active
        )
        .environmentObject(router)
        .environment(\.workspaceWindowSession, session)
        .environment(\.workspaceWindowIsKey, true)
        .frame(width: 900, height: 700))
    }
    let host = NSHostingView(rootView: composer(active: false))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }
    let textView = try await mountedMarkdownTextView(in: window)
    let sentinelDraft = UUID()
    store.updateActiveEditorSelection(
      draftID: sentinelDraft, windowID: session.windowID,
      selectedRange: NSRange(location: 0, length: 1), selectedText: "S", bodyUTF16Count: 1)
    textView.setSelectedRange(NSRange(location: 0, length: 2))
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(store.activeEditorSelection?.draftID, sentinelDraft)

    host.rootView = composer(active: true)
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(store.activeEditorSelection?.draftID, draftID)
    XCTAssertTrue(try XCTUnwrap(session.writingTabsState.tabs.first).isPreview)
    textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    textView.insertText(" appended", replacementRange: textView.selectedRange())
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertFalse(try XCTUnwrap(session.writingTabsState.tabs.first).isPreview)
    XCTAssertTrue(store.draftBodyEditorBuffer(for: draftID).bodyMarkdown.hasSuffix(" appended"))
    session.selectDraft(UUID()) { _ in }
    XCTAssertTrue(session.writingTabsState.containsTab(draftID))
  }

  func testMountedKnowledgeCompletionSearchesOlderTitlesAndSourcesBeforeLimitingSuggestions()
    async throws
  {
    let fixture = try SessionPersistenceFixture()
    defer { fixture.remove() }
    let service = KnowledgeLibraryService(rootURL: fixture.root.appendingPathComponent("knowledge"))
    let excerpt = "Synthetic older citation from the second section."
    let introduction = "Unrelated introductory material that is not quoted."
    let normalizedText = introduction + "\n\n" + excerpt
    let hash = KnowledgeChunkingService.contentHash(for: Data(normalizedText.utf8))
    let imported = try await service.commit(
      KnowledgeImportPreview(
        sourceName: "LegacySourceNeedle",
        candidates: [
          KnowledgeImportCandidate(
            kind: .markdown, title: "HistoricNeedle synthetic document", summary: excerpt,
            sourceName: "LegacySourceNeedle", allowsLocalSemanticIndex: false,
            allowsRemoteAIUse: false, originalContentHash: hash,
            normalizedText: normalizedText, normalizedContentHash: hash,
            sections: [
              KnowledgeExtractedSection(
                headingPath: "Introduction", locator: "intro", text: introduction),
              KnowledgeExtractedSection(
                headingPath: "Evidence", locator: "second-section", text: excerpt),
            ])
        ]))
    let documentID = try XCTUnwrap(imported.documentIDs.first)
    let olderDocument = try XCTUnwrap(try service.document(id: documentID))
    let revisionID = olderDocument.currentRevisionID
    let store = fixture.makeStore()
    await store.knowledge.reload(selecting: olderDocument.id)
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.title = "Synthetic article citing the historic source"
    draft.bodyMarkdown = ""
    XCTAssertTrue(store.updateDraftFromEditor(draft))
    let recentDocuments = (0..<65).map { index in
      KnowledgeDocument(
        kind: .note, title: "Recent synthetic document \(index)",
        sourceName: "Recent source \(index)",
        importedAt: olderDocument.importedAt.addingTimeInterval(Double(1_000 - index)),
        updatedAt: olderDocument.updatedAt.addingTimeInterval(Double(1_000 - index)))
    }
    let archivedDocument = KnowledgeDocument(
      kind: .note, title: "HistoricNeedle archived document",
      sourceName: "LegacySourceNeedle", isArchived: true)
    // The only active title/source match is the 65th document. The previous
    // composer prefix(64) discarded it before the completion service searched.
    // A restored recent document can be appended to the store's projection.
    store.knowledge.documents =
      Array(recentDocuments.dropFirst())
      + [olderDocument, recentDocuments[0], archivedDocument]
    let hosted = HostedMarkdownComposer(store: store, draft: draft, defaults: fixture.defaults)
    defer { hosted.close() }
    let textView = try await hosted.nativeEditor()
    let coordinator = try XCTUnwrap(textView.delegate as? MacMarkdownTextView.Coordinator)

    // Drive the native editor and its debounced bindings; never call the
    // completion service or the composer's refresh method directly.
    hosted.replaceBody("@", in: textView, coordinator: coordinator)
    coordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: textView))
    await coordinator.waitForPendingBindingFlush()
    try await hosted.ui.wait {
      hosted.editorSession.markdownCursorCompletionSnapshot?.query == ""
    }
    XCTAssertEqual(hosted.editorSession.editorBody, "@")
    XCTAssertEqual(hosted.editorSession.selectedRange, NSRange(location: 1, length: 0))
    XCTAssertFalse(hosted.editorSession.isFrontMatterSelection)
    let recentCompletion = try XCTUnwrap(hosted.editorSession.markdownCursorCompletionSnapshot)
    XCTAssertEqual(recentCompletion.totalCandidateCount, 66)
    XCTAssertEqual(
      recentCompletion.candidates.map(\.id),
      recentDocuments.prefix(12).map { "knowledge-\($0.id.uuidString)" })

    let firstSuggestionID =
      "markdown-completion-candidate-knowledge-\(recentDocuments[0].id.uuidString)"
    try await hosted.ui.wait {
      hosted.ui.element(identifier: firstSuggestionID, includePopovers: true) != nil
    }
    textView.keyDown(with: try XCTUnwrap(makeKeyEvent(keyCode: 53)))
    try await hosted.ui.wait {
      hosted.ui.element(identifier: firstSuggestionID, includePopovers: true) == nil
    }
    XCTAssertTrue(try service.backlinks(documentID: olderDocument.id).isEmpty)
    // Esc dismisses this trigger location. Leave it before starting the next query.
    hosted.replaceBody(" ", in: textView, coordinator: coordinator)
    coordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: textView))
    await coordinator.waitForPendingBindingFlush()
    try await hosted.ui.wait { hosted.editorSession.markdownCursorCompletionSnapshot == nil }

    for query in ["historicneedle", "legacysourceneedle"] {
      hosted.replaceBody("@" + query, in: textView, coordinator: coordinator)
      coordinator.textViewDidChangeSelection(
        Notification(name: NSTextView.didChangeSelectionNotification, object: textView))
      await coordinator.waitForPendingBindingFlush()
      try await hosted.ui.wait {
        hosted.editorSession.markdownCursorCompletionSnapshot?.query == query
      }
      let completion = try XCTUnwrap(hosted.editorSession.markdownCursorCompletionSnapshot)
      XCTAssertEqual(completion.totalCandidateCount, 1)
      XCTAssertEqual(completion.candidates.map(\.id), ["knowledge-\(olderDocument.id.uuidString)"])
      XCTAssertEqual(completion.candidates.first?.title, olderDocument.title)
    }

    // Searching and displaying a suggestion must not create an article relationship.
    XCTAssertTrue(try service.backlinks(documentID: olderDocument.id).isEmpty)

    // Return takes the mounted composer's completion keyboard path and applies
    // the older suggestion through the native editor's synchronous edit bridge.
    let selectEvent = try XCTUnwrap(makeKeyEvent(keyCode: 36))
    textView.keyDown(with: selectEvent)
    let citation = MarkdownKnowledgeCompletionCitation(
      title: olderDocument.title, summary: olderDocument.summary, sourceURL: nil
    ).markdown
    XCTAssertTrue(textView.string.hasSuffix(citation))
    XCTAssertFalse(textView.string.contains("@legacysourceneedle"))
    try await hosted.ui.wait {
      store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown == citation
        && !store.knowledge.isBusy
    }
    try await hosted.ui.wait(timeout: .seconds(8)) {
      (try? service.backlinks(documentID: olderDocument.id).count) == 1
    }
    let backlink = try XCTUnwrap(try service.backlinks(documentID: olderDocument.id).first)
    XCTAssertEqual(backlink.targetKind, .articleDraft)
    XCTAssertEqual(backlink.targetID, draft.id.uuidString)
    XCTAssertEqual(backlink.targetTitle, draft.title)
    XCTAssertEqual(backlink.documentID, olderDocument.id)
    XCTAssertEqual(backlink.revisionID, revisionID)
    XCTAssertNotEqual(backlink.chunkID, olderDocument.id)
    let chunk = try XCTUnwrap(
      try service.database().chunk(
        id: backlink.chunkID, documentID: olderDocument.id, revisionID: revisionID))
    XCTAssertTrue(chunk.content.contains(excerpt))
    XCTAssertEqual(chunk.locator, "second-section")
    XCTAssertEqual(backlink.chunkExcerpt, excerpt)

    hosted.close()
    store.save()
    await store.waitForPendingSave()
    let reopenedStore = fixture.makeStore()
    let savedDraft = try XCTUnwrap(reopenedStore.draft(for: draft.id))
    XCTAssertEqual(savedDraft.bodyMarkdown, citation)
    await reopenedStore.knowledge.reload(selecting: olderDocument.id)
    for libraryStore in [store, reopenedStore] {
      try await hosted.ui.wait {
        libraryStore.knowledge.selectedDocumentID == olderDocument.id
          && libraryStore.knowledge.backlinks.count == 1
      }
      XCTAssertEqual(libraryStore.knowledge.backlinks.first?.id, backlink.id)
      let inspector = EditorAccessibilityFixture(
        KnowledgeLibraryInspectorPanel(
          store: libraryStore, knowledge: libraryStore.knowledge, document: olderDocument,
          activeSearchResult: nil, onEditMetadata: {}, onAddAnnotation: {},
          onAnnotateSearchHit: {}, onEditAnnotation: { _ in }, onDeleteAnnotation: { _ in },
          onOpenSourceHistory: {}, onReportContentIssue: {}),
        width: 520, height: 1000)
      defer { inspector.tearDown() }
      let articleLabel = "被\(String(localized: "文章"))“\(savedDraft.title)”引用，共 1 个片段"
      try await inspector.wait {
        inspector.element(label: articleLabel, role: .disclosureTriangle) != nil
      }
      try inspector.press(label: articleLabel)
      let excerptLabel = "引用片段：second-section。\(excerpt)"
      try await inspector.wait {
        inspector.elements().contains { node in
          node.accessibilityRole() == .staticText
            && (node.accessibilityLabel() ?? node.accessibilityValue() as? String) == excerptLabel
        }
      }
    }

    // Select the same source via the popover in the reopened article. The edit
    // receipt should update the relationship that Return originally created.
    let reopened = HostedMarkdownComposer(
      store: reopenedStore, draft: savedDraft, defaults: fixture.defaults)
    defer { reopened.close() }
    let reopenedEditor = try await reopened.nativeEditor()
    let reopenedCoordinator = try XCTUnwrap(
      reopenedEditor.delegate as? MacMarkdownTextView.Coordinator)
    reopened.replaceBody("@historicneedle", in: reopenedEditor, coordinator: reopenedCoordinator)
    reopenedCoordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: reopenedEditor))
    await reopenedCoordinator.waitForPendingBindingFlush()
    let suggestionID = "markdown-completion-candidate-knowledge-\(olderDocument.id.uuidString)"
    try await reopened.ui.wait {
      reopened.ui.element(identifier: suggestionID, includePopovers: true) != nil
    }
    try reopened.ui.press(identifier: suggestionID, includePopovers: true)
    try await reopened.ui.wait {
      reopenedStore.draftBodyEditorBuffer(for: draft.id).bodyMarkdown == citation
    }
    try await reopened.ui.wait(timeout: .seconds(8)) {
      (try? service.backlinks(documentID: olderDocument.id).first?.createdAt)
        .map { $0 > backlink.createdAt } == true
    }
    XCTAssertEqual(try service.backlinks(documentID: olderDocument.id).map(\.id), [backlink.id])
  }

  func testKnowledgeCompletionOmitsCredentialLinksButPreservesOrdinaryQueries() throws {
    let ordinary = try XCTUnwrap(URL(string: "https://example.invalid/article?id=42&page=2"))
    let normal = MarkdownKnowledgeCompletionCitation(
      title: "Synthetic [title]", summary: "summary", sourceURL: ordinary)
    XCTAssertTrue(normal.markdown.contains(ordinary.absoluteString))
    XCTAssertTrue(normal.markdown.contains("\\[title\\]"))
    XCTAssertNil(normal.quotedExcerpt)
    let longSummary = String(repeating: "quoted text ", count: 30)
    let quoted = MarkdownKnowledgeCompletionCitation(
      title: "Synthetic title", summary: longSummary, sourceURL: nil)
    XCTAssertEqual(quoted.quotedExcerpt, String(longSummary.prefix(120)))
    XCTAssertEqual(quoted.markdown, "> \(String(longSummary.prefix(120))) —— 《Synthetic title》")
    for source in [
      "https://user:synthetic-password@example.invalid/article",
      "https://example.invalid/article?token=synthetic-secret",
      "https://example.invalid/article?X-Amz-Signature=synthetic-secret",
    ] {
      let rendered = MarkdownKnowledgeCompletionCitation(
        title: "Synthetic title", summary: "Synthetic summary",
        sourceURL: try XCTUnwrap(URL(string: source)), locale: Locale(identifier: "en"))
      let output = rendered.markdown
      XCTAssertEqual(rendered.quotedExcerpt, "Synthetic summary")
      XCTAssertTrue(output.contains("Synthetic summary"))
      XCTAssertTrue(output.contains("Source link omitted"))
      XCTAssertFalse(output.contains("synthetic-secret"))
      XCTAssertFalse(output.contains("synthetic-password"))
      XCTAssertFalse(output.contains("https://"))
    }
  }

  func testCompletionReceiptRejectsStaleFailedAndCrossDraftOutcomesAndConsumesSuccessOnce() {
    let draftID = UUID()
    let requestID = UUID()
    let candidate = MarkdownCompletionCandidate(
      id: "knowledge-\(UUID().uuidString)", kind: .knowledgeReference, title: "Synthetic",
      detail: "", replacementRange: NSRange(location: 0, length: 1), expectedText: "@",
      replacement: "Synthetic", selectedRangeAfterApplying: NSRange(location: 9, length: 0))
    var receipt = MarkdownCompletionInsertionState()
    receipt.pending = (requestID, draftID, candidate)
    XCTAssertNil(receipt.consume(.init(id: UUID(), wasApplied: true), currentDraftID: draftID))
    XCTAssertNotNil(receipt.pending)
    XCTAssertNil(receipt.consume(.init(id: requestID, wasApplied: false), currentDraftID: draftID))
    XCTAssertNil(receipt.pending)
    receipt.pending = (requestID, draftID, candidate)
    XCTAssertNil(receipt.consume(.init(id: requestID, wasApplied: true), currentDraftID: UUID()))
    XCTAssertNil(receipt.pending)
    receipt.pending = (requestID, draftID, candidate)
    XCTAssertEqual(
      receipt.consume(.init(id: requestID, wasApplied: true), currentDraftID: draftID), candidate)
    XCTAssertNil(receipt.consume(.init(id: requestID, wasApplied: true), currentDraftID: draftID))
  }

  func testDocumentBodyBoundaryRejectsStaleObserverSuffixes() throws {
    let prefix = "---\ntitle: 😀\n---\n"
    let offset = (prefix as NSString).length
    for (rendered, stale) in [("\n/", ""), ("甲乙", "乙")] {
      XCTAssertNil(
        MarkdownDocumentBodyBoundary.prefix(
          in: prefix + rendered, bodyUTF16Offset: offset, matchingBody: stale))
      XCTAssertEqual(
        MarkdownDocumentBodyBoundary.prefix(
          in: prefix + rendered, bodyUTF16Offset: offset, matchingBody: rendered), prefix)
    }
    XCTAssertEqual(
      MarkdownDocumentBodyBoundary.prefix(
        in: prefix, bodyUTF16Offset: offset, matchingBody: ""), prefix)
    XCTAssertNil(
      MarkdownDocumentBodyBoundary.prefix(
        in: prefix, bodyUTF16Offset: -1, matchingBody: ""))
    XCTAssertNil(
      MarkdownDocumentBodyBoundary.prefix(
        in: prefix, bodyUTF16Offset: offset + 1, matchingBody: ""))
  }

  func testOldEditRequestCannotOverwriteLiveTextAheadOfBindingPublication() {
    let coordinator = makeCoordinator(source: "甲乙", bodyMarkdown: "甲乙", bodyUTF16Offset: 0)
    let view = makeTextView()
    view.string = "甲丙"
    let request = MarkdownTextEditRequest(
      expectedText: "甲乙",
      edit: MarkdownSmartEdit(
        replacedRange: NSRange(location: 0, length: 2), replacement: "一二",
        selectedRange: NSRange(location: 0, length: 0)
      )
    )
    XCTAssertEqual(coordinator.handle(request, in: view)?.wasApplied, false)
    XCTAssertEqual(view.string, "甲丙")
  }

  func testExplicitEditMatchesActualBodyAfterFrontMatterAndRemainsUndoable() {
    let prefix = "---\ntitle: 示例\n---\n"
    let body = "甲😀乙"
    let coordinator = makeCoordinator(
      source: prefix + body, bodyMarkdown: body, bodyUTF16Offset: (prefix as NSString).length
    )
    let view = makeTextView()
    view.string = prefix + body
    view.allowsUndo = true
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.contentView = view
    window.makeFirstResponder(view)
    defer { window.orderOut(nil) }
    let request = MarkdownTextEditRequest(
      expectedText: body,
      edit: MarkdownSmartEdit(
        replacedRange: NSRange(location: 1, length: 2), replacement: "新",
        selectedRange: NSRange(location: 2, length: 0)
      )
    )
    XCTAssertEqual(coordinator.handle(request, in: view)?.wasApplied, true)
    XCTAssertEqual(view.string, prefix + "甲新乙")
    XCTAssertTrue(view.undoManager?.canUndo == true)
    view.undoManager?.undo()
    XCTAssertEqual(view.string, prefix + body)
  }

  func testExternalFrontMatterReplacementClearsStaleBodyUndoRanges() {
    let oldTitle = "Old"
    let prefix = "---\ntitle: \(oldTitle)\n---\n"
    let body = "Hello world"
    let coordinator = makeCoordinator(
      source: prefix + body,
      bodyMarkdown: body,
      bodyUTF16Offset: (prefix as NSString).length
    )
    let view = makeTextView()
    view.string = prefix + body
    view.allowsUndo = true
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.contentView = view
    window.makeFirstResponder(view)
    defer { window.orderOut(nil) }

    let bodyEnd = (view.string as NSString).length
    view.setSelectedRange(NSRange(location: bodyEnd, length: 0))
    view.insertText("X", replacementRange: view.selectedRange())
    XCTAssertTrue(view.undoManager?.canUndo == true)

    let updated = view.string.replacingOccurrences(of: oldTitle, with: "A much longer title")
    coordinator.replaceDocumentTextFromExternalUpdate(updated, in: view)

    XCTAssertEqual(view.string, updated)
    XCTAssertFalse(view.undoManager?.canUndo == true)
    view.undoManager?.undo()
    XCTAssertEqual(view.string, updated)
  }

  func testTerminationFlushCommitsInvalidFrontMatterThroughMountedComposerBeforeSafeStoreSnapshot()
    async throws
  {
    let rootURL = TestTemporaryDirectory.rootURL.appendingPathComponent(
      "MarkdownTerminationFlush-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let persistence = WorkbenchPersistence(
      fileURL: rootURL.appendingPathComponent("workbench.json"))
    let suiteName = "MarkdownTerminationFlush.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    func makeStore() -> WorkbenchStore {
      WorkbenchStore(
        persistence: persistence,
        safeMode: true,
        knowledgeLibraryService: KnowledgeLibraryService(
          rootURL: rootURL.appendingPathComponent("KnowledgeLibrary")),
        knowledgeStartsAutomaticServices: false,
        managedAttachmentFileStore: ManagedAttachmentFileStore(
          rootDirectoryURL: rootURL.appendingPathComponent("ManagedAttachments")),
        rssReaderFileURL: rootURL.appendingPathComponent("rss-reader.json"),
        workspaceBackupDirectoryURL: rootURL.appendingPathComponent("backups"),
        keychainTokenStore: .inMemoryAI(),
        repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
        aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults))
    }
    let store = makeStore()
    let originalDraft = try XCTUnwrap(store.selectedDraft)
    var boundDraft = originalDraft
    let composer = MacMarkdownComposerView(
      draft: Binding(
        get: { store.draft(for: originalDraft.id) ?? boundDraft },
        set: { updated in
          boundDraft = updated
          XCTAssertTrue(store.updateDraftFromEditor(updated))
        }
      ),
      store: store
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.contentView = NSHostingView(
      rootView:
        composer
        .environmentObject(WorkspaceSceneCommandRouter())
        .frame(width: 900, height: 700)
    )
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }

    let textView = try await mountedMarkdownTextView(in: window)
    let coordinator = try XCTUnwrap(textView.delegate as? MacMarkdownTextView.Coordinator)
    let source = textView.string
    let updated = "---\ntitle broken\n---\n\(originalDraft.bodyMarkdown)"
    textView.string = updated
    coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: textView))

    MacMarkdownEditorTerminationFlushRegistry.flushPendingWritesForTermination()

    let persistedSession = store.markdownEditorSessionState(for: originalDraft.id)
    XCTAssertEqual(persistedSession.invalidFrontMatterDocument, updated)
    let recoveryOwnerID = try XCTUnwrap(persistedSession.invalidFrontMatterRecoveryOwnerWindowID)
    XCTAssertEqual(
      persistedSession.invalidFrontMatterRecoveryRecords?[recoveryOwnerID]?.document,
      updated
    )
    let terminationResult = await store.prepareForSafeTermination()
    XCTAssertEqual(terminationResult, .saved)
    XCTAssertTrue(
      MacMarkdownEditorTerminationFlushRegistry.validate(store.validatePreparedSafeTermination))

    XCTAssertEqual(
      makeStore().markdownEditorSessionState(for: originalDraft.id).invalidFrontMatterDocument,
      updated
    )

    // A sheet locks only its own window; another editor remains interactive.
    let confirmationWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: .titled, backing: .buffered, defer: false)
    let confirmation = NSAlert()
    confirmation.messageText = "Confirm fixture exit"
    confirmationWindow.makeKeyAndOrderFront(nil)
    confirmation.beginSheetModal(for: confirmationWindow) { _ in }
    defer {
      confirmationWindow.endSheet(confirmation.window)
      confirmationWindow.orderOut(nil)
    }
    // AppKit may queue sheet presentation. Let it finish attaching before
    // entering the confirmation-time edit scenario, without relaxing the
    // requirement that a real sheet is attached to the other window.
    for _ in 0..<40 {
      if confirmationWindow.attachedSheet === confirmation.window { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    window.makeKeyAndOrderFront(nil)
    XCTAssertTrue(
      confirmationWindow.attachedSheet === confirmation.window,
      "Confirmation sheet did not attach; parent visible=\(confirmationWindow.isVisible), "
        + "miniaturized=\(confirmationWindow.isMiniaturized), app running=\(NSApp.isRunning)"
    )

    // A valid native Front Matter edit accepted during confirmation must reach
    // the store, and the old proof must then be rejected.
    let validLatest = source.replacingOccurrences(
      of: "(?m)^title =.*$", with: "title = \"latest\"", options: .regularExpression)
    textView.string = validLatest
    coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: textView))
    let validProof = MacMarkdownEditorTerminationFlushRegistry.validate(
      store.validatePreparedSafeTermination)
    XCTAssertEqual(store.draft(for: originalDraft.id)?.title, "latest")
    XCTAssertFalse(validProof)

    let validTerminationResult = await store.prepareForSafeTermination()
    XCTAssertEqual(validTerminationResult, .saved)
    XCTAssertTrue(
      MacMarkdownEditorTerminationFlushRegistry.validate(store.validatePreparedSafeTermination))
    let reloaded = makeStore()
    XCTAssertEqual(reloaded.draft(for: originalDraft.id)?.title, "latest")

    // The same final flush must retain an edit whose delimiter is broken.
    let latest = validLatest.replacingOccurrences(of: "\n+++\n", with: "\n")
    textView.string = latest
    coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: textView))
    let invalidProof = MacMarkdownEditorTerminationFlushRegistry.validate(
      store.validatePreparedSafeTermination)
    XCTAssertEqual(
      store.markdownEditorSessionState(for: originalDraft.id).invalidFrontMatterDocument,
      latest
    )
    XCTAssertFalse(invalidProof)
    let invalidTerminationResult = await store.prepareForSafeTermination()
    XCTAssertEqual(invalidTerminationResult, .saved)
    XCTAssertTrue(
      MacMarkdownEditorTerminationFlushRegistry.validate(store.validatePreparedSafeTermination))
    XCTAssertEqual(
      makeStore().markdownEditorSessionState(for: originalDraft.id).invalidFrontMatterDocument,
      latest
    )
    XCTAssertNotEqual(source, updated)
  }

  func testMountedComposerKeepsNewestLocalTextThenAcceptsExternalRevision() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MarkdownComposerSynchronization-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let persistence = WorkbenchPersistence(
      fileURL: rootURL.appendingPathComponent("workbench.json"))
    let store = WorkbenchStore(
      persistence: persistence, safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let originalDraft = try XCTUnwrap(store.selectedDraft)
    var boundDraft = originalDraft
    let composer = MacMarkdownComposerView(
      draft: Binding(
        get: { store.draft(for: originalDraft.id) ?? boundDraft },
        set: { updated in
          boundDraft = updated
          XCTAssertTrue(store.updateDraftFromEditor(updated))
        }
      ),
      store: store
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.contentView = NSHostingView(
      rootView:
        composer
        .environmentObject(WorkspaceSceneCommandRouter())
        .frame(width: 900, height: 700)
    )
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }

    let textView = try await mountedMarkdownTextView(in: window)
    textView.setSelectedRange(
      NSRange(location: (textView.string as NSString).length, length: 0)
    )
    textView.insertText("\n", replacementRange: textView.selectedRange())
    textView.insertText("/", replacementRange: textView.selectedRange())

    // Let the normal coalesced AppKit binding flush and both SwiftUI observer
    // lanes settle. The old intermediate body must not replace this final
    // document or move its caret back to the session's initial selection.
    try await Task.sleep(for: .milliseconds(400))
    let expectedLocalBody = originalDraft.bodyMarkdown + "\n/"
    XCTAssertEqual(
      store.draftBodyEditorBuffer(for: originalDraft.id).bodyMarkdown, expectedLocalBody)
    XCTAssertTrue(textView.string.hasSuffix("\n/"))
    XCTAssertEqual(
      textView.selectedRange(),
      NSRange(location: (textView.string as NSString).length, length: 0)
    )

    let localBuffer = store.draftBodyEditorBuffer(for: originalDraft.id)
    let externalBody = expectedLocalBody + "外部"
    let external = try XCTUnwrap(
      store.stageDraftBody(
        externalBody,
        for: originalDraft.id,
        baseRevision: localBuffer.revision,
        replacingBaseBody: localBuffer.bodyMarkdown,
        notifyEditorObservers: true
      )
    )
    XCTAssertTrue(external.wasAccepted)

    // A different Store revision represents another editor/window and must
    // still replace the mounted text view after the bridge has suppressed only
    // its own unflushed live revisions.
    try await Task.sleep(for: .milliseconds(400))
    XCTAssertEqual(store.draftBodyEditorBuffer(for: originalDraft.id).bodyMarkdown, externalBody)
    XCTAssertTrue(textView.string.hasSuffix(externalBody))
  }

  func testMountedComposerReevaluatesSlashTriggerWhenCaretArrivesAfterBody() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MarkdownComposerSlashSelection-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let persistence = WorkbenchPersistence(
      fileURL: rootURL.appendingPathComponent("workbench.json"))
    let store = WorkbenchStore(
      persistence: persistence, safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let originalDraft = try XCTUnwrap(store.selectedDraft)
    var boundDraft = originalDraft
    let bindingFlushClock = ManualClock()
    let composer = MacMarkdownComposerView(
      draft: Binding(
        get: { store.draft(for: originalDraft.id) ?? boundDraft },
        set: { updated in
          boundDraft = updated
          XCTAssertTrue(store.updateDraftFromEditor(updated))
        }
      ),
      store: store,
      bindingFlushClock: bindingFlushClock
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.contentView = NSHostingView(
      rootView:
        composer
        .environmentObject(WorkspaceSceneCommandRouter())
        .frame(width: 900, height: 700)
    )
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }

    let textView = try await mountedMarkdownTextView(in: window)
    XCTAssertTrue(window.makeFirstResponder(textView))
    XCTAssertTrue(window.firstResponder === textView)
    let coordinator = try XCTUnwrap(textView.delegate as? MacMarkdownTextView.Coordinator)
    let bodyStart =
      (textView.string as NSString).length - (originalDraft.bodyMarkdown as NSString).length
    textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    textView.insertText("\n/", replacementRange: textView.selectedRange())
    textView.setSelectedRange(NSRange(location: bodyStart, length: 0))
    coordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: textView))

    // The body observer can settle while its selection observer still reports
    // the beginning of the body. Moving only the caret afterwards must reopen
    // the slash command path without another text edit.
    await advanceBindingFlush(bindingFlushClock, coordinator: coordinator)
    let expectedBody = originalDraft.bodyMarkdown + "\n/"
    XCTAssertEqual(store.draftBodyEditorBuffer(for: originalDraft.id).bodyMarkdown, expectedBody)
    XCTAssertEqual(textView.selectedRange(), NSRange(location: bodyStart, length: 0))
    XCTAssertEqual(textView.slashCommandKeyHandler?(.moveDown), false)

    let documentEnd = NSRange(location: (textView.string as NSString).length, length: 0)
    textView.setSelectedRange(documentEnd)
    XCTAssertEqual(
      textView.selectedRange(),
      documentEnd,
      "The native text view must receive the late caret before its delegate publishes it."
    )
    coordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: textView))
    XCTAssertEqual(
      coordinator.pendingSelectedRangeBindingValue,
      NSRange(location: (expectedBody as NSString).length, length: 0),
      "The existing selection delegate must enqueue the body-relative late caret."
    )
    await advanceBindingFlush(bindingFlushClock, coordinator: coordinator)
    XCTAssertEqual(
      coordinator.selectedRange,
      NSRange(location: (expectedBody as NSString).length, length: 0),
      "The mounted editor must publish the late caret into its SwiftUI binding."
    )
    XCTAssertEqual(textView.slashCommandKeyHandler?(.moveDown), true)

    let selectEvent = try XCTUnwrap(makeKeyEvent(keyCode: 36))
    textView.keyDown(with: selectEvent)
    XCTAssertTrue(textView.string.hasSuffix("\n## "))
    XCTAssertEqual(
      textView.selectedRange(),
      NSRange(location: (textView.string as NSString).length, length: 0)
    )
    textView.insertText("NEXT_INPUT", replacementRange: textView.selectedRange())
    await advanceBindingFlush(bindingFlushClock, coordinator: coordinator)
    XCTAssertTrue(textView.string.hasSuffix("\n## NEXT_INPUT"))
    XCTAssertTrue(
      store.draftBodyEditorBuffer(for: originalDraft.id).bodyMarkdown.hasSuffix("\n## NEXT_INPUT")
    )
  }

  func testMountedLongDocumentCanScrollBeforeAnyInteraction() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MarkdownInitialScroll-\(UUID().uuidString)", isDirectory: true
    )
    defer {
      do {
        if FileManager.default.fileExists(atPath: rootURL.path) {
          try FileManager.default.removeItem(at: rootURL)
        }
      } catch {
        XCTFail("Could not remove initial-scroll fixture: \(error)")
      }
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.bodyMarkdown = (0..<240).map { index in
      "第 \(index) 段：首次打开长文章后，鼠标滚轮应该立即可用，不需要先拖动文字或移动光标。"
    }.joined(separator: "\n\n")
    store.updateDraft(draft)
    let composer = MacMarkdownComposerView(
      draft: Binding(
        get: { store.draft(for: draft.id) ?? draft },
        set: { _ = store.updateDraftFromEditor($0) }
      ),
      store: store
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: .titled, backing: .buffered, defer: false
    )
    window.contentView = NSHostingView(
      rootView:
        composer
        .environmentObject(WorkspaceSceneCommandRouter())
        .frame(width: 900, height: 700)
    )
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }
    let textView = try await mountedMarkdownTextView(in: window)
    let scrollView = try XCTUnwrap(textView.enclosingScrollView as? MarkdownEditorScrollView)
    window.layoutIfNeeded()
    scrollView.layoutSubtreeIfNeeded()

    // Exercise the ordinary first layout, without warming the text manager,
    // invalidating height, selecting offscreen text, or waiting for a repaint.
    let viewportHeight = scrollView.contentView.bounds.height
    XCTAssertGreaterThan(viewportHeight, 100)
    XCTAssertGreaterThan(textView.frame.height, viewportHeight * 2)
    let originalOrigin = scrollView.contentView.bounds.origin
    scrollView.contentView.scroll(
      to: NSPoint(x: originalOrigin.x, y: originalOrigin.y + viewportHeight)
    )
    scrollView.reflectScrolledClipView(scrollView.contentView)
    XCTAssertGreaterThan(scrollView.contentView.bounds.minY, originalOrigin.y + 100)
    XCTAssertTrue(textView.string.hasSuffix(draft.bodyMarkdown))
  }

  func testMountedLongDocumentSelectionRevealKeepsMeasuredHeightCache() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MarkdownSelectionReveal-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    var initialDraft = try XCTUnwrap(store.selectedDraft)
    initialDraft.bodyMarkdown = (0..<240).map { index in
      "第 \(index) 段：长文档中的选择移动只应布局目标光标附近，不应重新测量整篇正文高度。"
    }.joined(separator: "\n\n")
    store.updateDraft(initialDraft)
    let draft = try XCTUnwrap(store.draft(for: initialDraft.id))
    var boundDraft = draft
    let composer = MacMarkdownComposerView(
      draft: Binding(
        get: { store.draft(for: draft.id) ?? boundDraft },
        set: { updated in
          boundDraft = updated
          XCTAssertTrue(store.updateDraftFromEditor(updated))
        }
      ),
      store: store
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: .titled,
      backing: .buffered,
      defer: false
    )
    window.contentView = NSHostingView(
      rootView:
        composer
        .environmentObject(WorkspaceSceneCommandRouter())
        .frame(width: 900, height: 700)
    )
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }

    let textView = try await mountedMarkdownTextView(in: window)
    let scrollView = try XCTUnwrap(textView.enclosingScrollView as? MarkdownEditorScrollView)
    let layoutManager = try XCTUnwrap(textView.textLayoutManager)
    try await Task.sleep(for: .milliseconds(160))
    window.layoutIfNeeded()
    layoutManager.ensureLayout(for: layoutManager.documentRange)
    scrollView.invalidateDocumentHeight(immediately: true)
    scrollView.layoutSubtreeIfNeeded()
    let cachedHeight = try XCTUnwrap(scrollView.cachedDocumentHeightForTesting)
    XCTAssertGreaterThan(textView.frame.height, scrollView.documentVisibleRect.height * 2)

    scrollView.contentView.scroll(to: .zero)
    scrollView.reflectScrolledClipView(scrollView.contentView)
    let bodyStart =
      (textView.string as NSString).length - (initialDraft.bodyMarkdown as NSString).length
    let visibleRange = NSRange(location: bodyStart, length: 1)
    let visibleRect = try XCTUnwrap(
      MarkdownTextKit2RangeAdapter.rect(for: visibleRange, in: textView)
    )
    XCTAssertTrue(scrollView.documentVisibleRect.intersects(visibleRect))
    XCTAssertTrue(window.makeFirstResponder(textView))
    textView.setSelectedRange(visibleRange)
    let coordinator = try XCTUnwrap(textView.delegate as? MacMarkdownTextView.Coordinator)
    defer { coordinator.flushPendingBindingWrites() }
    coordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
    )
    scrollView.layoutSubtreeIfNeeded()

    XCTAssertEqual(
      try XCTUnwrap(scrollView.cachedDocumentHeightForTesting),
      cachedHeight,
      accuracy: 0.01
    )
    XCTAssertTrue(scrollView.documentVisibleRect.intersects(visibleRect))
  }

  func testMountedComposerLaysOutHeadingAndEmphasisFontsInTextStorage() async throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: fixture.root.appendingPathComponent("workbench.json")
      ),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    var initialDraft = try XCTUnwrap(store.selectedDraft)
    initialDraft.title = "标题层级"
    initialDraft.bodyMarkdown =
      "正文开头。\n\n# 一级标题\n\n## 二级标题\n\n### 三级标题\n\n正文 **粗体** 结尾。"
    store.updateDraft(initialDraft)
    let draft = try XCTUnwrap(store.draft(for: initialDraft.id))
    var boundDraft = draft
    let composer = MacMarkdownComposerView(
      draft: Binding(
        get: { store.draft(for: draft.id) ?? boundDraft },
        set: { updated in
          boundDraft = updated
          _ = store.updateDraftFromEditor(updated)
        }
      ),
      store: store
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: .titled,
      backing: .buffered,
      defer: false
    )
    window.contentView = NSHostingView(
      rootView:
        composer
        .environmentObject(WorkspaceSceneCommandRouter())
        .frame(width: 900, height: 700)
    )
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }

    let textView = try await mountedMarkdownTextView(in: window)
    try await Task.sleep(for: .milliseconds(600))
    window.layoutIfNeeded()
    window.displayIfNeeded()

    let storage = try XCTUnwrap(textView.textStorage)
    let source = textView.string as NSString
    func pointSize(of needle: String) throws -> CGFloat {
      let location = source.range(of: needle).location
      XCTAssertNotEqual(location, NSNotFound, needle)
      let font = try XCTUnwrap(
        storage.attribute(.font, at: location, effectiveRange: nil) as? NSFont
      )
      return font.pointSize
    }
    let body = try pointSize(of: "正文开头")
    let h1 = try pointSize(of: "一级标题")
    let h2 = try pointSize(of: "二级标题")
    let h3 = try pointSize(of: "三级标题")
    XCTAssertGreaterThan(h1, h2)
    XCTAssertGreaterThan(h2, h3)
    XCTAssertGreaterThan(h3, body)
    let boldFont = try XCTUnwrap(
      storage.attribute(.font, at: source.range(of: "粗体").location, effectiveRange: nil)
        as? NSFont
    )
    XCTAssertTrue(boldFont.fontDescriptor.symbolicTraits.contains(.bold))
  }

  func testMountedComposerEOFInputKeepsCaretInManuallyScrolledViewport() async throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 240,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
      )
    )
    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: fixture.imageURL)
    let persistence = WorkbenchPersistence(
      fileURL: fixture.root.appendingPathComponent("workbench.json")
    )
    let store = WorkbenchStore(
      persistence: persistence,
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: fixture.root.appendingPathComponent("KnowledgeLibrary")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: fixture.root.appendingPathComponent("ManagedAttachments")),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    var initialDraft = try XCTUnwrap(store.selectedDraft)
    let longBody =
      "![cover](cover.png)\n\n"
      + "行内公式 $E = mc^2$ 与图片都在这篇跨屏文章中。\n\n"
      + "$$\nE = mc^2 + \\frac{a}{b}\n$$\n\n"
      + (0..<96).map { index in
        "第 \(index) 段：编辑器需要保留文末输入位置，避免正文同步后把已滚动到末尾的视口拉回文章开头。"
      }.joined(separator: "\n\n")
    initialDraft.title = "文末输入视口回归"
    initialDraft.bodyMarkdown = longBody
    initialDraft.attachments = [
      DraftAttachment(
        originalFilename: "cover.png",
        relativePublishPath: "cover.png",
        repositoryPath: "cover.png",
        sourceFilePath: fixture.imageURL.path
      )
    ]
    store.updateDraft(initialDraft)

    let draft = try XCTUnwrap(store.draft(for: initialDraft.id))
    var boundDraft = draft
    let composer = MacMarkdownComposerView(
      draft: Binding(
        get: { store.draft(for: draft.id) ?? boundDraft },
        set: { updated in
          boundDraft = updated
          XCTAssertTrue(store.updateDraftFromEditor(updated))
        }
      ),
      store: store
    )
    let window = MarkdownEditorFocusedTestWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: .titled,
      backing: .buffered,
      defer: false
    )
    window.contentView = NSHostingView(
      rootView:
        composer
        .environmentObject(WorkspaceSceneCommandRouter())
        .frame(width: 900, height: 700)
    )
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }

    let textView = try await mountedMarkdownTextView(in: window)
    let scrollView = try XCTUnwrap(textView.enclosingScrollView as? MarkdownEditorScrollView)
    let layoutManager = try XCTUnwrap(textView.textLayoutManager)
    // The SwiftUI host first installs the representable with a provisional
    // width, then the editor's 75ms deferred reflow applies the window width.
    // Do not treat that startup layout as the viewport under test.
    try await Task.sleep(for: .milliseconds(160))
    window.layoutIfNeeded()
    scrollView.completeDeferredFrameReflow()
    window.displayIfNeeded()
    layoutManager.ensureLayout(for: layoutManager.documentRange)
    scrollView.invalidateDocumentHeight(immediately: true)
    scrollView.layoutSubtreeIfNeeded()

    let initialBodyOffset =
      (textView.string as NSString).length - (longBody as NSString).length
    XCTAssertGreaterThan(initialBodyOffset, 0)
    XCTAssertTrue(textView.string.contains("![cover](cover.png)"))
    XCTAssertTrue(textView.string.contains("$E = mc^2$"))
    XCTAssertGreaterThan(textView.frame.height, scrollView.documentVisibleRect.height * 2)

    let endBeforeInput = NSRange(location: (textView.string as NSString).length, length: 0)
    textView.setSelectedRange(endBeforeInput)
    let endBeforeInputRect = try XCTUnwrap(
      insertionGeometry(for: endBeforeInput, in: textView)
    )
    let viewport = scrollView.documentVisibleRect
    let maximumOriginY = max(0, textView.frame.height - viewport.height)
    scrollView.contentView.scroll(
      to: NSPoint(
        x: viewport.minX,
        y: min(maximumOriginY, max(0, endBeforeInputRect.midY - viewport.height * 0.6))
      )
    )
    scrollView.reflectScrolledClipView(scrollView.contentView)
    window.layoutIfNeeded()
    scrollView.completeDeferredFrameReflow()
    window.displayIfNeeded()
    XCTAssertTrue(scrollView.documentVisibleRect.intersects(endBeforeInputRect))
    XCTAssertGreaterThan(scrollView.documentVisibleRect.minY, 0)

    XCTAssertTrue(window.makeFirstResponder(textView))
    XCTAssertTrue(window.isKeyWindow, "Caret tracking requires the mounted window to be key.")
    XCTAssertTrue(window.firstResponder === textView)
    textView.insertText("X", replacementRange: textView.selectedRange())

    // The mounted coordinator coalesces native text and selection bindings for
    // 240ms. Wait through that production path, then let SwiftUI finish the
    // resulting document/layout update before inspecting the viewport.
    try await Task.sleep(for: .milliseconds(400))
    window.layoutIfNeeded()
    scrollView.completeDeferredFrameReflow()
    window.displayIfNeeded()

    let expectedBody = longBody + "X"
    let expectedDocumentEnd = NSRange(
      location: (textView.string as NSString).length,
      length: 0
    )
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, expectedBody)
    XCTAssertTrue(textView.string.hasSuffix(expectedBody))
    XCTAssertEqual(textView.selectedRange(), expectedDocumentEnd)
    // Measuring insertion geometry can complete lazy TextKit layout. Capture
    // the viewport afterwards so both rectangles describe that same layout.
    let caretRect = try XCTUnwrap(
      insertionGeometry(for: expectedDocumentEnd, in: textView)
    )
    let viewportAfterInput = scrollView.documentVisibleRect
    XCTAssertTrue(
      viewportAfterInput.intersects(caretRect),
      "The EOF caret must remain visible: viewport=\(viewportAfterInput), caret=\(caretRect), "
        + "height=\(textView.frame.height), cached=\(String(describing: scrollView.cachedDocumentHeightForTesting)), "
        + "key=\(window.isKeyWindow), responder=\(window.firstResponder === textView)."
    )
    XCTAssertGreaterThan(scrollView.documentVisibleRect.minY, 0)

    let appendedLines = "\n尾部新增第一行\n尾部新增第二行"
    textView.insertText(appendedLines, replacementRange: textView.selectedRange())
    try await Task.sleep(for: .milliseconds(400))
    window.layoutIfNeeded()
    scrollView.completeDeferredFrameReflow()
    window.displayIfNeeded()

    let bodyAfterAppend = expectedBody + appendedLines
    let endAfterAppend = NSRange(location: (textView.string as NSString).length, length: 0)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, bodyAfterAppend)
    XCTAssertEqual(textView.selectedRange(), endAfterAppend)
    let caretAfterAppend = try XCTUnwrap(insertionGeometry(for: endAfterAppend, in: textView))
    let viewportAfterAppend = scrollView.documentVisibleRect
    // Rich attachments and lazy usage estimates can revise earlier height.
    // The live scroll extent must contain EOF; exact append/delete growth is
    // covered separately with fixed-font text and production geometry updates.
    XCTAssertGreaterThanOrEqual(textView.frame.maxY + 1, caretAfterAppend.maxY)
    XCTAssertTrue(
      viewportAfterAppend.intersects(caretAfterAppend)
    )

    let appendedRange = NSRange(
      location: endAfterAppend.location - (appendedLines as NSString).length,
      length: (appendedLines as NSString).length
    )
    textView.setSelectedRange(appendedRange)
    textView.insertText("", replacementRange: textView.selectedRange())
    try await Task.sleep(for: .milliseconds(400))
    window.layoutIfNeeded()
    scrollView.completeDeferredFrameReflow()
    window.displayIfNeeded()

    let endAfterDeletion = NSRange(location: (textView.string as NSString).length, length: 0)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, expectedBody)
    XCTAssertEqual(textView.selectedRange(), endAfterDeletion)
    let caretAfterDeletion = try XCTUnwrap(
      insertionGeometry(for: endAfterDeletion, in: textView)
    )
    let viewportAfterDeletion = scrollView.documentVisibleRect
    XCTAssertGreaterThanOrEqual(textView.frame.maxY + 1, caretAfterDeletion.maxY)
    XCTAssertTrue(
      viewportAfterDeletion.intersects(caretAfterDeletion)
    )

    var burstBody = expectedBody
    for index in 0..<8 {
      let nextLine = "\nFast input \(index)"
      textView.insertText(nextLine, replacementRange: textView.selectedRange())
      burstBody += nextLine
      // Render each input frame without waiting for a typing pause or the
      // background syntax/attachment height debounce.
      scrollView.layoutSubtreeIfNeeded()
      let burstEnd = NSRange(location: (textView.string as NSString).length, length: 0)
      let burstCaret = try XCTUnwrap(insertionGeometry(for: burstEnd, in: textView))
      let burstViewport = scrollView.documentVisibleRect
      XCTAssertTrue(
        burstViewport.intersects(burstCaret),
        "New lines must stay visible while input continues without a debounce pause."
      )
    }
    try await Task.sleep(for: .milliseconds(400))
    window.layoutIfNeeded()
    let settledBurstCaret = try XCTUnwrap(
      insertionGeometry(for: textView.selectedRange(), in: textView)
    )
    let settledBurstViewport = scrollView.documentVisibleRect
    XCTAssertTrue(settledBurstViewport.intersects(settledBurstCaret))
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, burstBody)

    // Complete the input event's native viewport layout before delivering a
    // separate wheel event. Directly changing clip bounds inside insertText's
    // pending layout is not a user scroll and leaves TextKit's reveal queued.
    textView.insertText("\nUser scroll wins", replacementRange: textView.selectedRange())
    scrollView.layoutSubtreeIfNeeded()
    let originBeforeWheel = scrollView.contentView.bounds.minY
    // A zero-delta wheel event still runs the scroll view's reveal
    // cancellation, but gives AppKit's display-link scrolling animator no
    // distance to consume later; a large synthetic delta was animated after
    // the test set the user-chosen origin below and scrolled to the top.
    let wheelEvent = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
        wheel1: 0, wheel2: 0, wheel3: 0
      ).flatMap { NSEvent(cgEvent: $0) }
    )
    // Reproduce a deferred caret reveal that a user scroll must supersede.
    scrollView.requestSelectionReveal()
    scrollView.scrollWheel(with: wheelEvent)
    // Synthetic wheel events need not run AppKit's native input tracking in
    // XCTest. Exercise our wheel cancellation path, then set the viewport
    // chosen by that user gesture independently of native event delivery.
    let requestedOrigin = max(0, originBeforeWheel - 120)
    scrollView.contentView.scroll(
      to: NSPoint(x: scrollView.contentView.bounds.minX, y: requestedOrigin)
    )
    scrollView.reflectScrolledClipView(scrollView.contentView)
    try await Task.sleep(for: .milliseconds(400))
    window.layoutIfNeeded()
    let chosenOrigin = scrollView.contentView.bounds.minY
    XCTAssertEqual(chosenOrigin, requestedOrigin, accuracy: 1)
    XCTAssertLessThan(chosenOrigin, originBeforeWheel)
    scrollView.invalidateDocumentHeight(immediately: true)
    scrollView.layoutSubtreeIfNeeded()
    XCTAssertEqual(scrollView.contentView.bounds.minY, chosenOrigin, accuracy: 1)
    XCTAssertEqual(
      store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown,
      burstBody + "\nUser scroll wins"
    )
  }

  private func insertionGeometry(for range: NSRange, in textView: NSTextView) -> NSRect? {
    guard range.length == 0,
      let layoutManager = textView.textLayoutManager,
      let textRange = MarkdownTextKit2RangeAdapter.textRange(for: range, in: textView)
    else { return nil }

    layoutManager.ensureLayout(for: textRange)
    var insertionRect: NSRect?
    layoutManager.enumerateTextSegments(
      in: textRange,
      type: .standard,
      options: []
    ) { _, rect, _, _ in
      // EOF insertion geometry is intentionally zero-width. Its line height
      // is still meaningful and must not be discarded as an empty NSRect.
      guard rect.height > 0 else { return true }
      insertionRect = NSRect(
        x: rect.minX + textView.textContainerOrigin.x,
        y: rect.minY + textView.textContainerOrigin.y,
        width: max(rect.width, 1),
        height: rect.height
      )
      return false
    }
    if let insertionRect { return insertionRect }

    let screenRect = textView.firstRect(forCharacterRange: range, actualRange: nil)
    guard screenRect.height > 0 else { return nil }
    let windowRect = textView.window?.convertFromScreen(screenRect) ?? screenRect
    let viewRect = textView.convert(windowRect, from: nil)
    return NSRect(
      x: viewRect.minX,
      y: viewRect.minY,
      width: max(viewRect.width, 1),
      height: viewRect.height
    )
  }

  private func advanceBindingFlush(
    _ clock: ManualClock,
    coordinator: MacMarkdownTextView.Coordinator
  ) async {
    await clock.waitForPendingSleepCount(1)
    clock.advance(by: DebounceIntervals.markdownBindingFlush)
    await coordinator.waitForPendingBindingFlush()
    await Task.yield()
  }

  private func mountedMarkdownTextView(in window: NSWindow) async throws
    -> DroppableMarkdownTextView
  {
    for _ in 0..<40 {
      if let textView = markdownTextView(in: window.contentView) {
        return textView
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw NSError(
      domain: "MarkdownEditorAppKitInteractionExplicitEditTests",
      code: 1,
      userInfo: [
        NSLocalizedDescriptionKey: "Mounted Composer did not install its native text view."
      ]
    )
  }

  private func markdownTextView(in view: NSView?) -> DroppableMarkdownTextView? {
    guard let view else { return nil }
    if let textView = view as? DroppableMarkdownTextView { return textView }
    for subview in view.subviews {
      if let textView = markdownTextView(in: subview) {
        return textView
      }
    }
    return nil
  }
}

@MainActor
final class MarkdownComposerAttachmentInsertionTests: MarkdownEditorAppKitInteractionTestCase {
  private let selectionEditingService = MarkdownComposerSelectionEditingService()

  func testAttachmentAdmissionRunsOnlyAfterLiveTextValidationAndCanRejectWithoutEditing() {
    let coordinator = makeCoordinator(source: "原文", bodyMarkdown: "原文", bodyUTF16Offset: 0)
    let view = makeTextView()
    view.string = "后来的编辑"
    let edit = MarkdownSmartEdit(
      replacedRange: NSRange(location: 1, length: 0), replacement: "图片",
      selectedRange: NSRange(location: 3, length: 0)
    )
    var admissionCount = 0
    let staleOutcome = coordinator.handle(
      MarkdownTextEditRequest(expectedText: "原文", edit: edit), in: view,
      beforeApply: { _ in
        admissionCount += 1
        return true
      }
    )
    XCTAssertEqual(staleOutcome?.wasApplied, false)
    XCTAssertEqual(admissionCount, 0)
    XCTAssertEqual(view.string, "后来的编辑")

    view.string = "原文"
    let deniedOutcome = coordinator.handle(
      MarkdownTextEditRequest(expectedText: "原文", edit: edit), in: view,
      beforeApply: { _ in
        admissionCount += 1
        return false
      }
    )
    XCTAssertEqual(deniedOutcome?.wasApplied, false)
    XCTAssertEqual(admissionCount, 1)
    XCTAssertEqual(view.string, "原文")
  }

  func testEmptyMiddleSelectionPreservesItsCaretForRawReplacement() {
    let mutation = selectionEditingService.replacingRawSelection(
      in: makeDraft(body: "甲乙丙"),
      selectedRange: NSRange(location: 1, length: 0),
      with: "X"
    )

    XCTAssertEqual(mutation.draft.bodyMarkdown, "甲X乙丙")
    XCTAssertEqual(mutation.selectedRange, NSRange(location: 2, length: 0))
  }

  func testNonemptySelectionIsReplacedRatherThanAppended() {
    let mutation = selectionEditingService.replacingRawSelection(
      in: makeDraft(body: "甲乙丙"),
      selectedRange: NSRange(location: 1, length: 1),
      with: "X"
    )

    XCTAssertEqual(mutation.draft.bodyMarkdown, "甲X丙")
    XCTAssertEqual(mutation.selectedRange, NSRange(location: 2, length: 0))
  }

  func testEmptyEndSelectionStillAppends() {
    let mutation = selectionEditingService.replacingRawSelection(
      in: makeDraft(body: "甲乙丙"),
      selectedRange: NSRange(location: 3, length: 0),
      with: "X"
    )

    XCTAssertEqual(mutation.draft.bodyMarkdown, "甲乙丙X")
    XCTAssertEqual(mutation.selectedRange, NSRange(location: 4, length: 0))
  }

  func testAttachmentSnapshotUsesOriginalSelectionAfterLaterCaretMove() {
    let snapshot = MarkdownComposerAttachmentInsertionSnapshot(
      bodyMarkdown: "甲乙丙",
      selectedRange: NSRange(location: 1, length: 0),
      bodyRevision: 7,
      editorMetadataRevision: 3,
      selectionEditingService: selectionEditingService
    )
    let mutation = snapshot.replacingSelection(
      in: makeDraft(body: "甲乙丙"),
      with: "![图](image.png)",
      selectionEditingService: selectionEditingService
    )

    XCTAssertEqual(mutation.draft.bodyMarkdown, "甲\n![图](image.png)\n乙丙")
    XCTAssertEqual(
      mutation.selectedRange,
      NSRange(location: ("甲\n![图](image.png)\n" as NSString).length, length: 0)
    )
  }

  func testAttachmentSnapshotRejectsChangedBodyOrRevision() {
    let snapshot = MarkdownComposerAttachmentInsertionSnapshot(
      bodyMarkdown: "正文",
      selectedRange: NSRange(location: 1, length: 0),
      bodyRevision: 7,
      editorMetadataRevision: 3,
      selectionEditingService: selectionEditingService
    )

    XCTAssertTrue(
      snapshot.matches(bodyMarkdown: "正文", bodyRevision: 7, editorMetadataRevision: 3)
    )
    XCTAssertFalse(
      snapshot.matches(bodyMarkdown: "新正文", bodyRevision: 7, editorMetadataRevision: 3)
    )
    XCTAssertFalse(
      snapshot.matches(bodyMarkdown: "正文", bodyRevision: 8, editorMetadataRevision: 3)
    )
    XCTAssertFalse(
      snapshot.matches(bodyMarkdown: "正文", bodyRevision: 7, editorMetadataRevision: 4)
    )
  }

  func testAttachmentSnapshotInsertionUsesNativeUndoPath() throws {
    let originalBody = "甲乙丙"
    let body = originalBody + "Z"
    let snapshot = MarkdownComposerAttachmentInsertionSnapshot(
      bodyMarkdown: body,
      selectedRange: NSRange(location: 1, length: 0),
      bodyRevision: 0,
      editorMetadataRevision: 0,
      selectionEditingService: selectionEditingService
    )
    let mutation = snapshot.replacingSelection(
      in: makeDraft(body: body),
      with: "![图](image.png)",
      selectionEditingService: selectionEditingService
    )
    let coordinator = makeCoordinator(
      source: originalBody,
      bodyMarkdown: originalBody,
      bodyUTF16Offset: 0
    )
    let view = makeTextView()
    view.string = originalBody
    view.allowsUndo = true
    view.delegate = coordinator
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.contentView = view
    window.makeFirstResponder(view)
    defer { window.orderOut(nil) }

    let undoManager = try XCTUnwrap(view.undoManager)
    // Typing and an asynchronous import finish in separate user events.
    // Model those event groups explicitly in this synchronous AppKit fixture.
    undoManager.groupsByEvent = false
    undoManager.beginUndoGrouping()
    view.setSelectedRange(NSRange(location: (originalBody as NSString).length, length: 0))
    view.insertText("Z", replacementRange: view.selectedRange())
    undoManager.endUndoGrouping()
    XCTAssertEqual(view.string, body)
    XCTAssertTrue(view.undoManager?.canUndo == true)
    view.breakUndoCoalescing()

    let edit = try XCTUnwrap(
      MarkdownTextMutationService.edit(
        from: body,
        to: mutation.draft.bodyMarkdown,
        selectedRange: mutation.selectedRange
      )
    )
    let request = MarkdownTextEditRequest(
      expectedText: body,
      edit: edit
    )

    undoManager.beginUndoGrouping()
    XCTAssertEqual(coordinator.handle(request, in: view)?.wasApplied, true)
    undoManager.endUndoGrouping()
    XCTAssertEqual(view.string, mutation.draft.bodyMarkdown)
    XCTAssertEqual(view.selectedRange(), mutation.selectedRange)
    XCTAssertTrue(view.undoManager?.canUndo == true)
    view.undoManager?.undo()
    XCTAssertEqual(view.string, body)
    XCTAssertTrue(view.undoManager?.canUndo == true)
    view.undoManager?.undo()
    XCTAssertEqual(view.string, originalBody)
  }

  private func makeDraft(body: String) -> ArticleDraft {
    ArticleDraft(siteProfileID: UUID(), title: "附件插入", bodyMarkdown: body)
  }
}

/// The command-line XCTest host cannot reliably activate through WindowServer.
/// Supply the active-window precondition while retaining real mounted AppKit
/// layout, first-responder handling and user-scroll cancellation.
@MainActor
private final class MarkdownEditorFocusedTestWindow: NSWindow {
  override var isKeyWindow: Bool { true }
}

/// Synthetic coordinators and isolated persistence only; these tests do not
/// mount a SwiftUI view, create a window, or exercise the application delegate.
@MainActor
final class MarkdownEditorTerminationSessionSaveTests: XCTestCase {
  func testOrdinaryBindingFlushThenTerminationReloadsSessionSnapshot() async throws {
    let fixture = try SessionPersistenceFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    let draft = try XCTUnwrap(store.selectedDraft)
    let owner = UUID()
    let clock = ManualClock()
    let sessionSave = MacMarkdownEditorSessionSaveCoordinator(draftID: draft.id, clock: clock)
    defer { sessionSave.deactivate() }
    let invalidDocument = "---\ntitle broken\n---\n\(draft.bodyMarkdown)"
    var text = "original"
    let coordinator = makeCoordinator(
      text: Binding(
        get: { text },
        set: { updated in
          text = updated
          // Model the normal document observer: its immutable session snapshot
          // is scheduled after native publication, before the 220ms save fires.
          let state = MarkdownEditorSessionState(
            findQuery: "synthetic query", invalidFrontMatterDocument: updated,
            invalidFrontMatterBaseBodyMarkdown: draft.bodyMarkdown,
            invalidFrontMatterRecoveryOwnerWindowID: owner
          )
          sessionSave.schedule(for: draft.id) {
            store.updateMarkdownEditorSessionState(
              state, for: draft.id, bodyUTF16Count: (draft.bodyMarkdown as NSString).length,
              windowID: owner)
          }
        })
    )
    defer { MacMarkdownEditorTerminationFlushRegistry.unregister(coordinator) }
    coordinator.pendingTextBindingValue = invalidDocument
    coordinator.flushPendingBindingWrites()
    await clock.waitForSleepCount(1)
    XCTAssertNil(coordinator.pendingTextBindingValue)
    XCTAssertNil(store.markdownEditorSessionState(for: draft.id).invalidFrontMatterDocument)

    MacMarkdownEditorTerminationFlushRegistry.flushPendingWritesForTermination()
    XCTAssertEqual(
      store.markdownEditorSessionState(for: draft.id).invalidFrontMatterDocument,
      invalidDocument)
    let result = await store.prepareForSafeTermination()
    XCTAssertEqual(result, .saved)
    XCTAssertTrue(
      MacMarkdownEditorTerminationFlushRegistry.validate(
        store.validatePreparedSafeTermination))
    let reloaded = fixture.makeStore().markdownEditorSessionState(for: draft.id)
    XCTAssertEqual(reloaded.invalidFrontMatterRecoveryRecords?[owner]?.document, invalidDocument)
    XCTAssertEqual(reloaded.findQuery, "synthetic query")
    clock.advance(by: .seconds(1))
    await sessionSave.waitForPendingSave()
    XCTAssertTrue(store.validatePreparedSafeTermination())
  }

  func testTerminationDrainsSessionWithoutAnyNativeTextCoordinator() async {
    let draftID = UUID()
    let clock = ManualClock()
    let sessionSave = MacMarkdownEditorSessionSaveCoordinator(draftID: draftID, clock: clock)
    var commits = 0
    sessionSave.schedule(for: draftID) { commits += 1 }
    await clock.waitForSleepCount(1)
    MacMarkdownEditorTerminationFlushRegistry.flushPendingWritesForTermination()
    XCTAssertEqual(commits, 1)
    MacMarkdownEditorTerminationFlushRegistry.flushPendingWritesForTermination()
    clock.advance(by: .seconds(1))
    await sessionSave.waitForPendingSave()
    XCTAssertEqual(commits, 1)
  }

  func testDraftSwitchFlushesOutgoingSnapshotWithoutReadingDestinationState() async {
    let oldDraftID = UUID()
    let newDraftID = UUID()
    let clock = ManualClock()
    let sessionSave = MacMarkdownEditorSessionSaveCoordinator(draftID: oldDraftID, clock: clock)
    var records: [UUID: String] = [:]
    let outgoingSnapshot = "outgoing session"
    sessionSave.schedule(for: oldDraftID) { records[oldDraftID] = outgoingSnapshot }
    await clock.waitForSleepCount(1)
    // The Binding is already B while onChange still asks to flush A.
    sessionSave.flush(for: oldDraftID, visibleDraftID: newDraftID) {
      XCTFail("Must not construct the old draft's snapshot from the new view")
      return { records[oldDraftID] = "destination session" }
    }
    XCTAssertEqual(records, [oldDraftID: outgoingSnapshot])
    sessionSave.activate(for: newDraftID)
    sessionSave.schedule(for: oldDraftID) { XCTFail("Stale draft save was admitted") }
    sessionSave.schedule(for: newDraftID) { records[newDraftID] = "destination session" }
    await clock.waitForSleepCount(2)
    clock.advance(by: .milliseconds(220))
    await sessionSave.waitForPendingSave()
    XCTAssertEqual(records, [oldDraftID: outgoingSnapshot, newDraftID: "destination session"])
  }

  func testCurrentDraftFlushCapturesLatestStateAndRejectsWrongDraft() async {
    let draftID = UUID()
    let clock = ManualClock()
    let sessionSave = MacMarkdownEditorSessionSaveCoordinator(draftID: draftID, clock: clock)
    var commits: [String] = []
    sessionSave.schedule(for: draftID) { commits.append("older snapshot") }
    await clock.waitForSleepCount(1)
    sessionSave.flush(for: UUID(), visibleDraftID: draftID) {
      XCTFail("A different draft cannot read this session")
      return {}
    }
    sessionSave.flush(for: draftID, visibleDraftID: draftID) {
      { commits.append("latest snapshot") }
    }
    clock.advance(by: .seconds(1))
    await sessionSave.waitForPendingSave()
    XCTAssertEqual(commits, ["latest snapshot"])
  }

  func testCancelledTaskCannotClearReplacementSaveAfterWakeup() async {
    let draftID = UUID()
    let clock = ManualClock()
    let sessionSave = MacMarkdownEditorSessionSaveCoordinator(draftID: draftID, clock: clock)
    var commits: [String] = []
    sessionSave.schedule(for: draftID) { commits.append("cancelled") }
    await clock.waitForSleepCount(1)
    clock.advance(by: .milliseconds(220))
    // The first task is ready to resume, but has not resumed on MainActor.
    sessionSave.schedule(for: draftID) { commits.append("replacement") }
    await clock.waitForSleepCount(2)
    clock.advance(by: .milliseconds(220))
    await sessionSave.waitForPendingSave()
    XCTAssertEqual(commits, ["replacement"])
  }

  func testDeactivateFlushesOnceAndUnregistersUntilReactivated() async {
    let draftID = UUID()
    let clock = ManualClock()
    let sessionSave = MacMarkdownEditorSessionSaveCoordinator(draftID: draftID, clock: clock)
    var commits: [String] = []
    sessionSave.schedule(for: draftID) { commits.append("outgoing") }
    await clock.waitForSleepCount(1)
    sessionSave.deactivate()
    sessionSave.schedule(for: draftID) { XCTFail("Inactive session accepted work") }
    MacMarkdownEditorTerminationFlushRegistry.flushPendingWritesForTermination()
    XCTAssertEqual(commits, ["outgoing"])
    sessionSave.activate(for: draftID)
    sessionSave.schedule(for: draftID) { commits.append("restored") }
    MacMarkdownEditorTerminationFlushRegistry.flushPendingWritesForTermination()
    clock.advance(by: .seconds(1))
    await sessionSave.waitForPendingSave()
    XCTAssertEqual(commits, ["outgoing", "restored"])
  }

  func testWeakRegistrationDoesNotRetainAbandonedSession() async {
    let draftID = UUID()
    let clock = ManualClock()
    var sessionSave: MacMarkdownEditorSessionSaveCoordinator? =
      MacMarkdownEditorSessionSaveCoordinator(draftID: draftID, clock: clock)
    let weakSession = { [weak sessionSave] in sessionSave }
    sessionSave?.schedule(for: draftID) { XCTFail("Abandoned session was committed") }
    await clock.waitForSleepCount(1)
    sessionSave = nil
    XCTAssertNil(weakSession())
    MacMarkdownEditorTerminationFlushRegistry.flushPendingWritesForTermination()
    clock.advance(by: .seconds(1))
  }

  func testMultipleWindowsPreserveSeparateRecoveryRecordsAndDrafts() async throws {
    let fixture = try SessionPersistenceFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    let firstDraft = try XCTUnwrap(store.selectedDraft)
    let secondDraftID = store.createDraftWithoutChangingSelection()
    let owners = [UUID(), UUID(), UUID()]
    let draftIDs = [firstDraft.id, firstDraft.id, secondDraftID]
    let clocks = owners.map { _ in ManualClock() }
    let sessions = draftIDs.enumerated().map {
      MacMarkdownEditorSessionSaveCoordinator(draftID: $0.element, clock: clocks[$0.offset])
    }
    defer {
      for session in sessions { session.deactivate() }
    }
    for index in sessions.indices {
      let draftID = draftIDs[index]
      let owner = owners[index]
      let state = MarkdownEditorSessionState(
        invalidFrontMatterDocument: "synthetic invalid document \(index)",
        invalidFrontMatterRecoveryOwnerWindowID: owner)
      sessions[index].schedule(for: draftID) {
        store.updateMarkdownEditorSessionState(
          state, for: draftID, bodyUTF16Count: 0,
          windowID: owner)
      }
      await clocks[index].waitForSleepCount(1)
    }
    MacMarkdownEditorTerminationFlushRegistry.flushPendingWritesForTermination()
    let result = await store.prepareForSafeTermination()
    XCTAssertEqual(result, .saved)
    let reloaded = fixture.makeStore()
    for index in sessions.indices {
      XCTAssertEqual(
        reloaded.markdownEditorSessionState(for: draftIDs[index])
          .invalidFrontMatterRecoveryRecords?[owners[index]]?.document,
        "synthetic invalid document \(index)")
    }
    XCTAssertNil(
      reloaded.markdownEditorSessionState(for: secondDraftID)
        .invalidFrontMatterRecoveryRecords?[owners[0]])
  }

  func testNativeTerminationFlushPublishesSelectionBeforeDocumentAndSessionCommit() {
    var text = "old"
    var selection = NSRange(location: 0, length: 0)
    let coordinator = makeCoordinator(
      text: Binding(get: { text }, set: { text = $0 }),
      selection: Binding(get: { selection }, set: { selection = $0 }))
    defer { MacMarkdownEditorTerminationFlushRegistry.unregister(coordinator) }
    var events: [String] = []
    coordinator.onDocumentTextCommitted = { _, _ in
      XCTAssertEqual(selection, NSRange(location: 2, length: 0))
      events.append("document")
    }
    coordinator.onTerminationSessionFlush = {
      XCTAssertEqual(selection, NSRange(location: 2, length: 0))
      events.append("session")
    }
    coordinator.pendingTextBindingValue = "new"
    coordinator.pendingSelectedRangeBindingValue = NSRange(location: 2, length: 0)
    MacMarkdownEditorTerminationFlushRegistry.flushPendingWritesForTermination()
    XCTAssertEqual(events, ["document", "session"])
    events.removeAll()
    MacMarkdownEditorTerminationFlushRegistry.flushPendingWritesForTermination()
    XCTAssertEqual(events, ["session"])
  }

  func testRepeatedTerminationValidationKeepsSharedDraftWindowOrder() async throws {
    let fixture = try SessionPersistenceFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    let draft = try XCTUnwrap(store.selectedDraft)
    let owners = [UUID(), UUID()]
    var calls: [Int] = []
    let first = makeCoordinator(text: .constant("first"))
    let second = makeCoordinator(text: .constant("second"))
    defer {
      MacMarkdownEditorTerminationFlushRegistry.unregister(first)
      MacMarkdownEditorTerminationFlushRegistry.unregister(second)
    }
    for (index, coordinator) in [first, second].enumerated() {
      coordinator.onTerminationSessionFlush = {
        calls.append(index)
        let state = MarkdownEditorSessionState(
          findQuery: "window-\(index)",
          invalidFrontMatterDocument: "invalid-\(index)",
          invalidFrontMatterRecoveryOwnerWindowID: owners[index]
        )
        store.updateMarkdownEditorSessionState(
          state, for: draft.id, bodyUTF16Count: 0, windowID: owners[index])
      }
    }
    MacMarkdownEditorTerminationFlushRegistry.flushPendingWritesForTermination()
    XCTAssertEqual(calls, [0, 1])
    let result = await store.prepareForSafeTermination()
    XCTAssertEqual(result, .saved)
    for _ in 0..<3 {
      calls.removeAll()
      XCTAssertTrue(
        MacMarkdownEditorTerminationFlushRegistry.validate(
          store.validatePreparedSafeTermination))
      XCTAssertEqual(calls, [0, 1])
    }
    let saved = fixture.makeStore().markdownEditorSessionState(for: draft.id)
    XCTAssertEqual(saved.findQuery, "window-1")
    XCTAssertEqual(saved.invalidFrontMatterRecoveryRecords?[owners[0]]?.document, "invalid-0")
    XCTAssertEqual(saved.invalidFrontMatterRecoveryRecords?[owners[1]]?.document, "invalid-1")
  }

  private func makeCoordinator(
    text: Binding<String>, selection: Binding<NSRange> = .constant(NSRange(location: 0, length: 0))
  ) -> MacMarkdownTextView.Coordinator {
    MacMarkdownTextView.Coordinator(
      text: text, bodyMarkdown: "", bodyUTF16Offset: 0,
      selectedRange: selection, isFrontMatterSelection: .constant(false),
      comfortConfiguration: MarkdownEditorComfortConfiguration(), diagnostics: [],
      onStatisticsChanged: { _ in }, onPasteMessage: { _ in },
      onScrollPositionChanged: { _ in }, onDroppedFiles: { _ in })
  }
}

@MainActor
private final class SessionPersistenceFixture {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(
    "MarkdownTerminationSessionSave-\(UUID().uuidString)", isDirectory: true)
  let suiteName = "MarkdownTerminationSessionSave.\(UUID().uuidString)"
  let defaults: UserDefaults

  init() throws {
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
  }

  func makeStore() -> WorkbenchStore {
    WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("knowledge")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("attachments")),
      rssReaderFileURL: root.appendingPathComponent("rss.json"),
      workspaceBackupDirectoryURL: root.appendingPathComponent("backups"),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults))
  }

  func remove() {
    defaults.removePersistentDomain(forName: suiteName)
    if FileManager.default.fileExists(atPath: root.path) {
      do { try FileManager.default.removeItem(at: root) } catch {
        XCTFail("Could not remove synthetic session fixture: \(error)")
      }
    }
  }
}

extension MarkdownRejectedBodyEditTests {
  func testHostedComposerOpensRetainedRejectedBody() async throws {
    let fixture = try SessionPersistenceFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    let draft = try XCTUnwrap(store.selectedDraft)
    let session = makeSession(body: draft.bodyMarkdown)
    let rejectedBody = "另一个窗口未采用的合成正文 📝\n保留这一行。"
    XCTAssertEqual(
      session.retainRejectedBodyEdit(
        rejectedBody, draftID: draft.id, windowID: UUID(), baseRevision: 0, currentRevision: 1),
      .retained)
    let composer = MacMarkdownComposerView(
      draft: .constant(draft), store: store, editorSessionState: session)
    let ui = EditorAccessibilityFixture(
      composer.environmentObject(WorkspaceSceneCommandRouter()))
    defer { ui.tearDown() }

    try await ui.wait { ui.element(identifier: "markdown-rejected-body-view") != nil }
    try ui.press(identifier: "markdown-rejected-body-view")
    try await ui.wait {
      ui.element(identifier: "markdown-rejected-body-source", includePopovers: true) != nil
    }
    XCTAssertTrue(
      ui.elements(includePopovers: true).contains {
        $0.accessibilityLabel() == rejectedBody
          || ($0.accessibilityValue() as? String) == rejectedBody
      })
  }

  func testTwoWindowRejectionRetainsExactBodyWithoutChangingAcceptedBufferDiskOrRecovery()
    async throws
  {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MarkdownRejectedBodyEdit-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fileURL = root.appendingPathComponent("workbench.json")
    let suiteName = "MarkdownRejectedBodyEdit.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("knowledge")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("attachments")),
      rssReaderFileURL: root.appendingPathComponent("rss.json"),
      workspaceBackupDirectoryURL: root.appendingPathComponent("backups"),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults),
      newArticleFrontMatterPreset: { "" })
    store.createDraft()
    let draft = try XCTUnwrap(store.selectedDraft)
    store.save()
    await store.waitForPendingSave()
    let savedBytes = try Data(contentsOf: fileURL)
    let firstWindowID = UUID()
    let secondWindowID = UUID()
    let firstWindow = makeSession(body: draft.bodyMarkdown)
    let secondWindow = makeSession(body: draft.bodyMarkdown)
    secondWindow.invalidFrontMatterBaseBodyMarkdown = "independent existing recovery"

    let accepted = try XCTUnwrap(
      store.stageDraftBody(
        "Accepted in first window", for: draft.id, baseRevision: firstWindow.liveBodyRevision))
    XCTAssertTrue(accepted.wasAccepted)
    let existingRecovery = try XCTUnwrap(store.draftRecoveryRecords[draft.id])
    let rejectedBody = "Second window\r\nUnicode: 📝 e\u{301}\nexact trailing space \n"
    let rejected = try XCTUnwrap(
      store.stageDraftBody(
        rejectedBody, for: draft.id, baseRevision: secondWindow.liveBodyRevision,
        replacingBaseBody: secondWindow.liveBodyMarkdown))
    XCTAssertFalse(rejected.wasAccepted)

    // The bridge performs this handoff before resetting the editor to buffer.
    XCTAssertEqual(
      secondWindow.retainRejectedBodyEdit(
        rejectedBody, draftID: draft.id, windowID: secondWindowID,
        baseRevision: secondWindow.liveBodyRevision, currentRevision: rejected.buffer.revision),
      .retained)
    secondWindow.editorBody = rejected.buffer.bodyMarkdown
    secondWindow.liveBodyMarkdown = rejected.buffer.bodyMarkdown
    secondWindow.liveBodyRevision = rejected.buffer.revision

    let candidate = try XCTUnwrap(secondWindow.rejectedBodyEdit)
    XCTAssertEqual(Array(candidate.bodyMarkdown.utf8), Array(rejectedBody.utf8))
    XCTAssertEqual(candidate.draftID, draft.id)
    XCTAssertEqual(candidate.windowID, secondWindowID)
    XCTAssertNotEqual(candidate.windowID, firstWindowID)
    XCTAssertEqual(candidate.baseRevision, 0)
    XCTAssertEqual(candidate.currentRevision, accepted.buffer.revision)
    XCTAssertNil(firstWindow.rejectedBodyEdit)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id), accepted.buffer)
    XCTAssertEqual(store.draft(for: draft.id)?.bodyMarkdown, draft.bodyMarkdown)
    XCTAssertEqual(try Data(contentsOf: fileURL), savedBytes)
    XCTAssertEqual(store.draftRecoveryRecords[draft.id], existingRecovery)
    XCTAssertEqual(secondWindow.invalidFrontMatterBaseBodyMarkdown, "independent existing recovery")
  }
}

extension MarkdownRejectedBodyEditTests {
  func testHostedTwoWindowNativeConflictPreservesBothBodiesAfterClosingWindows() async throws {
    let fixture = try SessionPersistenceFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    let draft = try XCTUnwrap(store.selectedDraft)
    let first = HostedMarkdownComposer(store: store, draft: draft, defaults: fixture.defaults)
    let second = HostedMarkdownComposer(store: store, draft: draft, defaults: fixture.defaults)
    defer {
      first.close()
      second.close()
    }
    let firstTextView = try await first.nativeEditor()
    let secondTextView = try await second.nativeEditor()
    let firstCoordinator = try XCTUnwrap(firstTextView.delegate as? MacMarkdownTextView.Coordinator)
    let secondCoordinator = try XCTUnwrap(
      secondTextView.delegate as? MacMarkdownTextView.Coordinator)
    let acceptedBody = "获胜窗口 📝\r\naccepted e\u{301} \n"
    let rejectedBody = "未采用窗口 🧑🏽‍💻\r\nrejected e\u{301} \n"
    XCTAssertNotEqual(first.windowSession.windowID, second.windowSession.windowID)
    XCTAssertEqual(first.editorSession.liveBodyRevision, second.editorSession.liveBodyRevision)

    // Both native controls still render the same revision. Deliver their user
    // edits in one MainActor turn, before SwiftUI can refresh the other window.
    first.replaceBody(acceptedBody, in: firstTextView, coordinator: firstCoordinator)
    second.replaceBody(rejectedBody, in: secondTextView, coordinator: secondCoordinator)
    let captured = try XCTUnwrap(second.editorSession.rejectedBodyEdit)
    let recoveryID = try XCTUnwrap(captured.recoveryDraftID)
    XCTAssertTrue(captured.isPersisted)
    XCTAssertEqual(captured.windowID, second.windowSession.windowID)
    XCTAssertEqual(Array(captured.bodyMarkdown.utf8), Array(rejectedBody.utf8))
    XCTAssertEqual(second.editorSession.editorBody, acceptedBody)
    XCTAssertNil(first.editorSession.rejectedBodyEdit)
    XCTAssertEqual(store.selectedDraftID, draft.id)

    // This is the callback installed by the mounted representable, including
    // its real SwiftUI environment and StateObject ownership. Repeated stale
    // delivery must not rebase over the accepted body or duplicate the copy.
    let onLiveBodyChange = try XCTUnwrap(secondCoordinator.onLiveBodyChange)
    onLiveBodyChange(draft.bodyMarkdown, rejectedBody)
    XCTAssertEqual(second.editorSession.rejectedBodyEdit?.recoveryDraftID, recoveryID)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, acceptedBody)
    XCTAssertEqual(
      store.drafts.filter { $0.rejectedBodyRecoverySourceDraftID == draft.id }.count, 1)
    try await second.ui.wait {
      second.ui.element(identifier: "markdown-rejected-body-view") != nil
    }
    try second.ui.press(identifier: "markdown-rejected-body-view")
    try await second.ui.wait {
      second.ui.element(identifier: "markdown-rejected-body-source", includePopovers: true) != nil
    }
    XCTAssertTrue(
      second.ui.elements(includePopovers: true).contains {
        $0.accessibilityLabel() == rejectedBody
          || ($0.accessibilityValue() as? String) == rejectedBody
      })

    first.close()
    second.close()
    let reopened = fixture.makeStore()
    XCTAssertEqual(
      Array(try XCTUnwrap(reopened.draft(for: draft.id)).bodyMarkdown.utf8),
      Array(acceptedBody.utf8))
    XCTAssertEqual(
      Array(try XCTUnwrap(reopened.draft(for: recoveryID)).bodyMarkdown.utf8),
      Array(rejectedBody.utf8))
    XCTAssertTrue(try XCTUnwrap(reopened.draft(for: recoveryID)).isGeneralDraft)
    store.save()
    await store.waitForPendingSave()
    XCTAssertEqual(fixture.makeStore().draft(for: draft.id)?.bodyMarkdown, acceptedBody)
  }

  func testHostedTwoWindowConflictRetryButtonPersistsBothBodiesAfterWriteFailure() async throws {
    let fixture = try SessionPersistenceFixture()
    defer { fixture.remove() }
    let store = fixture.makeStore()
    store.createDraft()
    let draft = try XCTUnwrap(store.selectedDraft)
    let first = HostedMarkdownComposer(store: store, draft: draft, defaults: fixture.defaults)
    let second = HostedMarkdownComposer(store: store, draft: draft, defaults: fixture.defaults)
    defer {
      first.close()
      second.close()
    }
    let firstTextView = try await first.nativeEditor()
    let secondTextView = try await second.nativeEditor()
    let firstCoordinator = try XCTUnwrap(firstTextView.delegate as? MacMarkdownTextView.Coordinator)
    let secondCoordinator = try XCTUnwrap(
      secondTextView.delegate as? MacMarkdownTextView.Coordinator)
    let persistenceURL = fixture.root.appendingPathComponent("workbench.json")
    // Restore the same primary file on retry, as required by the writer's
    // on-disk baseline check. A permanently missing primary is a different failure.
    store.save()
    await store.waitForPendingSave()
    let originalFile = fixture.root.appendingPathComponent("original-workbench.json")
    try FileManager.default.moveItem(at: persistenceURL, to: originalFile)
    try FileManager.default.createDirectory(at: persistenceURL, withIntermediateDirectories: true)
    let acceptedBody = "Accepted before synthetic save failure 📝"
    let rejectedBody = "Rejected but recoverable after retry e\u{301}\r\n"
    first.replaceBody(acceptedBody, in: firstTextView, coordinator: firstCoordinator)
    second.replaceBody(rejectedBody, in: secondTextView, coordinator: secondCoordinator)
    let captured = try XCTUnwrap(second.editorSession.rejectedBodyEdit)
    let recoveryID = try XCTUnwrap(captured.recoveryDraftID)
    XCTAssertFalse(captured.isPersisted)
    XCTAssertNotNil(store.lastSaveError)
    XCTAssertEqual(store.draft(for: recoveryID)?.bodyMarkdown, rejectedBody)
    try await second.ui.wait {
      second.ui.element(identifier: "markdown-rejected-body-view") != nil
    }
    try second.ui.press(identifier: "markdown-rejected-body-view")
    try await second.ui.wait {
      second.ui.element(identifier: "markdown-rejected-body-retry-save", includePopovers: true)
        != nil
    }
    try FileManager.default.removeItem(at: persistenceURL)
    try FileManager.default.moveItem(at: originalFile, to: persistenceURL)
    try second.ui.press(identifier: "markdown-rejected-body-retry-save", includePopovers: true)
    try await second.ui.wait { second.editorSession.rejectedBodyEdit?.isPersisted == true }
    XCTAssertNil(store.lastSaveError)
    XCTAssertEqual(
      store.drafts.filter { $0.rejectedBodyRecoverySourceDraftID == draft.id }.count, 1)
    first.close()
    second.close()
    let reopened = fixture.makeStore()
    XCTAssertEqual(
      Array(try XCTUnwrap(reopened.draft(for: draft.id)).bodyMarkdown.utf8),
      Array(acceptedBody.utf8))
    XCTAssertEqual(
      Array(try XCTUnwrap(reopened.draft(for: recoveryID)).bodyMarkdown.utf8),
      Array(rejectedBody.utf8))
    store.save()
    await store.waitForPendingSave()
  }
}

@MainActor
private final class HostedMarkdownComposer {
  let ui: EditorAccessibilityFixture
  let windowSession: WorkspaceWindowSession
  let editorSession: MarkdownComposerEditorSessionState
  private let draftID: UUID
  private var isClosed = false

  init(store: WorkbenchStore, draft: ArticleDraft, defaults: UserDefaults) {
    draftID = draft.id
    windowSession = WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: draft.id)
    windowSession.setKeyWindow(true) { _, _ in }
    editorSession = MacMarkdownComposerView.makeInitialEditorSessionState(
      draft: draft, store: store)
    ui = EditorAccessibilityFixture(
      MacMarkdownComposerView(
        draft: Binding(
          get: { store.draft(for: draft.id) ?? draft },
          set: { _ = store.updateDraftFromEditor($0) }),
        store: store, editorSessionState: editorSession,
        initialSplitPreviewPresented: false
      )
      .environmentObject(WorkspaceSceneCommandRouter())
      .environment(\.workspaceWindowSession, windowSession)
      .environment(\.workspaceWindowIsKey, true)
      .defaultAppStorage(defaults))
    ui.window.isReleasedWhenClosed = false
  }

  func nativeEditor() async throws -> DroppableMarkdownTextView {
    try await ui.wait {
      self.findEditor(in: self.ui.window.contentView) != nil
        && self.editorSession.commandTarget.saveCheckpoint(for: self.draftID) != nil
    }
    return try XCTUnwrap(findEditor(in: ui.window.contentView))
  }

  func replaceBody(
    _ body: String, in textView: DroppableMarkdownTextView,
    coordinator: MacMarkdownTextView.Coordinator
  ) {
    XCTAssertTrue(ui.window.makeFirstResponder(textView))
    let range = NSRange(
      location: coordinator.bodyUTF16Offset,
      length: (coordinator.bodyMarkdown as NSString).length)
    textView.setSelectedRange(range)
    textView.insertText(body, replacementRange: range)
  }

  func close() {
    guard !isClosed else { return }
    isClosed = true
    if let sheet = ui.window.attachedSheet { ui.window.endSheet(sheet) }
    ui.tearDown()
    ui.window.contentView = nil
    ui.window.close()
  }

  private func findEditor(in view: NSView?) -> DroppableMarkdownTextView? {
    guard let view else { return nil }
    if let textView = view as? DroppableMarkdownTextView { return textView }
    for child in view.subviews {
      if let textView = findEditor(in: child) { return textView }
    }
    return nil
  }
}
