import AppKit
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class FrontMatterPresetTextEditorTests: XCTestCase {
  func testProgrammaticReplacementDiscardsTypingUndoForThePreviousBytes() {
    let view = FrontMatterPresetTextView(frame: .zero)
    view.isRichText = false
    view.allowsUndo = true
    view.installPreset("original")
    type(" user edit", into: view)
    XCTAssertEqual(view.string, "original user edit")
    XCTAssertTrue(view.undoManager?.canUndo == true)

    view.installPreset("toc: true\nmath: true")
    XCTAssertFalse(view.undoManager?.canUndo == true)
    view.undoManager?.undo()
    XCTAssertEqual(view.string, "toc: true\nmath: true")
    XCTAssertFalse(view.undoManager?.canRedo == true)
  }

  func testTypingUndoAndRedoStillWorkAfterProgrammaticReplacement() {
    let view = FrontMatterPresetTextView(frame: .zero)
    view.isRichText = false
    view.allowsUndo = true
    let original = "# 原文\ncustom: 'kept'\n"
    view.installPreset(original)
    view.installPreset("toc: true")
    type("\nmath: true", into: view)
    XCTAssertEqual(view.string, "toc: true\nmath: true")
    view.undoManager?.undo()
    XCTAssertEqual(view.string, "toc: true")
    view.undoManager?.redo()
    XCTAssertEqual(view.string, "toc: true\nmath: true")

    view.installPreset(original)
    XCTAssertEqual(view.string, original)
    XCTAssertFalse(view.undoManager?.canUndo == true)
    view.undoManager?.undo()
    XCTAssertEqual(view.string, original)
  }

  func testEditorsHaveIndependentUndoManagers() {
    let first = FrontMatterPresetTextView(frame: .zero)
    let second = FrontMatterPresetTextView(frame: .zero)
    XCTAssertFalse(first.undoManager === second.undoManager)
  }

  func testTextScaleUpdatesExistingEditorWithoutChangingInputOrUndo() {
    let view = FrontMatterPresetTextView(frame: .zero)
    view.allowsUndo = true
    view.installPreset("toc: true")
    view.applyTextScale(1)
    XCTAssertEqual(view.font?.pointSize, 11)
    type("\nmath: true", into: view)
    view.applyTextScale(1.5)
    XCTAssertEqual(view.font?.pointSize, 17)
    XCTAssertEqual(view.string, "toc: true\nmath: true")
    XCTAssertTrue(view.undoManager?.canUndo == true)
    view.undoManager?.undo()
    XCTAssertEqual(view.string, "toc: true")
  }

  private func type(_ text: String, into view: FrontMatterPresetTextView) {
    view.undoManager?.beginUndoGrouping()
    view.insertText(text, replacementRange: NSRange(location: view.string.utf16.count, length: 0))
    view.breakUndoCoalescing()
    view.undoManager?.endUndoGrouping()
  }
}
