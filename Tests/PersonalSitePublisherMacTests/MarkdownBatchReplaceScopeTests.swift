import PublishingMarkdownCore
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownBatchReplaceScopeTests: XCTestCase {
  func testFilteringLimitsSelectionAndWriteTargetsEvenWhenAllWereChecked() throws {
    let documents = ["Alpha", "Bravo", "Charlie"].map {
      MarkdownBatchReplaceDocument(
        id: UUID(), title: $0, markdown: $0 == "Charlie" ? "none" : "match")
    }
    let plan = try MarkdownBatchFindReplacePlanningService().plan(
      documents: documents, query: "match", replacement: "new")
    let original = Set(documents.map(\.id))
    let filtered = MarkdownBatchVisibleSelection(
      plan: plan, searchText: "alpha", applicableOnly: false, selectedIDs: original)
    XCTAssertEqual(filtered.selected.map(\.documentID), [documents[0].id])
    XCTAssertTrue(filtered.allSelected)
    XCTAssertEqual(filtered.togglingAll(in: original), [documents[1].id, documents[2].id])
    let empty = MarkdownBatchVisibleSelection(
      plan: plan, searchText: "unknown", applicableOnly: true, selectedIDs: original)
    XCTAssertFalse(empty.allSelected)
    XCTAssertTrue(empty.selected.isEmpty)
    XCTAssertEqual(empty.togglingAll(in: original), original)
    let noneChecked = MarkdownBatchVisibleSelection(
      plan: plan, searchText: "bravo", applicableOnly: true, selectedIDs: [])
    XCTAssertEqual(noneChecked.togglingAll(in: []), [documents[1].id])
  }
}
