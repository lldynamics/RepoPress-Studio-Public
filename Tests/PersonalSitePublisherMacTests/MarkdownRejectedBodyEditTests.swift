import AppKit
import Foundation
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownRejectedBodyEditTests: XCTestCase {
  func testHostedRejectedBodySheetCopiesExactTextToIsolatedPasteboard() async throws {
    let body = "未采用的合成正文 📝\n第二行保留原样。"
    let edit = MarkdownRejectedBodyEdit(
      draftID: UUID(), windowID: UUID(), baseRevision: 1, currentRevision: 2,
      bodyMarkdown: body)
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let ui = EditorAccessibilityFixture(
      MarkdownRejectedBodyEditSheet(
        edit: edit, draftTitle: "合成文章", pasteboard: pasteboard),
      width: 720, height: 500)
    defer { ui.tearDown() }

    try await ui.wait {
      ui.element(identifier: "markdown-rejected-body-source") != nil
        && ui.element(identifier: "markdown-rejected-body-copy") != nil
    }
    XCTAssertTrue(
      ui.elements().contains {
        $0.accessibilityLabel() == body || ($0.accessibilityValue() as? String) == body
      })
    try ui.press(identifier: "markdown-rejected-body-copy")
    XCTAssertEqual(pasteboard.string(forType: .string), body)
    try await ui.wait {
      ui.elements().contains {
        ($0.accessibilityLabel() ?? "").contains("已复制未采用的正文")
          || (($0.accessibilityValue() as? String) ?? "").contains("已复制未采用的正文")
      }
    }
  }

  func testQuickInspectionRetainsExactOversizeBodyAndOriginalDraftIdentity() throws {
    let session = makeSession(body: "Current")
    let draftID = UUID()
    let windowID = UUID()
    XCTAssertEqual(
      session.retainRejectedBodyEdit(
        "First", draftID: draftID, windowID: windowID, baseRevision: 1, currentRevision: 2),
      .retained)
    let bodyAtLimit = String(repeating: "x", count: 1_024 * 1_024)
    XCTAssertEqual(
      session.retainRejectedBodyEdit(
        bodyAtLimit, draftID: draftID, windowID: windowID, baseRevision: 2, currentRevision: 3),
      .replacedPrevious)
    let previous = try XCTUnwrap(session.rejectedBodyEdit)
    XCTAssertEqual(previous.bodyMarkdown, bodyAtLimit)
    XCTAssertEqual(
      session.retainRejectedBodyEdit(
        bodyAtLimit + "📝", draftID: draftID, windowID: windowID,
        baseRevision: 3, currentRevision: 4), .replacedPrevious)
    XCTAssertEqual(session.rejectedBodyEdit?.bodyMarkdown, previous.bodyMarkdown + "📝")
    // Replacing the visible article's editor text does not retarget the copy.
    session.editorBody = "Another article"
    XCTAssertEqual(session.rejectedBodyEdit?.draftID, draftID)
    XCTAssertEqual(session.rejectedBodyEdit?.bodyMarkdown, bodyAtLimit + "📝")
  }

  func makeSession(body: String) -> MarkdownComposerEditorSessionState {
    MarkdownComposerEditorSessionState(
      editorBody: body, editorDocument: body, selectedRange: NSRange(location: 0, length: 0),
      isFindReplacePresented: false, findQuery: "", replacementText: "",
      isFindCaseSensitive: false, isFindWholeWord: false, isFindRegularExpression: false,
      findMatchSnapshot: .empty, editorScrollRestorationUpdate: nil,
      editorScrollProgress: 0, editorBodyRevision: 0)
  }
}
