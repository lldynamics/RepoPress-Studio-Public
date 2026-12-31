import Foundation

enum MarkdownToolbarFormattingItem: String, CaseIterable, Identifiable {
  case headingMenu
  case bold
  case italic
  case listMenu
  case link
  case image
  case insertMenu
  case formatMenu
  case inlineCode
  case blockquote
  case codeBlock
  case strikethrough
  case table
  case callout
  case horizontalRule
  case internalLink
  case snippets
  case video
  case chineseTypography

  var id: String { rawValue }
}

enum MarkdownToolbarLayout {
  /// On narrow columns, keep common commands in place and put both submenus in More.
  static let primaryFormattingItems: [MarkdownToolbarFormattingItem] = [
    .headingMenu,
    .bold,
    .italic,
    .listMenu,
    .link,
    .image,
    .insertMenu,
    .formatMenu,
  ]

  static let overflowMenus: [MarkdownToolbarFormattingItem] = [.insertMenu, .formatMenu]
  static let essentialItems = primaryFormattingItems.filter { !overflowMenus.contains($0) }

  /// Block and media insertions, grouped behind “插入”.
  static let insertMenuItems: [MarkdownToolbarFormattingItem] = [
    .codeBlock,
    .table,
    .callout,
    .horizontalRule,
    .video,
    .internalLink,
    .snippets,
  ]

  /// Less common inline and paragraph formatting, grouped behind “格式”.
  static let formatMenuItems: [MarkdownToolbarFormattingItem] = [
    .inlineCode,
    .blockquote,
    .strikethrough,
    .chineseTypography,
  ]
}

/// The row and both overflow menus are projections of the same selection.
/// Each command keeps one home at every toolbar width.
struct MarkdownFormattingToolSelection: Equatable {
  typealias Item = MarkdownToolbarFormattingItem

  static let storageKey = "writing.pinnedFormattingTools.v1"
  static let maximumCount = 6
  static let available = Item.allCases.filter { !MarkdownToolbarLayout.overflowMenus.contains($0) }
  private(set) var pinned: [Item]

  init(data: Data = Data()) {
    guard let ids = WorkbenchPreferenceJSON.decode([String].self, from: data) else {
      pinned = MarkdownToolbarLayout.essentialItems
      return
    }
    var unique = [Item]()
    for id in ids {
      guard let item = Item(rawValue: id), Self.available.contains(item), !unique.contains(item)
      else { continue }
      unique.append(item)
      if unique.count == Self.maximumCount { break }
    }
    // Distinguish an intentional empty row from obsolete or corrupted IDs.
    pinned = unique.isEmpty && !ids.isEmpty ? MarkdownToolbarLayout.essentialItems : unique
  }

  var data: Data { WorkbenchPreferenceJSON.encode(pinned.map(\.rawValue)) ?? Data() }
  var primary: [Item] { pinned + MarkdownToolbarLayout.overflowMenus }
  var insertItems: [Item] {
    ([.link, .image] + MarkdownToolbarLayout.insertMenuItems).filter { !pinned.contains($0) }
  }
  var formatItems: [Item] {
    ([.headingMenu, .bold, .italic, .listMenu] + MarkdownToolbarLayout.formatMenuItems)
      .filter { !pinned.contains($0) }
  }
  var remaining: [Item] { Self.available.filter { !pinned.contains($0) } }

  mutating func toggle(_ item: Item) {
    if let index = pinned.firstIndex(of: item) {
      pinned.remove(at: index)
    } else if Self.available.contains(item), pinned.count < Self.maximumCount {
      pinned.append(item)
    }
  }

  mutating func move(_ item: Item, by offset: Int) {
    guard let index = pinned.firstIndex(of: item), pinned.indices.contains(index + offset)
    else { return }
    pinned.swapAt(index, index + offset)
  }
}

enum MarkdownFormattingToolbarLayout {
  case automatic
  case compact
  case essential
  case scrollable
}
