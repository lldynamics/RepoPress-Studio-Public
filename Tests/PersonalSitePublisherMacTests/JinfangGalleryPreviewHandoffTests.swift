import Foundation
import XCTest

@testable import PersonalSitePublisherMac

final class JinfangGalleryPreviewHandoffTests: XCTestCase {
  func testPreviewWaitsForDismissalAndIsConsumedExactlyOnce() {
    let id = UUID()
    var handoff = JinfangGalleryPreviewHandoff()
    handoff.request(for: id)
    XCTAssertEqual(handoff.take(afterDismissingFor: id), id)
    XCTAssertNil(handoff.take(afterDismissingFor: id))
  }

  func testCancelOrNavigationPreventsThePendingPreview() {
    let id = UUID()
    var handoff = JinfangGalleryPreviewHandoff()
    handoff.request(for: id)
    handoff.cancel()
    XCTAssertNil(handoff.take(afterDismissingFor: id))
    handoff.request(for: id)
    XCTAssertNil(handoff.take(afterDismissingFor: UUID()))
    XCTAssertNil(handoff.take(afterDismissingFor: id))
  }

  func testBatch16SnippetPlaceholderAndSitePageFilenameHelpers() {
    XCTAssertEqual(
      MarkdownCustomSnippetEditorPanel.appendingPlaceholder("{{title}}", to: ""),
      "{{title}}"
    )
    XCTAssertEqual(
      MarkdownCustomSnippetEditorPanel.appendingPlaceholder("{{date}}", to: "# Heading"),
      "# Heading {{date}}"
    )
    XCTAssertEqual(
      MarkdownCustomSnippetEditorPanel.appendingPlaceholder("{{slug}}", to: "path/\n"),
      "path/\n{{slug}}"
    )

    XCTAssertEqual(
      JinfangSitePageFilenameHelper.suggestedFilename(from: "Reading List 2026"),
      "reading-list-2026.md"
    )
    XCTAssertNil(JinfangSitePageFilenameHelper.suggestedFilename(from: "关于我"))
  }
}
