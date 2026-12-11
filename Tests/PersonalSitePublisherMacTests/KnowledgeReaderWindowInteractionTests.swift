import Foundation
import PublishingKnowledgeCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class KnowledgeReaderWindowInteractionTests: XCTestCase {
  func testSearchingIndependentReferencePreservesSelectionInMainLibrary() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = SharedInboxIsolationTests.makeStore(at: root)
    let library = store.knowledge
    let reference = KnowledgeNote(title: "Reference", markdown: "First paragraph.\n\nCafé notes.")
    let other = KnowledgeNote(title: "Selected in library", markdown: "Unrelated text.")
    let saved = await library.createNote(reference)
    let selected = await library.createNote(other)
    XCTAssertEqual(saved?.id, reference.id)
    XCTAssertEqual(selected?.id, other.id)
    XCTAssertEqual(library.selectedDocumentID, other.id)

    let ui = EditorAccessibilityFixture(
      KnowledgePopOutWindowView(
        store: store, knowledge: library, documentID: reference.id))
    defer { ui.tearDown() }
    let searchID = "knowledge-pop-out-search"
    try await ui.wait { ui.element(identifier: searchID) != nil }
    let field = try XCTUnwrap(ui.element(identifier: searchID))
    try field.enterText("absent keyword")
    try await ui.wait { ui.element(identifier: "knowledge-pop-out-search-clear") != nil }
    XCTAssertNotNil(ui.element(identifier: "knowledge-pop-out-copy-citation"))
    try ui.press(identifier: "knowledge-pop-out-search-clear")
    try await ui.wait { ui.element(identifier: "knowledge-pop-out-search-clear") == nil }
    XCTAssertEqual(library.selectedDocumentID, other.id)
    XCTAssertTrue(library.searchText.isEmpty)
  }

  func testDetailSearchClosesOnSelectionChangeAndEditTargetsNewNote() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = SharedInboxIsolationTests.makeStore(at: root)
    let first = KnowledgeNote(title: "First", markdown: "First paragraph.")
    let second = KnowledgeNote(title: "Second", markdown: "Second paragraph.")
    _ = await store.knowledge.createNote(first)
    _ = await store.knowledge.createNote(second)
    var inspector = KnowledgeLibraryInspectorPresentationState()
    let ui = EditorAccessibilityFixture(
      KnowledgeLibraryDetailView(
        knowledge: store.knowledge,
        inspectorPresentation: Binding(get: { inspector }, set: { inspector = $0 })))
    defer { ui.tearDown() }
    try await ui.wait { ui.element(identifier: "knowledge-library-find-toggle") != nil }
    try ui.press(identifier: "knowledge-library-find-toggle")
    try await ui.wait { ui.element(identifier: "knowledge-detail-find-field") != nil }
    store.knowledge.selectDocument(first.id)
    try await ui.wait { ui.element(identifier: "knowledge-detail-find-field") == nil }
    try ui.press(identifier: "knowledge-library-edit-note")
    try await ui.wait { inspector.noteEditor?.id == first.id }
  }
}
