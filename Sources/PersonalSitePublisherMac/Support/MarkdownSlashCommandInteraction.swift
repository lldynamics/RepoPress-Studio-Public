import AppKit
import Foundation
import PublishingMarkdownCore

enum MarkdownSlashCommandKey: Equatable {
  case moveUp
  case moveDown
  case select
  case dismiss

  static func from(
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags
  ) -> Self? {
    // AppKit can attach `.function` to arrow keys and `.numericPad` to the
    // keypad Enter key. Those describe the physical key, not a user shortcut,
    // so only reject modifiers that intentionally alter the command.
    let shortcutModifiers = modifiers.intersection([.command, .control, .option, .shift])
    guard shortcutModifiers.isEmpty else { return nil }

    switch keyCode {
    case 126:
      return .moveUp
    case 125:
      return .moveDown
    case 36, 76, 48:
      return .select
    case 53:
      return .dismiss
    default:
      return nil
    }
  }
}

enum MarkdownSlashCommandKeyDisposition: Equatable {
  case notPresented
  case passThroughAndDismiss
  case moveSelection(Int)
  case selectItem(Int)
  case dismiss
}

enum MarkdownSlashCommandSelection {
  static func move(
    currentIndex: Int,
    itemCount: Int,
    direction: MarkdownSlashCommandKey
  ) -> Int {
    guard itemCount > 0 else { return 0 }
    let current = min(max(currentIndex, 0), itemCount - 1)
    switch direction {
    case .moveUp:
      return current == 0 ? itemCount - 1 : current - 1
    case .moveDown:
      return current == itemCount - 1 ? 0 : current + 1
    case .select, .dismiss:
      return current
    }
  }

  static func resolveKey(
    _ key: MarkdownSlashCommandKey,
    isPresented: Bool,
    currentIndex: Int,
    filteredItemCount: Int
  ) -> MarkdownSlashCommandKeyDisposition {
    guard isPresented else { return .notPresented }
    switch key {
    case .moveUp, .moveDown:
      guard filteredItemCount > 0 else { return .passThroughAndDismiss }
      return .moveSelection(
        move(currentIndex: currentIndex, itemCount: filteredItemCount, direction: key)
      )
    case .select:
      guard filteredItemCount > 0 else { return .passThroughAndDismiss }
      return .selectItem(min(max(currentIndex, 0), filteredItemCount - 1))
    case .dismiss:
      return .dismiss
    }
  }
}

enum MarkdownSlashCommandText {
  static func query(in body: String, caretUTF16Location: Int) -> String? {
    slashLineMatch(in: body, caretUTF16Location: caretUTF16Location)?.query
  }

  static func replacementRange(
    in body: String,
    caretUTF16Location: Int
  ) -> NSRange? {
    slashLineMatch(in: body, caretUTF16Location: caretUTF16Location)?.replacementRange
  }

  private static func slashLineMatch(
    in body: String,
    caretUTF16Location: Int
  ) -> (query: String, replacementRange: NSRange)? {
    let source = body as NSString
    guard caretUTF16Location > 0, caretUTF16Location <= source.length else {
      return nil
    }

    let textUpToCaret = source.substring(to: caretUTF16Location)
    guard let lastLine = textUpToCaret.components(separatedBy: .newlines).last,
      let slashOffset = MarkdownCursorCompletionService.slashTriggerOffsetInLine(lastLine)
    else {
      return nil
    }

    let lineLength = (lastLine as NSString).length
    guard lineLength <= caretUTF16Location, slashOffset < lineLength else { return nil }
    let lineStart = caretUTF16Location - lineLength
    let slashLocation = lineStart + slashOffset
    let slashLength = caretUTF16Location - slashLocation
    let query = (lastLine as NSString).substring(from: slashOffset + 1)
    guard !query.contains(where: \.isWhitespace) else {
      return nil
    }
    guard !isInsideFencedCodeBlock(in: source, before: lineStart) else {
      return nil
    }

    return (
      query: query,
      replacementRange: NSRange(location: slashLocation, length: slashLength)
    )
  }

  private static func isInsideFencedCodeBlock(
    in source: NSString,
    before location: Int
  ) -> Bool {
    guard location > 0 else { return false }
    let prefix = source.substring(to: min(location, source.length))
    var activeFence: (character: Character, count: Int)?

    prefix.enumerateLines { line, _ in
      var leadingSpaces = 0
      var index = line.startIndex
      while index < line.endIndex, line[index] == " ", leadingSpaces < 4 {
        leadingSpaces += 1
        index = line.index(after: index)
      }
      guard leadingSpaces < 4, index < line.endIndex else { return }
      let marker = line[index]
      guard marker == "`" || marker == "~" else { return }
      var markerCount = 0
      while index < line.endIndex, line[index] == marker {
        markerCount += 1
        index = line.index(after: index)
      }
      guard markerCount >= 3 else { return }
      let rest = line[index...]
      if let current = activeFence {
        if current.character == marker,
          markerCount >= current.count,
          rest.allSatisfy({ $0 == " " || $0 == "\t" })
        {
          activeFence = nil
        }
      } else {
        if marker == "`", rest.contains("`") {
          return
        }
        activeFence = (marker, markerCount)
      }
    }

    return activeFence != nil
  }
}
