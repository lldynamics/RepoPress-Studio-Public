import AppKit
import PublishingMarkdownCore
import SwiftUI

struct MarkdownEditorCommandActions {
  var draftID: UUID
  var canRewriteSelection: Bool
  var canUseFindReplace: Bool
  var showFindReplace: () -> Void
  var showKeyboardShortcuts: () -> Void
  var showSnippets: () -> Void
  var findPrevious: () -> Void
  var findNext: () -> Void
  var replaceCurrentOrNext: () -> Void
  var replaceAll: () -> Void
  var applyFormatting: (MarkdownFormattingCommand) -> Void
  var applyAdvancedFormatting: (MarkdownAdvancedFormattingCommand) -> Void = { _ in }
  var applyLineEditing: (MarkdownLineEditingCommand) -> Void = { _ in }
  var applyTableEditing: (MarkdownTableEditingCommand) -> Void = { _ in }
  var insertTable: () -> Void = {}
  var formatChineseTypography: () -> Void = {}
  var toggleSectionFold: () -> Void = {}
  var insertImages: () -> Void
  var runPreflight: () -> Void
  var rewriteSelection: () -> Void
  var openAIAssistant: () -> Void
  var copyAIPrompt: () -> Void
  var openExternalBrowserPreview: () -> Void = {}
  var printDocument: () -> Void = {}
  var saveDocument: (() -> Void)? = nil
  var exportDocument: ((MarkdownDocumentExportFormat) -> Void)? = nil
  var copyForWeChatAndZhihu: (() -> Void)? = nil
  var isSplitPreviewPresented = false
  var toggleSplitPreview: (() -> Void)? = nil
}

enum MarkdownFormattingResponderBridge {
  @MainActor
  static func perform(_ command: MarkdownFormattingCommand) -> Bool {
    let selectorName: String
    switch command {
    case .bold:
      selectorName = "applyMarkdownBold:"
    case .italic:
      selectorName = "applyMarkdownItalic:"
    case .link:
      selectorName = "applyMarkdownLink:"
    case .heading(let level):
      guard (1...6).contains(level) else { return false }
      selectorName = "applyMarkdownHeading\(level):"
    }
    return NSApp.sendAction(NSSelectorFromString(selectorName), to: nil, from: nil)
  }
}

enum MarkdownLineEditingResponderBridge {
  @MainActor
  static func perform(_ command: MarkdownLineEditingCommand) -> Bool {
    let selectorName: String
    switch command {
    case .moveUp:
      selectorName = "moveMarkdownLineUp:"
    case .moveDown:
      selectorName = "moveMarkdownLineDown:"
    case .duplicateAbove:
      selectorName = "duplicateMarkdownLineAbove:"
    case .duplicateBelow:
      selectorName = "duplicateMarkdownLineBelow:"
    case .toggleTaskCompletion:
      selectorName = "toggleMarkdownTaskCompletion:"
    case .deleteLine:
      selectorName = "deleteMarkdownLine:"
    case .toggleComment:
      selectorName = "toggleMarkdownLineComment:"
    }
    return NSApp.sendAction(NSSelectorFromString(selectorName), to: nil, from: nil)
  }
}

enum MarkdownTableEditingResponderBridge {
  @MainActor
  static func perform(_ command: MarkdownTableEditingCommand) -> Bool {
    let selectorName: String
    switch command {
    case .navigateForward, .navigateBackward:
      return false
    case .format:
      selectorName = "formatMarkdownTable:"
    case .insertRowAbove:
      selectorName = "insertMarkdownTableRowAbove:"
    case .insertRowBelow:
      selectorName = "insertMarkdownTableRowBelow:"
    case .deleteRow:
      selectorName = "deleteMarkdownTableRow:"
    case .moveRowUp:
      selectorName = "moveMarkdownTableRowUp:"
    case .moveRowDown:
      selectorName = "moveMarkdownTableRowDown:"
    case .insertColumnBefore:
      selectorName = "insertMarkdownTableColumnBefore:"
    case .insertColumnAfter:
      selectorName = "insertMarkdownTableColumnAfter:"
    case .deleteColumn:
      selectorName = "deleteMarkdownTableColumn:"
    case .moveColumnLeft:
      selectorName = "moveMarkdownTableColumnLeft:"
    case .moveColumnRight:
      selectorName = "moveMarkdownTableColumnRight:"
    case .alignColumn(let alignment):
      switch alignment {
      case .none:
        selectorName = "alignMarkdownTableColumnNone:"
      case .left:
        selectorName = "alignMarkdownTableColumnLeft:"
      case .center:
        selectorName = "alignMarkdownTableColumnCenter:"
      case .right:
        selectorName = "alignMarkdownTableColumnRight:"
      }
    }
    return NSApp.sendAction(NSSelectorFromString(selectorName), to: nil, from: nil)
  }
}

extension KeyboardShortcut {
  /// Yields to 导入资料…, which uses the same keys while the library is active.
  static let insertImages = KeyboardShortcut("i", modifiers: [.command, .shift])
}
