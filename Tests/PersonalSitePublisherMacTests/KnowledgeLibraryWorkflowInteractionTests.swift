import AppKit
import CoreText
import Foundation
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingKnowledgeCore

@MainActor
final class KnowledgeLibraryWorkflowInteractionTests: XCTestCase {
  func testImportPreviewAllowsDeselectingBeforeSavingToChosenFolder() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("research.md")
    try "# Research\n\nField notes".write(to: file, atomically: true, encoding: .utf8)
    let service = KnowledgeLibraryService(rootURL: root.appendingPathComponent("library"))
    let folder = try service.createFolder(name: "Reading")
    let knowledge = KnowledgeStore(service: service, startsAutomaticServices: false)
    await knowledge.reload()
    let ui = EditorAccessibilityFixture(
      KnowledgeImportAssistantView(
        knowledge: knowledge, initialSourceURLs: [file], importDestination: .folder(folder.id)),
      width: 1000, height: 850)
    defer { ui.tearDown() }
    try await ui.wait(timeout: .seconds(10)) { ui.element(label: "全部取消") != nil }
    XCTAssertTrue(try service.documents().isEmpty)
    try ui.press(label: "全部取消")
    let confirm: (Int) -> String = { String(format: String(localized: "确认导入 %@ 条"), String($0)) }
    try await ui.wait { ui.element(label: confirm(0))?.isAccessibilityEnabled() == false }
    try ui.press(label: "全选")
    try await ui.wait { ui.element(label: confirm(1))?.isAccessibilityEnabled() == true }
    try ui.press(label: confirm(1))
    try await ui.wait(timeout: .seconds(10)) { ui.element(label: "完成") != nil }
    let documents = try service.documents()
    XCTAssertEqual(documents.count, 1)
    XCTAssertEqual(documents.first?.folderID, folder.id)
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "# Research\n\nField notes")
  }

  func testSourceListSearchAndClearRestoreTheOrdinaryDocumentList() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = SharedInboxIsolationTests.makeStore(at: root)
    let note = KnowledgeNote(title: "Field record", markdown: "Distinctive riverbank evidence.")
    _ = await store.knowledge.createNote(note)
    let ui = EditorAccessibilityFixture(
      KnowledgeSourceListColumn(store: store, knowledge: store.knowledge)
        .environmentObject(WorkspaceSceneCommandRouter()))
    defer { ui.tearDown() }
    let field = try XCTUnwrap(ui.element(identifier: "knowledge-source-search"))
    try field.enterText("riverbank")
    try await ui.wait(timeout: .seconds(10)) {
      ui.element(identifier: "knowledge-search-result-list") != nil
    }
    XCTAssertTrue(store.knowledge.searchResults.contains { $0.document.id == note.id })
    try ui.press(label: "清除资料搜索")
    try await ui.wait { ui.element(identifier: "knowledge-document-list") != nil }
    XCTAssertTrue(store.knowledge.searchText.isEmpty)
  }
}

extension KnowledgeLibraryWorkflowInteractionTests {
  func testRecycleBinSearchLimitsAnExistingSelectionToVisibleRows() async throws {
    try await checkFilteredRecycleBinSelection(permanentlyDelete: false)
  }

  func testRecycleBinDeletionConfirmsAndRemovesOnlyVisibleSelections() async throws {
    try await checkFilteredRecycleBinSelection(permanentlyDelete: true)
  }

  private func checkFilteredRecycleBinSelection(permanentlyDelete: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = SharedInboxIsolationTests.makeStore(at: root).knowledge
    let first = KnowledgeNote(title: "Visible note", markdown: "first")
    let second = KnowledgeNote(title: "Hidden note", markdown: "second")
    _ = await library.createNote(first)
    _ = await library.createNote(second)
    _ = await library.moveToRecycleBin([first.id, second.id])
    let ui = EditorAccessibilityFixture(KnowledgeRecycleBinView(knowledge: library))
    defer { ui.tearDown() }
    try ui.press(identifier: "knowledge-recycle-select-all")
    func selectedCount() -> String? {
      ui.element(identifier: "knowledge-recycle-selected-count")?.accessibilityValue() as? String
    }
    try await ui.wait { selectedCount() == "已选择 2 条" }
    try XCTUnwrap(ui.element(identifier: "knowledge-recycle-search")).enterText("Visible")
    try await ui.wait { selectedCount() == "已选择 1 条" }
    if permanentlyDelete {
      try ui.press(label: "永久删除…")
      let confirm = "永久删除 1 条资料"
      func confirmationButton() -> NSButton? {
        ui.elements(includePopovers: true).compactMap { $0.object as? NSButton }
          .first { $0.title == confirm }
      }
      try await ui.wait {
        ui.element(label: confirm, includePopovers: true)?.isAccessibilityEnabled() == true
          && confirmationButton()?.isEnabled == true
      }
      let button = try XCTUnwrap(confirmationButton())
      XCTAssertTrue(button.isEnabled)
      button.performClick(nil)
      try await ui.wait { library.recycledDocuments.count == 1 }
      XCTAssertTrue(library.documents.isEmpty)
    } else {
      try ui.press(label: "恢复所选")
      try await ui.wait { library.documents.contains { $0.id == first.id } }
    }
    XCTAssertEqual(library.recycledDocuments.map(\.id), [second.id])
    // The list can publish the removed row before the operation has finished
    // and SwiftUI has reflected the new enabled state in its accessibility tree.
    try await ui.wait {
      !library.isBusy
        && ui.element(identifier: "knowledge-recycle-empty-all")?.isAccessibilityEnabled() == true
    }
    XCTAssertEqual(ui.element(label: "恢复所选")?.isAccessibilityEnabled(), false)
    XCTAssertEqual(ui.element(label: "永久删除…")?.isAccessibilityEnabled(), false)
    let emptyAll = try XCTUnwrap(ui.element(identifier: "knowledge-recycle-empty-all"))
    XCTAssertTrue(emptyAll.isAccessibilityEnabled())
  }

  func testRecycleBinRestoresOnlyRowsSelectedByTheFilter() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = SharedInboxIsolationTests.makeStore(at: root).knowledge
    let first = KnowledgeNote(title: "Restore this note", markdown: "first")
    let second = KnowledgeNote(title: "Leave in trash", markdown: "second")
    _ = await library.createNote(first)
    _ = await library.createNote(second)
    _ = await library.moveToRecycleBin([first.id, second.id])
    let ui = EditorAccessibilityFixture(KnowledgeRecycleBinView(knowledge: library))
    defer { ui.tearDown() }
    let restore = "恢复所选"
    try await ui.wait { ui.element(identifier: "knowledge-recycle-search") != nil }
    XCTAssertEqual(ui.element(label: restore)?.isAccessibilityEnabled(), false)
    try XCTUnwrap(ui.element(identifier: "knowledge-recycle-search")).enterText("Restore this")
    try await ui.wait { ui.element(identifier: "knowledge-recycle-search-clear") != nil }
    try ui.press(identifier: "knowledge-recycle-select-all")
    try await ui.wait { ui.element(label: restore)?.isAccessibilityEnabled() == true }
    try ui.press(label: restore)
    try await ui.wait { Set(library.recycledDocuments.map(\.id)) == [second.id] }
    XCTAssertTrue(library.documents.contains { $0.id == first.id })
    try ui.press(identifier: "knowledge-recycle-search-clear")
    try await ui.wait { ui.element(identifier: "knowledge-recycle-search-clear") == nil }
  }

  func testRestoreAllArchivedNotesHonorsTheCurrentSearch() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = SharedInboxIsolationTests.makeStore(at: root).knowledge
    var first = KnowledgeNote(title: "Field journal", tags: ["botany"], markdown: "Trees")
    var second = KnowledgeNote(title: "Reading list", markdown: "Books")
    first.isArchived = true
    second.isArchived = true
    _ = await library.createNote(first)
    _ = await library.createNote(second)
    let ui = EditorAccessibilityFixture(KnowledgeArchivedNotesSheet(knowledge: library))
    defer { ui.tearDown() }
    let restore = "knowledge-archived-notes-restore-all"
    try await ui.wait { ui.element(identifier: restore) != nil }
    try XCTUnwrap(ui.element(identifier: "knowledge-archived-notes-search")).enterText("botany")
    try await ui.wait { ui.element(label: "清空搜索词") != nil }
    try ui.press(identifier: restore)
    try await ui.wait { ui.element(identifier: restore) == nil }
    let archived = await library.archivedNotes()
    XCTAssertEqual(archived.map(\.id), [second.id])
    let restored = await library.note(documentID: first.id)
    XCTAssertEqual(restored?.markdown, "Trees")
    XCTAssertEqual(restored?.isArchived, false)
  }
}

extension KnowledgeLibraryWorkflowInteractionTests {
  // Use selectable text in the archived pages so the UI test covers the real
  // extraction path independently of the system Vision model's initialization.
  private func partiallyIndexedPDF(
    in service: KnowledgeLibraryService, includeBlankPage: Bool = false
  ) async throws -> UUID {
    let data = NSMutableData()
    let consumer = try XCTUnwrap(CGDataConsumer(data: data))
    var bounds = CGRect(x: 0, y: 0, width: 480, height: 280)
    let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds, nil))
    let pages = ["First chapter", "Recovered paragraph", "Remaining chapter"]
    for page in pages {
      context.beginPDFPage(nil)
      context.textPosition = CGPoint(x: 20, y: 120)
      let line = NSAttributedString(
        string: page, attributes: [.font: NSFont.systemFont(ofSize: 18)])
      CTLineDraw(CTLineCreateWithAttributedString(line), context)
      context.endPDFPage()
    }
    if includeBlankPage {
      context.beginPDFPage(nil)
      context.endPDFPage()
    }
    context.closePDF()
    let original = data as Data
    let sections = [KnowledgeExtractedSection(locator: "第 1 页", text: pages[0])]
    let text = service.normalizedText(from: sections)
    let candidate = KnowledgeImportCandidate(
      kind: .pdf, title: "Partial archive", sourceName: "partial.pdf",
      originalFilenameExtension: "pdf", originalData: original,
      originalContentHash: KnowledgeChunkingService.contentHash(for: original),
      normalizedText: text, normalizedContentHash: KnowledgeChunkingService.contentHash(for: text),
      sections: sections)
    let result = try await service.commit(.init(sourceName: "partial.pdf", candidates: [candidate]))
    return try XCTUnwrap(result.documentIDs.first)
  }

  func testPDFHistoryRepairsTheSelectedPageOnlyAndReloadsAfterSave() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root, allowsCloudTransfers: false)
    let id = try await partiallyIndexedPDF(in: service)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    await store.reload(selecting: id)
    let ui = EditorAccessibilityFixture(
      KnowledgeSourceHistoryView(knowledge: store, documentID: id), width: 960, height: 840)
    defer { ui.tearDown() }
    let check = "检查未识别页"
    let preview = "识别所选页并预览"
    let save = "保存为新版本"
    try await ui.wait { ui.element(label: check)?.isAccessibilityEnabled() == true }
    try ui.press(label: check)
    try await ui.wait { ui.element(label: preview)?.isAccessibilityEnabled() == true }
    try ui.press(label: "清除选择")
    try await ui.wait { ui.element(label: preview)?.isAccessibilityEnabled() == false }
    try ui.press(label: "第 2 页")
    try await ui.wait { ui.element(label: preview)?.isAccessibilityEnabled() == true }
    try ui.press(label: preview)
    try await ui.wait { ui.element(label: save)?.isAccessibilityEnabled() == true }
    XCTAssertEqual(try service.revisions(documentID: id).count, 1)
    XCTAssertTrue(try service.search(query: "Recovered").isEmpty)
    try ui.press(label: "第 3 页")
    try await ui.wait { ui.element(label: save) == nil }
    try ui.press(label: "第 3 页")
    try ui.press(label: preview)
    try await ui.wait { ui.element(label: save)?.isAccessibilityEnabled() == true }
    try ui.press(label: save)
    try await ui.wait {
      ui.element(label: save) == nil && ui.element(label: check)?.isAccessibilityEnabled() == true
    }
    XCTAssertEqual(try service.revisions(documentID: id).count, 2)
    XCTAssertEqual(try service.search(query: "Recovered").first?.chunk.locator, "第 2 页")
    XCTAssertTrue(try service.search(query: "Remaining").isEmpty)
    try ui.press(label: check)
    try await ui.wait { ui.element(label: "第 3 页") != nil }
    XCTAssertNil(ui.element(label: "第 2 页"))
    try ui.press(label: preview)
    try await ui.wait { ui.element(label: save)?.isAccessibilityEnabled() == true }
    try ui.press(label: save)
    try await ui.wait {
      ui.element(label: save) == nil && ui.element(label: check)?.isAccessibilityEnabled() == true
    }
    try ui.press(label: check)
    try await ui.wait { self.showsMessage("所有页面都已有可检索文字。", in: ui) }
    XCTAssertNil(ui.element(label: preview))
    XCTAssertEqual(try service.revisions(documentID: id).count, 3)
  }

  private func showsMessage(_ text: String, in ui: EditorAccessibilityFixture) -> Bool {
    ui.elements().contains {
      $0.accessibilityLabel() == text || $0.accessibilityValue() as? String == text
    }
  }

  func testPDFHistoryShowsArchiveErrorsAndRejectsStalePreview() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root, allowsCloudTransfers: false)
    let id = try await partiallyIndexedPDF(in: service)
    let revision = try XCTUnwrap(service.revisions(documentID: id).first)
    let file = root.appendingPathComponent(try XCTUnwrap(revision.originalStorageReference))
    let original = try Data(contentsOf: file)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    await store.reload(selecting: id)
    let ui = EditorAccessibilityFixture(
      KnowledgeSourceHistoryView(knowledge: store, documentID: id), width: 940, height: 820)
    defer { ui.tearDown() }
    let check = "检查未识别页"
    let preview = "识别所选页并预览"
    let save = "保存为新版本"
    try await ui.wait { ui.element(label: check)?.isAccessibilityEnabled() == true }
    try Data("truncated".utf8).write(to: file, options: .atomic)
    try ui.press(label: check)
    let errorText = KnowledgeLibraryError.unreadableSource("partial.pdf").localizedDescription
    try await ui.wait { self.showsMessage(errorText, in: ui) }
    XCTAssertNil(ui.element(label: preview))
    try original.write(to: file, options: .atomic)
    try ui.press(label: check)
    try await ui.wait { ui.element(label: preview)?.isAccessibilityEnabled() == true }
    XCTAssertFalse(showsMessage(errorText, in: ui))
    try ui.press(label: preview)
    try await ui.wait { ui.element(label: save)?.isAccessibilityEnabled() == true }
    try service.moveToRecycleBin(documentIDs: [id])
    try ui.press(label: save)
    try await ui.wait {
      guard let message = store.lastError else { return false }
      return self.showsMessage(message, in: ui)
    }
    XCTAssertEqual(try service.revisions(documentID: id).count, 1)
    XCTAssertTrue(try XCTUnwrap(service.document(id: id)).isArchived)
  }

  func testPDFHistoryCancelsWhileWaitingForLibraryAndCanCheckAgain() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root, allowsCloudTransfers: false)
    let id = try await partiallyIndexedPDF(in: service)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    await store.reload(selecting: id)
    let ui = EditorAccessibilityFixture(
      KnowledgeSourceHistoryView(knowledge: store, documentID: id))
    defer { ui.tearDown() }
    let check = "检查未识别页"
    let preview = "识别所选页并预览"
    try await ui.wait { ui.element(label: check)?.isAccessibilityEnabled() == true }
    let database = try service.database()
    let release = DispatchSemaphore(value: 0)
    // Hold a real reader lock until the cancellation action has been sent.
    await withCheckedContinuation { ready in
      DispatchQueue.global().async {
        database.withLock {
          ready.resume()
          _ = release.wait(timeout: .now() + 8)
        }
      }
    }
    do {
      defer { release.signal() }
      try ui.press(label: check)
      try await ui.wait { ui.element(label: "取消")?.isAccessibilityEnabled() == true }
      try ui.press(label: "取消")
    }
    try await ui.wait { ui.element(label: check)?.isAccessibilityEnabled() == true }
    XCTAssertNil(ui.element(label: preview))
    XCTAssertEqual(try service.revisions(documentID: id).count, 1)
    try ui.press(label: check)
    try await ui.wait { ui.element(label: preview)?.isAccessibilityEnabled() == true }
  }

  func testPDFHistoryReportsBlankPageAlongsideRecoveredText() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root, allowsCloudTransfers: false)
    let id = try await partiallyIndexedPDF(in: service, includeBlankPage: true)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    await store.reload(selecting: id)
    let ui = EditorAccessibilityFixture(
      KnowledgeSourceHistoryView(knowledge: store, documentID: id), width: 960, height: 840)
    defer { ui.tearDown() }
    let check = "检查未识别页"
    let preview = "识别所选页并预览"
    try await ui.wait { ui.element(label: check)?.isAccessibilityEnabled() == true }
    try ui.press(label: check)
    try await ui.wait { ui.element(label: preview)?.isAccessibilityEnabled() == true }
    try ui.press(label: preview)
    try await ui.wait(timeout: .seconds(95)) {
      ui.element(label: "保存为新版本")?.isAccessibilityEnabled() == true
    }
    XCTAssertTrue(showsMessage("仍未识别的页码", in: ui))
    XCTAssertTrue(showsMessage("4", in: ui))
    XCTAssertEqual(try service.revisions(documentID: id).count, 1)
  }
}
