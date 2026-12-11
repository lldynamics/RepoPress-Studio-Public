import Foundation
import PublishingCoreSupport

/// Converts Foundation's parsed Markdown attributes into safe, semantic HTML.
///
/// `NSAttributedString`'s HTML exporter does not preserve Markdown presentation
/// intents. In particular, headings, paragraphs, and list items are flattened
/// into one paragraph. This renderer keeps those intents and emits the matching
/// block elements while still relying on Foundation for Markdown parsing.
public enum MarkdownHTMLRenderingService {
  public static func renderBody(_ markdown: String) -> String {
    renderBody(markdown, rendersTaskLists: false)
  }

  public static func renderBody(
    _ markdown: String, rendersTaskLists: Bool, includesSourceLines: Bool = false
  ) -> String {
    guard !markdown.isEmpty else { return "" }

    do {
      var options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
      options.appliesSourcePositionAttributes = rendersTaskLists || includesSourceLines
      let attributed = try AttributedString(markdown: markdown, options: options)
      let lines =
        rendersTaskLists
        ? markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) : []
      return render(attributed, sourceLines: lines, includesSourceLines: includesSourceLines)
    } catch {
      return "<pre><code>\(escapeHTML(markdown))</code></pre>"
    }
  }

  /// Renders the explicit, sanitized HTML subset used by the in-app article preview.
  /// The default `renderBody` API intentionally continues to escape all raw HTML.
  public static func renderPreviewBodyAllowingSanitizedHTML(_ markdown: String) -> String {
    let mathPrepared = LocalKaTeXPreviewService.prepare(markdown: markdown)
    let prepared = MarkdownEmbeddedHTMLService.prepare(markdown: mathPrepared.markdown)
    let embeddedHTML = MarkdownEmbeddedHTMLService.restore(
      renderedHTML: renderBody(prepared.markdown),
      replacements: prepared.replacements
    )
    return LocalKaTeXPreviewService.restore(
      renderedHTML: embeddedHTML,
      replacements: mathPrepared.replacements
    )
  }
}

extension MarkdownHTMLRenderingService {
  fileprivate struct OpenBlock {
    let identity: Int
    let closingHTML: String
    let suppressesText: Bool
    let rendersVerbatimText: Bool
  }

  fileprivate static func render(
    _ attributed: AttributedString, sourceLines: [Substring], includesSourceLines: Bool
  ) -> String {
    var html = ""
    var openBlocks: [OpenBlock] = []

    for run in attributed.runs {
      let components = Array(
        (run[AttributeScopes.FoundationAttributes.PresentationIntentAttribute.self]?.components
          ?? []).reversed()
      )
      let identities = components.map(\.identity)
      let commonCount = commonPrefixCount(
        openBlocks.map(\.identity),
        identities
      )

      for block in openBlocks[commonCount...].reversed() {
        html += block.closingHTML
      }
      openBlocks.removeLast(openBlocks.count - commonCount)

      for (index, component) in components.dropFirst(commonCount).enumerated() {
        let componentIndex = commonCount + index
        let block = block(
          for: component,
          components: components,
          componentIndex: componentIndex
        )
        var opening = block.openingHTML
        if includesSourceLines, let line = run.markdownSourcePosition?.startLine, line > 0,
          let end = opening.firstIndex(of: ">")
        {
          opening.insert(contentsOf: " data-source-line=\"\(line)\"", at: end)
        }
        html += opening
        openBlocks.append(block.openBlock)
      }

      guard openBlocks.last?.suppressesText != true else {
        continue
      }

      var text = String(attributed[run.range].characters)
      if !sourceLines.isEmpty, text.hasPrefix("["),
        components.dropFirst(commonCount).contains(where: {
          if case .listItem = $0.kind { return true }
          return false
        }),
        let checked = taskMarker(in: text, position: run.markdownSourcePosition, lines: sourceLines)
      {
        html +=
          checked
          ? #"<input type="checkbox" disabled checked> "# : #"<input type="checkbox" disabled> "#
        text.removeFirst(4)
      }
      if openBlocks.contains(where: \.rendersVerbatimText) {
        html += escapeHTML(text)
      } else {
        html += renderInline(text, run: run)
      }
    }

    for block in openBlocks.reversed() {
      html += block.closingHTML
    }
    return html
  }

  // Compare against the source so escaped brackets and inline code remain literal.
  private static func taskMarker(
    in text: String, position: AttributedString.MarkdownSourcePosition?, lines: [Substring]
  ) -> Bool? {
    let marker = text.prefix(4)
    guard ["[ ] ", "[x] ", "[X] "].contains(marker), let position,
      lines.indices.contains(position.startLine - 1), position.startColumn > 0
    else { return nil }
    let line = lines[position.startLine - 1].utf8
    let offset = position.startColumn - 1
    guard line.dropFirst(offset).starts(with: marker.utf8) else { return nil }
    let prefix = String(decoding: line.prefix(offset), as: UTF8.self)
    guard
      prefix.range(of: #"(?:^|[>\s])(?:[-+*]|[0-9]{1,9}[.)])[ \t]+$"#, options: .regularExpression)
        != nil
    else { return nil }
    return marker != "[ ] "
  }

  fileprivate static func commonPrefixCount(_ lhs: [Int], _ rhs: [Int]) -> Int {
    zip(lhs, rhs).prefix(while: ==).count
  }

  fileprivate static func block(
    for component: PresentationIntent.IntentType,
    components: [PresentationIntent.IntentType],
    componentIndex: Int
  ) -> (openingHTML: String, openBlock: OpenBlock) {
    let openingHTML: String
    let closingHTML: String
    let suppressesText: Bool
    let rendersVerbatimText: Bool

    switch component.kind {
    case .paragraph:
      openingHTML = "<p>"
      closingHTML = "</p>\n"
      suppressesText = false
      rendersVerbatimText = false
    case .header(let level):
      let safeLevel = min(max(level, 1), 6)
      openingHTML = "<h\(safeLevel)>"
      closingHTML = "</h\(safeLevel)>\n"
      suppressesText = false
      rendersVerbatimText = false
    case .unorderedList:
      openingHTML = "<ul>\n"
      closingHTML = "</ul>\n"
      suppressesText = false
      rendersVerbatimText = false
    case .orderedList:
      if components.indices.contains(componentIndex + 1),
        case .listItem(let ordinal) = components[componentIndex + 1].kind, ordinal != 1
      {
        openingHTML = "<ol start=\"\(ordinal)\">\n"
      } else {
        openingHTML = "<ol>\n"
      }
      closingHTML = "</ol>\n"
      suppressesText = false
      rendersVerbatimText = false
    case .listItem:
      openingHTML = "<li>"
      closingHTML = "</li>\n"
      suppressesText = false
      rendersVerbatimText = false
    case .blockQuote:
      openingHTML = "<blockquote>\n"
      closingHTML = "</blockquote>\n"
      suppressesText = false
      rendersVerbatimText = false
    case .codeBlock(let languageHint):
      let languageClass =
        languageHint
        .flatMap(safeLanguageClass)
        .map { " class=\"language-\($0)\"" }
        ?? ""
      openingHTML = "<pre><code\(languageClass)>"
      closingHTML = "</code></pre>\n"
      suppressesText = false
      rendersVerbatimText = true
    case .thematicBreak:
      openingHTML = "<hr>\n"
      closingHTML = ""
      suppressesText = true
      rendersVerbatimText = false
    case .table:
      openingHTML = "<table>\n"
      closingHTML = "</table>\n"
      suppressesText = false
      rendersVerbatimText = false
    case .tableHeaderRow:
      openingHTML = "<thead><tr>"
      closingHTML = "</tr></thead>\n"
      suppressesText = false
      rendersVerbatimText = false
    case .tableRow:
      openingHTML = "<tbody><tr>"
      closingHTML = "</tr></tbody>\n"
      suppressesText = false
      rendersVerbatimText = false
    case .tableCell:
      let isHeader = components[..<componentIndex].contains {
        if case .tableHeaderRow = $0.kind { return true }
        return false
      }
      openingHTML = isHeader ? "<th>" : "<td>"
      closingHTML = isHeader ? "</th>" : "</td>"
      suppressesText = false
      rendersVerbatimText = false
    default:
      openingHTML = "<div>"
      closingHTML = "</div>\n"
      suppressesText = false
      rendersVerbatimText = false
    }

    return (
      openingHTML,
      OpenBlock(
        identity: component.identity,
        closingHTML: closingHTML,
        suppressesText: suppressesText,
        rendersVerbatimText: rendersVerbatimText
      )
    )
  }

  fileprivate static func renderInline(
    _ text: String,
    run: AttributedString.Runs.Run
  ) -> String {
    let intent = run[
      AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self
    ]
    if intent?.contains(.lineBreak) == true {
      return "<br>\n"
    }

    var result = escapeHTML(text)

    if let imageURL = run[AttributeScopes.FoundationAttributes.ImageURLAttribute.self],
      let source = safeURLString(imageURL, allowsImageData: true)
    {
      return "<img src=\"\(escapeHTMLAttribute(source))\" alt=\"\(escapeHTMLAttribute(text))\">"
    }
    if intent?.contains(.code) == true {
      result = "<code>\(result)</code>"
    }
    if intent?.contains(.stronglyEmphasized) == true {
      result = "<strong>\(result)</strong>"
    }
    if intent?.contains(.emphasized) == true {
      result = "<em>\(result)</em>"
    }
    if intent?.contains(.strikethrough) == true {
      result = "<del>\(result)</del>"
    }
    if let link = run[AttributeScopes.FoundationAttributes.LinkAttribute.self],
      let destination = safeURLString(link, allowsImageData: false)
    {
      result = "<a href=\"\(escapeHTMLAttribute(destination))\">\(result)</a>"
    }
    return result
  }

  fileprivate static func safeLanguageClass(_ value: String) -> String? {
    let safe = value.unicodeScalars.filter {
      CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
    }
    return String(String.UnicodeScalarView(safe)).nilIfEmpty
  }

  fileprivate static func safeURLString(
    _ url: URL,
    allowsImageData: Bool
  ) -> String? {
    let value = url.absoluteString
    guard let scheme = url.scheme?.lowercased() else {
      let compact = String(
        String.UnicodeScalarView(
          value.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
              && !CharacterSet.whitespacesAndNewlines.contains($0)
          }
        )
      )
      if compact.hasPrefix("//") || compact.hasPrefix("/\\") || compact.hasPrefix("\\") {
        return nil
      }
      if compact.hasPrefix("/"),
        compact.prefix(while: { $0 != "?" && $0 != "#" }).contains("\\")
      {
        return nil
      }
      return value
    }
    if ["http", "https", "mailto"].contains(scheme) {
      return value
    }
    if allowsImageData,
      scheme == "data",
      value.lowercased().hasPrefix("data:image/")
    {
      return value
    }
    return nil
  }

  fileprivate static func escapeHTML(_ value: String) -> String {
    MarkupEscaping.html(value)
  }

  fileprivate static func escapeHTMLAttribute(_ value: String) -> String {
    escapeHTML(value)
  }
}
