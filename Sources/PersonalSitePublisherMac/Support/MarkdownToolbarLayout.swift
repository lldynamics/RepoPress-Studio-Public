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

enum MarkdownFormattingToolbarLayout {
  case automatic
  case compact
  case essential
  case scrollable
}
