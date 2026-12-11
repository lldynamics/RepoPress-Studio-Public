import Foundation
import PublishingKnowledgeCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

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
