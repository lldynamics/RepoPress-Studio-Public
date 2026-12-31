import AppKit
import PublishingMarkdownCore

@MainActor
struct MarkdownTextViewSyntaxPalette {
  let fontSize: Double
  let lineSpacing: Double
  let bodyFontStyle: MarkdownEditorBodyFontStyle
  let baseFont: NSFont
  let defaultAttributes: [NSAttributedString.Key: Any]
  let styleAttributes: [MarkdownSyntaxHighlightStyle: [NSAttributedString.Key: Any]]
  let codeTokenAttributes: [MarkdownCodeTokenKind: [NSAttributedString.Key: Any]]
  let inactiveMarkerAttributes: [NSAttributedString.Key: Any]
  let inactiveMarkerLayoutFont: NSFont
  let inactiveTaskMarkerLayoutFont: NSFont

  init(configuration: MarkdownEditorComfortConfiguration) {
    fontSize = configuration.fontSize
    lineSpacing = configuration.lineSpacing
    bodyFontStyle = configuration.bodyFontStyle
    let size = CGFloat(configuration.fontSize)
    let baseFont = Self.bodyFont(
      style: configuration.bodyFontStyle, size: size, weight: .regular
    )
    let codeFont = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    let emphasizedFont = Self.bodyFont(
      style: configuration.bodyFontStyle, size: size, weight: .semibold
    )
    let paragraphStyle = NSMutableParagraphStyle()
    paragraphStyle.lineSpacing = CGFloat(configuration.lineSpacing)
    paragraphStyle.paragraphSpacing = min(4, size * 0.18)
    let codeStyle = NSMutableParagraphStyle()
    codeStyle.setParagraphStyle(paragraphStyle)
    codeStyle.firstLineHeadIndent = 10
    codeStyle.headIndent = 10
    codeStyle.paragraphSpacing = 2
    let quoteStyle = NSMutableParagraphStyle()
    quoteStyle.setParagraphStyle(paragraphStyle)
    quoteStyle.headIndent = 16
    quoteStyle.paragraphSpacing = 5

    func headingAttributes(
      scale: CGFloat,
      weight: NSFont.Weight,
      spacingBefore: CGFloat,
      spacingAfter: CGFloat
    ) -> [NSAttributedString.Key: Any] {
      let headingParagraphStyle: NSMutableParagraphStyle
      if let mutableCopy = paragraphStyle.mutableCopy() as? NSMutableParagraphStyle {
        headingParagraphStyle = mutableCopy
      } else {
        headingParagraphStyle = NSMutableParagraphStyle()
        headingParagraphStyle.setParagraphStyle(paragraphStyle)
      }
      headingParagraphStyle.paragraphSpacingBefore = spacingBefore
      headingParagraphStyle.paragraphSpacing = spacingAfter
      return [
        .foregroundColor: WorkbenchThemeNSColor.primary,
        .font: NSFont.systemFont(
          ofSize: CGFloat(configuration.fontSize) * scale,
          weight: weight
        ),
        .paragraphStyle: headingParagraphStyle,
      ]
    }

    self.baseFont = baseFont
    defaultAttributes = [
      .font: baseFont,
      .foregroundColor: NSColor.labelColor,
      .paragraphStyle: paragraphStyle,
    ]
    inactiveMarkerAttributes = [
      .foregroundColor: NSColor.clear,
      .underlineColor: NSColor.clear,
    ]
    inactiveMarkerLayoutFont = NSFont.systemFont(ofSize: 0.01)
    // Six concealed source characters must reserve the 16pt checkbox and its
    // gap. The former proportional 3.5pt font pushed the box into the margin.
    inactiveTaskMarkerLayoutFont = NSFont.monospacedSystemFont(ofSize: 6, weight: .regular)
    styleAttributes = [
      .heading: [
        .foregroundColor: WorkbenchThemeNSColor.primary,
        .font: emphasizedFont,
      ],
      .heading1: headingAttributes(
        scale: 1.62, weight: .bold, spacingBefore: 12, spacingAfter: 6),
      .heading2: headingAttributes(
        scale: 1.36, weight: .semibold, spacingBefore: 10, spacingAfter: 5),
      .heading3: headingAttributes(
        scale: 1.20, weight: .semibold, spacingBefore: 8, spacingAfter: 4),
      .heading4: headingAttributes(
        scale: 1.12, weight: .semibold, spacingBefore: 8, spacingAfter: 4),
      .heading5: headingAttributes(
        scale: 1.04, weight: .semibold, spacingBefore: 6, spacingAfter: 3),
      .heading6: headingAttributes(
        scale: 1.0, weight: .semibold, spacingBefore: 5, spacingAfter: 3),
      .codeBlock: [
        .font: codeFont,
        .paragraphStyle: codeStyle,
        .foregroundColor: NSColor.labelColor,
        .backgroundColor: Self.codeBackgroundColor,
      ],
      .link: [
        .foregroundColor: NSColor.linkColor,
        .underlineStyle: NSUnderlineStyle.single.rawValue,
        .underlineColor: NSColor.linkColor,
      ],
      // List item text keeps the body color; only the drawn bullet/ordinal is
      // tinted. Status colors (success/warning) are reserved for status.
      .list: [:],
      .quote: [
        // The drawn leading bar identifies quotes; a text-background fill was
        // indistinguishable from the editor surface.
        .foregroundColor: NSColor.secondaryLabelColor,
        .paragraphStyle: quoteStyle,
      ],
      // Font traits are composed by MarkdownTextViewSemanticAttributeApplier
      // so nested emphasis preserves heading and code font sizes.
      .bold: [:],
      .italic: [:],
      .strikethrough: [
        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
        .strikethroughColor: NSColor.secondaryLabelColor,
      ],
      .inlineCode: [
        .font: codeFont,
        .foregroundColor: NSColor.labelColor,
        .backgroundColor: Self.codeBackgroundColor,
      ],
      .html: [
        .font: codeFont,
        .foregroundColor: NSColor.systemPurple,
      ],
    ]
    codeTokenAttributes = [
      .keyword: [
        .foregroundColor: Self.adaptiveColor(light: (0.65, 0.09, 0.56), dark: (0.96, 0.50, 0.80))
      ],
      .type: [
        .foregroundColor: Self.adaptiveColor(light: (0.04, 0.41, 0.56), dark: (0.42, 0.80, 0.92))
      ],
      .string: [
        .foregroundColor: Self.adaptiveColor(light: (0.74, 0.15, 0.12), dark: (0.98, 0.64, 0.50))
      ],
      .number: [
        .foregroundColor: Self.adaptiveColor(light: (0.32, 0.20, 0.68), dark: (0.78, 0.68, 0.98))
      ],
      .comment: [
        .foregroundColor: Self.adaptiveColor(light: (0.24, 0.48, 0.27), dark: (0.50, 0.70, 0.52))
      ],
      .attribute: [
        .foregroundColor: Self.adaptiveColor(light: (0.52, 0.32, 0.04), dark: (0.94, 0.76, 0.42))
      ],
    ]
  }

  private static func adaptiveColor(
    light: (CGFloat, CGFloat, CGFloat),
    dark: (CGFloat, CGFloat, CGFloat)
  ) -> NSColor {
    NSColor(name: nil) { appearance in
      let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      let rgb = isDark ? dark : light
      return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
    }
  }

  private static var codeBackgroundColor: NSColor {
    NSColor(name: nil) { appearance in
      let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      return isDark
        ? NSColor.white.withAlphaComponent(0.14)
        : NSColor.black.withAlphaComponent(0.06)
    }
  }

  func matches(_ configuration: MarkdownEditorComfortConfiguration) -> Bool {
    fontSize == configuration.fontSize && lineSpacing == configuration.lineSpacing
      && bodyFontStyle == configuration.bodyFontStyle
  }

  static func bodyFont(
    style: MarkdownEditorBodyFontStyle,
    size: CGFloat,
    weight: NSFont.Weight
  ) -> NSFont {
    switch style {
    case .monospaced:
      return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    case .proportional:
      return NSFont.systemFont(ofSize: size, weight: weight)
    case .serif:
      let system = NSFont.systemFont(ofSize: size, weight: weight)
      guard let serifDescriptor = system.fontDescriptor.withDesign(.serif) else {
        return system
      }
      // New York has no CJK glyphs; cascade to Songti so Chinese prose keeps a
      // matching serif instead of falling back to the sans-serif PingFang.
      let cascaded = serifDescriptor.addingAttributes([
        .cascadeList: [NSFontDescriptor(name: "Songti SC", size: size)]
      ])
      return NSFont(descriptor: cascaded, size: size) ?? system
    }
  }
}
