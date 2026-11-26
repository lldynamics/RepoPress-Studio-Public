import AppKit
import PublishingMarkdownCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class QualityEditorAcceptanceCommandsTests: MarkdownEditorAppKitInteractionTestCase {
  func testProtectedFrontMatterRejectsNativeFormattingEditingAndPaste() {
    let fixture = makeDocument("Body")
    let coordinator = fixture.coordinator
    let view = fixture.view
    view.setSelectedRange(NSRange(location: 4, length: 5))

    XCTAssertTrue(coordinator.handleFormatting(.bold, in: view))
    XCTAssertTrue(coordinator.handleLineEditing(.deleteLine, in: view))
    XCTAssertNil(coordinator.tableContext(in: view))
    XCTAssertFalse(coordinator.handleTableEditing(.insertRowBelow, in: view))
    XCTAssertFalse(
      coordinator.handlePaste(
        in: view,
        pasteboard: TestMarkdownPasteboardSource(
          strings: [.string: "https://example.com"]
        )))
    XCTAssertFalse(
      coordinator.textView(view, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertEqual(view.string, fixture.prefix + "Body")
    XCTAssertEqual(view.selectedRange(), NSRange(location: 4, length: 5))
  }

  func testFormattingAndLineCommandsMutateOnlyTheSelectedBodyAndDeclineUnsupportedEdits() {
    let fixture = makeDocument("first\nsecond")
    let coordinator = fixture.coordinator
    let view = fixture.view
    view.setSelectedRange(fixture.bodyRange(location: 0, length: 5))

    XCTAssertFalse(coordinator.handleFormatting(.heading(level: 9), in: view))
    XCTAssertFalse(coordinator.handleLineEditing(.toggleTaskCompletion, in: view))
    XCTAssertFalse(coordinator.handleTableEditing(.insertRowBelow, in: view))
    XCTAssertEqual(view.string, fixture.prefix + "first\nsecond")
    XCTAssertEqual(view.selectedRange(), fixture.bodyRange(location: 0, length: 5))

    XCTAssertTrue(coordinator.handleFormatting(.bold, in: view))
    XCTAssertEqual(view.string, fixture.prefix + "**first**\nsecond")
    XCTAssertEqual(view.selectedRange(), fixture.bodyRange(location: 2, length: 5))
    XCTAssertTrue(coordinator.handleLineEditing(.duplicateBelow, in: view))
    XCTAssertEqual(view.string, fixture.prefix + "**first**\n**first**\nsecond")
    XCTAssertEqual(view.selectedRange(), fixture.bodyRange(location: 10, length: 10))
  }

  func testMoveUpCannotCrossFrontMatterButPreservesBodySelectionWhenMovingAnEmojiLine() {
    let fixture = makeDocument("first\n😀 second")
    let coordinator = fixture.coordinator
    let view = fixture.view
    let firstCaret = fixture.bodyRange(location: 0)
    view.setSelectedRange(firstCaret)
    XCTAssertFalse(coordinator.handleLineEditing(.moveUp, in: view))
    XCTAssertEqual(view.string, fixture.prefix + "first\n😀 second")
    XCTAssertEqual(view.selectedRange(), firstCaret)

    view.setSelectedRange(fixture.bodyRange(location: 8))
    XCTAssertTrue(coordinator.handleLineEditing(.moveUp, in: view))
    XCTAssertEqual(view.string, fixture.prefix + "😀 second\nfirst")
    XCTAssertEqual(view.selectedRange(), fixture.bodyRange(location: 2))
  }

  func testNativeTabNavigatesTablesBeforeAttemptingIndentation() {
    let body = "| First | Second |\n| --- | --- |\n| One | Two |"
    let fixture = makeDocument(body)
    let coordinator = fixture.coordinator
    let view = fixture.view
    view.setSelectedRange(fixture.bodyRange(location: 2))
    XCTAssertEqual(coordinator.tableContext(in: view)?.columnIndex, 0)
    XCTAssertEqual(coordinator.tableContext(in: view)?.canDeleteRow, false)

    XCTAssertTrue(coordinator.textView(view, doCommandBy: #selector(NSResponder.insertTab(_:))))
    XCTAssertEqual(coordinator.tableContext(in: view)?.columnIndex, 1)
    XCTAssertTrue(
      coordinator.textView(view, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
    XCTAssertEqual(coordinator.tableContext(in: view)?.columnIndex, 0)
    XCTAssertEqual(view.string, fixture.prefix + body)
  }

  func testNativeListCommandsAndAppKitFallbackKeepTheirOwnRoutes() {
    let fixture = makeDocument("- item")
    let coordinator = fixture.coordinator
    let view = fixture.view
    view.setSelectedRange(fixture.bodyRange(location: 6))

    XCTAssertTrue(coordinator.textView(view, doCommandBy: #selector(NSResponder.insertTab(_:))))
    XCTAssertEqual(view.string, fixture.prefix + "  - item")
    XCTAssertTrue(
      coordinator.textView(view, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
    XCTAssertEqual(view.string, fixture.prefix + "- item")
    XCTAssertTrue(
      coordinator.textView(view, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertEqual(view.string, fixture.prefix + "- item\n- ")

    view.string = fixture.prefix + "plain prose"
    view.setSelectedRange(fixture.bodyRange(location: 5))
    XCTAssertFalse(
      coordinator.textView(view, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertFalse(coordinator.textView(view, doCommandBy: #selector(NSResponder.moveLeft(_:))))
    XCTAssertEqual(view.string, fixture.prefix + "plain prose")
    XCTAssertEqual(view.selectedRange(), fixture.bodyRange(location: 5))
  }

  func testMarkedTextKeepsTabAndEscapeWithInputMethodBeforeGhostActionsResume() {
    let fixture = makeDocument("before")
    let coordinator = fixture.coordinator
    let view = fixture.view
    var accepted: [String] = []
    var dismissalCount = 0
    coordinator.onGhostTextAccepted = { accepted.append($0) }
    coordinator.onGhostTextDismissed = { dismissalCount += 1 }
    let caret = fixture.bodyRange(location: 6)
    view.setSelectedRange(caret)
    coordinator.updateGhostText(" continuation", in: view)
    view.setMarkedText(
      "n", selectedRange: NSRange(location: 1, length: 0), replacementRange: caret)

    XCTAssertTrue(view.hasMarkedText())
    XCTAssertFalse(coordinator.textView(view, doCommandBy: #selector(NSResponder.insertTab(_:))))
    XCTAssertFalse(
      coordinator.textView(view, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    XCTAssertEqual(coordinator.ghostText, " continuation")
    XCTAssertTrue(accepted.isEmpty)
    XCTAssertEqual(dismissalCount, 0)

    view.insertText("你", replacementRange: view.markedRange())
    XCTAssertFalse(view.hasMarkedText())
    XCTAssertTrue(coordinator.textView(view, doCommandBy: #selector(NSResponder.insertTab(_:))))
    XCTAssertEqual(accepted, [" continuation"])
    XCTAssertEqual(coordinator.ghostTextOverlayView?.ghostText, "")
    XCTAssertEqual(view.string, fixture.prefix + "before你")

    coordinator.updateGhostText(" discarded", in: view)
    XCTAssertTrue(
      coordinator.textView(view, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    XCTAssertEqual(dismissalCount, 1)
    XCTAssertEqual(coordinator.ghostTextOverlayView?.ghostText, "")
    XCTAssertEqual(view.string, fixture.prefix + "before你")
  }

  func testPairingDefersOrdinaryTextQuotesWithinWordsAndStaleRangesToAppKit() {
    let fixture = makeDocument("don")
    let coordinator = fixture.coordinator
    let view = fixture.view
    let caret = fixture.bodyRange(location: 3)
    XCTAssertTrue(coordinator.comfortConfiguration.automaticPairingEnabled)
    for input in ["paste\n", String(repeating: "(", count: 4), "'", ")"] {
      XCTAssertTrue(
        coordinator.textView(view, shouldChangeTextIn: caret, replacementString: input),
        "AppKit should handle the original input: \(input)"
      )
      XCTAssertEqual(view.string, fixture.prefix + "don")
    }
    XCTAssertTrue(
      coordinator.textView(
        view, shouldChangeTextIn: fixture.bodyRange(location: 4),
        replacementString: "(")
    )
    XCTAssertFalse(coordinator.textView(view, shouldChangeTextIn: caret, replacementString: "("))
    XCTAssertEqual(view.string, fixture.prefix + "don()")
    XCTAssertEqual(view.selectedRange(), fixture.bodyRange(location: 4))
  }

  func testWritingToolsDismissGhostTextAndExcludeFrontMatterAndInvalidEnvelope() throws {
    guard #available(macOS 15.0, *) else { throw XCTSkip("Writing Tools requires macOS 15") }
    let fixture = makeDocument("before `code` after")
    let coordinator = fixture.coordinator
    let view = fixture.view
    let codeRange = (view.string as NSString).range(of: "`code`")
    let enclosing = NSRange(location: 0, length: (view.string as NSString).length)
    let ignored = coordinator.textView(view, writingToolsIgnoredRangesInEnclosingRange: enclosing)
      .map(\.rangeValue)
    XCTAssertTrue(ignored.contains(NSRange(location: 0, length: fixture.offset)))
    XCTAssertTrue(ignored.contains(codeRange))
    XCTAssertFalse(ignored.contains(enclosing))

    var dismissalCount = 0
    coordinator.onGhostTextDismissed = { dismissalCount += 1 }
    coordinator.updateGhostText(" suggestion", in: view)
    coordinator.textViewWritingToolsWillBegin(view)
    XCTAssertEqual(dismissalCount, 1)
    XCTAssertEqual(coordinator.ghostText, "")
    XCTAssertEqual(coordinator.ghostTextOverlayView?.isHidden, true)
    let caret = fixture.bodyRange(location: 0)
    XCTAssertTrue(coordinator.textView(view, shouldChangeTextIn: caret, replacementString: "("))
    XCTAssertEqual(view.string, fixture.prefix + "before `code` after")
    coordinator.textViewWritingToolsDidEnd(view)
    XCTAssertFalse(coordinator.textView(view, shouldChangeTextIn: caret, replacementString: "("))
    XCTAssertEqual(view.string, fixture.prefix + "()before `code` after")

    view.string = "---\ntitle: broken\nbody"
    coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    let currentRange = NSRange(location: 0, length: (view.string as NSString).length)
    XCTAssertEqual(
      coordinator.textView(view, writingToolsIgnoredRangesInEnclosingRange: currentRange)
        .map(\.rangeValue),
      [currentRange]
    )
  }

  func testOutOfBoundsExplicitEditNeverRunsItsAdmissionCallback() {
    let fixture = makeDocument("😀")
    var admitted = false
    let request = MarkdownTextEditRequest(
      expectedText: "😀",
      edit: MarkdownSmartEdit(
        replacedRange: NSRange(location: 1, length: 2), replacement: "wrong",
        selectedRange: NSRange(location: 0, length: 0)
      )
    )
    let result = fixture.coordinator.handle(request, in: fixture.view) { _ in
      admitted = true
      return true
    }

    XCTAssertEqual(result, MarkdownTextEditRequestOutcome(id: request.id, wasApplied: false))
    XCTAssertFalse(admitted)
    XCTAssertEqual(fixture.view.string, fixture.prefix + "😀")
  }

  func testPastePrefersSelectedLinkThenSemanticHTMLAndLeavesPlainTextToAppKit() {
    var messages: [String] = []
    let fixture = makeDocument("选中", onPasteMessage: { messages.append($0) })
    let coordinator = fixture.coordinator
    let view = fixture.view
    view.setSelectedRange(fixture.bodyRange(location: 0, length: 2))
    let link = "https://example.com/page"
    XCTAssertTrue(
      coordinator.handlePaste(
        in: view,
        pasteboard: TestMarkdownPasteboardSource(
          strings: [.string: link, .html: "<p><strong>conflicting HTML</strong></p>"]
        )))
    let linked = "[选中](\(link))"
    XCTAssertEqual(view.string, fixture.prefix + linked)
    XCTAssertEqual(view.selectedRange(), fixture.bodyRange(location: linked.utf16.count))
    XCTAssertTrue(messages.isEmpty)

    let before = view.string
    XCTAssertFalse(
      coordinator.handlePaste(
        in: view,
        pasteboard: TestMarkdownPasteboardSource(
          strings: [.string: "plain", .html: "<p>plain</p>"]
        )))
    XCTAssertEqual(view.string, before)
    XCTAssertTrue(messages.isEmpty)

    XCTAssertTrue(
      coordinator.handlePaste(
        in: view,
        pasteboard: TestMarkdownPasteboardSource(
          strings: [.html: "<p><strong>semantic</strong></p>", .string: "semantic"]
        )))
    XCTAssertTrue(view.string.hasSuffix("**semantic**"))
    XCTAssertEqual(messages, ["已将富文本转换为 Markdown。"])

    XCTAssertTrue(
      coordinator.handlePaste(
        in: view,
        pasteboard: TestMarkdownPasteboardSource(
          strings: [.html: "<a href=\"https://example.com/a?utm_source=mail&amp;id=7\">clean</a>"]
        )))
    XCTAssertTrue(view.string.contains("[clean](https://example.com/a?id=7)"))
    XCTAssertFalse(view.string.contains("utm_source"))
    XCTAssertEqual(messages.last, "已将富文本转换为 Markdown，并移除 1 个跟踪参数。")
  }

  func testPasteDeliversOriginalImageFilesBeforePixelsAndStagesCopiedPNG() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "EditorPaste-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let imageFile = root.appendingPathComponent("existing.png")
    let textFile = root.appendingPathComponent("notes.txt")
    let png = try XCTUnwrap(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO/aZEQAAAAASUVORK5CYII="
      ))
    try png.write(to: imageFile)
    try Data("notes".utf8).write(to: textFile)

    let staging = root.appendingPathComponent("staging", isDirectory: true)
    var drops: [[URL]] = []
    let fixture = makeDocument(
      "😀 body", imageStore: PastedImageFileStore(rootDirectoryURL: staging),
      onDroppedFiles: { drops.append($0) })
    fixture.view.setSelectedRange(fixture.bodyRange(location: 2))
    XCTAssertTrue(
      fixture.coordinator.handlePaste(
        in: fixture.view,
        pasteboard: QualityEditorImagePasteboard(objects: [imageFile, textFile], data: png)
      ))
    XCTAssertEqual(drops, [[imageFile.standardizedFileURL]])
    XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))

    XCTAssertTrue(
      fixture.coordinator.handlePaste(
        in: fixture.view, pasteboard: TestMarkdownPasteboardSource(data: [.png: png])
      ))
    XCTAssertEqual(drops.count, 2)
    let pasted = try XCTUnwrap(drops.last?.first)
    XCTAssertEqual(
      pasted.deletingLastPathComponent().standardizedFileURL, staging.standardizedFileURL)
    XCTAssertEqual(pasted.pathExtension, "png")
    XCTAssertEqual(try Data(contentsOf: pasted), png)
    XCTAssertEqual(fixture.view.string, fixture.prefix + "😀 body")
    fixture.coordinator.flushPendingBindingWrites()
    XCTAssertEqual(fixture.coordinator.selectedRange, NSRange(location: 2, length: 0))
  }

  func testFailedImageStagingReportsAnErrorWithoutDroppingOrReplacingText() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "EditorPasteBlocked-\(UUID().uuidString)")
    let marker = Data("keep this file".utf8)
    try marker.write(to: root)
    defer { try? FileManager.default.removeItem(at: root) }
    var messages: [String] = []
    var drops: [[URL]] = []
    let fixture = makeDocument(
      "keep the selection",
      imageStore: PastedImageFileStore(rootDirectoryURL: root),
      onPasteMessage: { messages.append($0) },
      onDroppedFiles: { drops.append($0) }
    )
    let selection = fixture.bodyRange(location: 0, length: 4)
    fixture.view.setSelectedRange(selection)
    XCTAssertTrue(
      fixture.coordinator.handlePaste(
        in: fixture.view,
        pasteboard: TestMarkdownPasteboardSource(
          strings: [.string: "must not fall through"],
          data: [.png: Data([0x89, 0x50, 0x4E, 0x47])]
        )
      ))
    XCTAssertEqual(messages.count, 1)
    XCTAssertTrue(messages.first?.hasPrefix("粘贴图片失败：") == true)
    XCTAssertTrue(drops.isEmpty)
    XCTAssertEqual(try Data(contentsOf: root), marker)
    XCTAssertEqual(fixture.view.string, fixture.prefix + "keep the selection")
    XCTAssertEqual(fixture.view.selectedRange(), selection)
  }

  private func makeDocument(
    _ body: String,
    imageStore: PastedImageFileStore = PastedImageFileStore(),
    onPasteMessage: @escaping (String) -> Void = { _ in },
    onDroppedFiles: @escaping ([URL]) -> Void = { _ in }
  ) -> QualityEditorAcceptanceDocument {
    let prefix = "---\ntitle: A 😀 fixture\n---\n"
    let view = makeTextView()
    view.string = prefix + body
    var source = view.string
    var selection = NSRange(location: 0, length: 0)
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(get: { source }, set: { source = $0 }),
      bodyMarkdown: body,
      bodyUTF16Offset: prefix.utf16.count,
      pastedImageFileStore: imageStore,
      selectedRange: Binding(get: { selection }, set: { selection = $0 }),
      isFrontMatterSelection: .constant(false),
      comfortConfiguration: MarkdownEditorComfortConfiguration(automaticPairingEnabled: true),
      diagnostics: [],
      ghostText: "",
      ssgSnippets: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: onPasteMessage,
      onGhostTextAccepted: { _ in },
      onGhostTextDismissed: {},
      onSSGSnippetShortcut: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: onDroppedFiles,
      onDroppedMarkdown: { _, _, _ in }
    )
    return QualityEditorAcceptanceDocument(prefix: prefix, view: view, coordinator: coordinator)
  }
}

@MainActor
private struct QualityEditorAcceptanceDocument {
  let prefix: String
  let view: DroppableMarkdownTextView
  let coordinator: MacMarkdownTextView.Coordinator

  var offset: Int { prefix.utf16.count }

  func bodyRange(location: Int, length: Int = 0) -> NSRange {
    NSRange(location: offset + location, length: length)
  }
}

private struct QualityEditorImagePasteboard: MarkdownPasteboardSource {
  let objects: [URL]
  let data: Data

  func readObjects(
    forClasses classArray: [AnyClass],
    options: [NSPasteboard.ReadingOptionKey: Any]?
  ) -> [Any]? { objects }

  func data(forType dataType: NSPasteboard.PasteboardType) -> Data? {
    dataType == .png ? data : nil
  }

  func string(forType dataType: NSPasteboard.PasteboardType) -> String? { nil }

  var appKitPasteboard: NSPasteboard? { nil }
}
