import Foundation
import XCTest

@testable import PersonalSitePublisherMac

final class FirstRunPublishingRehearsalTests: XCTestCase {
  @MainActor
  func testReviewAndConfirmedCommitUseOnlyDisposableDirectories() async throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: parent) }
    let original = parent.appendingPathComponent("existing.md")
    let originalBytes = Data("Keep this file".utf8)
    try originalBytes.write(to: original)
    let rehearsal = FirstRunPublishingRehearsal(temporaryDirectory: parent)

    let review = try await rehearsal.prepare(markdown: "## Edit\n\nA reviewed sentence.")

    XCTAssertEqual(review.filePath, "content/posts/first-post.md")
    XCTAssertTrue(review.diff.contains("new file mode 100644"))
    XCTAssertTrue(review.diff.contains("+## Edit"))
    XCTAssertTrue(review.diff.contains("+A reviewed sentence."))
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: parent.path), ["existing.md"])

    let receipt = try await rehearsal.confirm(review)

    XCTAssertNotNil(receipt.commit.wholeMatch(of: /[a-f0-9]{7,64}/))
    XCTAssertEqual(try Data(contentsOf: original), originalBytes)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: parent.path), ["existing.md"])
  }

  func testEditorBoundsAndPreviewStayOffline() {
    XCTAssertFalse(FirstRunPublishingRehearsal.canReview(" \n"))
    XCTAssertFalse(FirstRunPublishingRehearsal.canReview("hello\0world"))
    XCTAssertFalse(FirstRunPublishingRehearsal.canReview(String(repeating: "稿", count: 11_000)))
    XCTAssertTrue(FirstRunPublishingRehearsal.canReview("## A section"))

    let preview = FirstRunPublishingRehearsal.previewHTML(markdown: "## A section\n\n**Emphasis**")
    XCTAssertTrue(preview.contains("<h2>A section</h2>"))
    XCTAssertTrue(preview.contains("<strong>Emphasis</strong>"))
    XCTAssertTrue(preview.contains("default-src 'none'"))
  }
}
