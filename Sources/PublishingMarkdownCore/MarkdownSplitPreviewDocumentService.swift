import Foundation
import PublishingCoreSupport

public struct MarkdownSplitPreviewTheme: Equatable, Sendable {
  public var isDark: Bool
  public var isHighContrast: Bool
  public var usesWarmPaper: Bool
  public var fontSize: Double
  public var lineSpacing: Double
  public var usesSerifBody: Bool

  public init(
    isDark: Bool = false,
    isHighContrast: Bool = false,
    usesWarmPaper: Bool = true,
    fontSize: Double = 16,
    lineSpacing: Double = 6,
    usesSerifBody: Bool = false
  ) {
    self.isDark = isDark
    self.isHighContrast = isHighContrast
    self.usesWarmPaper = usesWarmPaper
    self.fontSize = min(max(fontSize.isFinite ? fontSize : 16, 12), 28)
    self.lineSpacing = min(max(lineSpacing.isFinite ? lineSpacing : 6, 0), 24)
    self.usesSerifBody = usesSerifBody
  }
}

public struct MarkdownSplitPreviewMermaidItem: Equatable, Sendable, Codable {
  public var id: String
  public var source: String
  public var sourceLine: Int

  public init(id: String, source: String, sourceLine: Int) {
    self.id = id
    self.source = source
    self.sourceLine = sourceLine
  }
}

public struct MarkdownSplitPreviewMathItem: Equatable, Sendable, Codable {
  public var id: String
  public var source: String
  public var displayMode: Bool

  public init(id: String, source: String, displayMode: Bool) {
    self.id = id
    self.source = source
    self.displayMode = displayMode
  }
}

public struct MarkdownSplitPreviewDocument: Equatable, Sendable {
  public var titleHTML: String
  public var bodyHTML: String
  public var mermaidItems: [MarkdownSplitPreviewMermaidItem]
  public var mathItems: [MarkdownSplitPreviewMathItem]
  public var anchorLines: [Int]

  public init(
    titleHTML: String,
    bodyHTML: String,
    mermaidItems: [MarkdownSplitPreviewMermaidItem],
    mathItems: [MarkdownSplitPreviewMathItem],
    anchorLines: [Int]
  ) {
    self.titleHTML = titleHTML
    self.bodyHTML = bodyHTML
    self.mermaidItems = mermaidItems
    self.mathItems = mathItems
    self.anchorLines = anchorLines
  }
}

/// Offline, zero-process Markdown preview compiler with source-line anchors,
/// aligned GFM tables, inline/block math, Mermaid placeholders, callouts, and
/// SSG shortcode summaries.
public enum MarkdownSplitPreviewDocumentService {
  public static let contentSecurityPolicy =
    "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
    + "img-src data:; font-src 'none'; connect-src 'none'; "
    + "frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"

  public static func render(
    title: String,
    markdown: String,
    attachmentDataURLs: [String: String] = [:],
    copyCodeLabel: String = "复制代码",
    copiedCodeLabel: String = "已复制"
  ) -> MarkdownSplitPreviewDocument {
    let localURLs = localAttachmentMap(
      attachmentDataURLs.filter { $0.value.prefix(11).lowercased() == "data:image/" }
        .map { ($0.key, $0.value) })
    return render(
      title: title, markdown: markdown,
      resolveAttachmentDataURL: localURLs.isEmpty ? nil : { localURLs[$0] },
      copyCodeLabel: copyCodeLabel, copiedCodeLabel: copiedCodeLabel)
  }

  package static func render(
    title: String,
    markdown: String,
    resolveAttachmentDataURL: ((String) -> String?)?,
    copyCodeLabel: String,
    copiedCodeLabel: String
  ) -> MarkdownSplitPreviewDocument {
    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let titleHTML =
      trimmedTitle.isEmpty
      ? ""
      : "<h1 class=\"preview-article-title\" data-source-line=\"1\">\(MarkupEscaping.html(trimmedTitle))</h1>\n"

    guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      let emptyHint = MarkupEscaping.html(CoreL10n.text("开始输入正文后，右侧会实时渲染排版预览。"))
      return MarkdownSplitPreviewDocument(
        titleHTML: titleHTML,
        bodyHTML: "<p class=\"preview-empty-hint\" data-source-line=\"1\">\(emptyHint)</p>",
        mermaidItems: [],
        mathItems: [],
        anchorLines: trimmedTitle.isEmpty ? [] : [1]
      )
    }

    var state = RenderState(resolveAttachmentDataURL: resolveAttachmentDataURL)
    let lines = splitLines(markdown)
    let shortcodeMap = wholeLineShortcodesByStartLine(in: markdown, lines: lines)
    var bodyHTML = ""
    var index = 0

    while index < lines.count {
      let line = lines[index]
      let trimmed = line.text.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty {
        index += 1
        continue
      }

      if let shortcode = shortcodeMap[line.number], shortcode.endIndex < lines.count {
        bodyHTML += renderShortcode(shortcode.occurrence, sourceLine: line.number)
        state.anchorLines.append(line.number)
        index = shortcode.endIndex + 1
        continue
      }

      if let fence = parseFenceOpening(line.text) {
        let startLine = line.number
        var cursor = index + 1
        var innerLines: [String] = []
        while cursor < lines.count {
          if isClosingFence(lines[cursor].text, opening: fence) {
            break
          }
          innerLines.append(lines[cursor].text)
          cursor += 1
        }
        let innerSource = innerLines.joined(separator: "\n")
        if fence.info.lowercased() == "mermaid" {
          bodyHTML += state.renderMermaid(source: innerSource, sourceLine: startLine)
        } else {
          bodyHTML += renderCodeFence(
            source: innerSource,
            language: fence.info,
            sourceLine: startLine,
            copyLabel: copyCodeLabel,
            copiedLabel: copiedCodeLabel
          )
        }
        state.anchorLines.append(startLine)
        index = min(cursor + 1, lines.count)
        continue
      }

      if let mathBlock = parseDisplayMathBlock(lines: lines, startIndex: index) {
        bodyHTML += state.renderDisplayMath(source: mathBlock.formula, sourceLine: line.number)
        state.anchorLines.append(line.number)
        index = mathBlock.nextIndex
        continue
      }

      if let tableBlock = parseTableBlock(lines: lines, startIndex: index) {
        bodyHTML += state.renderTable(tableBlock, sourceLine: line.number)
        state.anchorLines.append(line.number)
        index = tableBlock.nextIndex
        continue
      }

      if let calloutBlock = parseCalloutBlock(lines: lines, startIndex: index) {
        bodyHTML += state.renderCallout(calloutBlock, sourceLine: line.number)
        state.anchorLines.append(line.number)
        index = calloutBlock.nextIndex
        continue
      }

      let chunk = consumeStandardMarkdownChunk(
        lines: lines,
        startIndex: index,
        shortcodeStartLines: Set(shortcodeMap.keys)
      )
      bodyHTML += state.renderStandardMarkdown(chunk.markdown, sourceLine: line.number)
      state.anchorLines.append(line.number)
      index = chunk.nextIndex
    }

    return MarkdownSplitPreviewDocument(
      titleHTML: titleHTML,
      bodyHTML: bodyHTML,
      mermaidItems: state.mermaidItems,
      mathItems: state.mathItems,
      anchorLines: state.anchorLines
    )
  }

  public static func shellHTML(theme: MarkdownSplitPreviewTheme = .init()) -> String {
    """
    <!doctype html>
    <html>
    <head>
      <meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
      <style id="repopress-preview-style">
      \(stylesheet(for: theme))
      </style>
    </head>
    <body>
      <main id="preview-root" class="preview-root"></main>
    </body>
    </html>
    """
  }

  public static func stylesheet(for theme: MarkdownSplitPreviewTheme) -> String {
    let background: String
    let surface: String
    let foreground: String
    let secondary: String
    let border: String
    let accent: String
    if theme.isHighContrast {
      if theme.isDark {
        background = "#121314"
        surface = "#1c1e1f"
        foreground = "#f6f7f6"
        secondary = "#d7ddd9"
        border = "rgba(255,255,255,0.34)"
        accent = "#9be0c4"
      } else {
        background = "#ffffff"
        surface = "#f2f4f5"
        foreground = "#111312"
        secondary = "#343936"
        border = "rgba(17,19,18,0.32)"
        accent = "#1d4d3a"
      }
    } else if theme.isDark {
      background = theme.usesWarmPaper ? "#20211d" : "#1b1c1d"
      surface = "#282a26"
      foreground = "#e7e8e5"
      secondary = "#b2b6af"
      border = "rgba(255,255,255,0.16)"
      accent = "#7ac7a9"
    } else {
      background = theme.usesWarmPaper ? "#fbfaf7" : "#ffffff"
      surface = theme.usesWarmPaper ? "#f3f1eb" : "#f5f6f7"
      foreground = "#1f2321"
      secondary = "#575f5a"
      border = "rgba(31,35,33,0.16)"
      accent = "#29634d"
    }
    let fontStack =
      theme.usesSerifBody
      ? "'New York', 'Songti SC', Georgia, serif"
      : "-apple-system, BlinkMacSystemFont, 'PingFang SC', sans-serif"
    let lineHeight = String(
      format: "%.2f", 1.45 + (theme.lineSpacing / max(theme.fontSize, 12)) * 0.65)
    let fontSizePx = String(format: "%.1fpx", theme.fontSize)

    return """
      :root {
        --bg: \(background);
        --surface: \(surface);
        --fg: \(foreground);
        --muted: \(secondary);
        --border: \(border);
        --accent: \(accent);
      }
      * { box-sizing: border-box; }
      html, body {
        margin: 0;
        padding: 0;
        background: var(--bg);
        color: var(--fg);
        font-family: \(fontStack);
        font-size: \(fontSizePx);
        line-height: \(lineHeight);
        -webkit-font-smoothing: antialiased;
      }
      .preview-root {
        max-width: 980px;
        margin: 0 auto;
        padding: 14px 16px 48px;
        overflow-wrap: break-word;
      }
      .preview-article-title {
        font-size: 1.72em;
        line-height: 1.28;
        margin: 0 0 0.75em;
        letter-spacing: -0.015em;
      }
      .preview-empty-hint { color: var(--muted); font-style: italic; }
      .preview-block { margin: 0 0 1em; }
      h1, h2, h3, h4, h5, h6 { line-height: 1.32; margin: 1.15em 0 0.45em; }
      h1 { font-size: 1.5em; }
      h2 { font-size: 1.3em; border-bottom: 1px solid var(--border); padding-bottom: 0.22em; }
      h3 { font-size: 1.14em; }
      p, ul, ol, blockquote, pre { margin: 0 0 0.9em; }
      ul, ol { padding-left: 1.5em; }
      li.task-list-item { list-style: none; margin-left: -1.25em; }
      li.task-list-item input { margin-right: 0.45em; vertical-align: middle; }
      code {
        font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
        font-size: 0.88em;
        background: var(--surface);
        padding: 0.14em 0.36em;
        border-radius: 4px;
      }
      pre {
        background: var(--surface);
        border: 1px solid var(--border);
        border-radius: 8px;
        padding: 12px 14px;
        overflow-x: auto;
      }
      pre code { background: transparent; padding: 0; font-size: 0.86em; }
      blockquote {
        border-left: 3px solid var(--accent);
        padding: 2px 0 2px 14px;
        color: var(--muted);
      }
      hr { border: 0; border-top: 1px solid var(--border); margin: 1.4em 0; }
      a { color: var(--accent); text-decoration: underline; }
      img { max-width: 100%; height: auto; border-radius: 6px; display: block; margin: 8px 0; }
      .preview-table-wrap { overflow-x: auto; }
      table {
        width: 100%;
        border-collapse: collapse;
        font-variant-numeric: tabular-nums;
      }
      th, td {
        border: 1px solid var(--border);
        padding: 8px 10px;
        vertical-align: top;
      }
      th { background: var(--surface); font-weight: 600; }
      .preview-math-block {
        background: var(--surface);
        border: 1px solid var(--border);
        border-radius: 8px;
        padding: 12px 16px;
        overflow-x: auto;
        text-align: center;
      }
      .preview-mermaid-card, .preview-shortcode-card, .preview-callout {
        background: var(--surface);
        border: 1px solid var(--border);
        border-radius: 8px;
        padding: 12px 14px;
      }
      .preview-mermaid-canvas svg { max-width: 100%; height: auto; display: block; margin: 0 auto; }
      .preview-badge-row {
        display: flex;
        align-items: center;
        gap: 8px;
        font-size: 0.82em;
        font-weight: 600;
        color: var(--muted);
        margin-bottom: 6px;
      }
      .preview-badge {
        background: var(--bg);
        border: 1px solid var(--border);
        border-radius: 999px;
        padding: 1px 8px;
        color: var(--accent);
      }
      .preview-shortcode-note { font-size: 0.8em; color: var(--muted); margin-top: 6px; }
      .preview-callout-warning { border-left: 4px solid #d46b08; }
      .preview-callout-caution { border-left: 4px solid #cf1322; }
      .preview-callout-tip { border-left: 4px solid #389e0d; }
      .preview-callout-letter { border-left: 4px double #8c6d46; }
      .preview-callout-note, .preview-callout-important { border-left: 4px solid var(--accent); }
      .preview-code-card { border: 1px solid var(--border); border-radius: 8px; overflow: hidden; background: var(--surface); }
      .preview-code-card pre { margin: 0; border: 0; border-radius: 0; }
      .preview-code-header { display: flex; align-items: center; justify-content: space-between; padding: 5px 12px; border-bottom: 1px solid var(--border); font-size: 0.78em; color: var(--muted); font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }
      .preview-code-copy { appearance: none; border: 1px solid var(--border); background: var(--bg); color: var(--muted); border-radius: 5px; padding: 2px 8px; font-size: 0.95em; cursor: pointer; }
      .preview-code-copy:hover { color: var(--fg); border-color: var(--accent); }
      .tok-kw { color: \(theme.isDark ? "#f083cc" : "#a6178f"); font-weight: 500; }
      .tok-ty { color: \(theme.isDark ? "#6bcce8" : "#0b698f"); }
      .tok-str { color: \(theme.isDark ? "#f9a380" : "#bd261e"); }
      .tok-num { color: \(theme.isDark ? "#c7adfa" : "#5233ad"); }
      .tok-com { color: \(theme.isDark ? "#7fb385" : "#3d7a45"); font-style: italic; }
      .tok-attr { color: \(theme.isDark ? "#f0c26b" : "#85520a"); }
      .math-fraction { display: inline-flex; flex-direction: column; vertical-align: middle; text-align: center; padding: 0 2px; }
      .math-numerator { border-bottom: 1px solid currentColor; padding: 0 2px; font-size: 0.85em; }
      .math-denominator { padding: 0 2px; font-size: 0.85em; }
      @media (prefers-contrast: more) {
        :root {
          --bg: \(theme.isDark ? "#121314" : "#ffffff");
          --surface: \(theme.isDark ? "#1c1e1f" : "#f2f4f5");
          --fg: \(theme.isDark ? "#f6f7f6" : "#111312");
          --muted: \(theme.isDark ? "#d7ddd9" : "#343936");
          --border: \(theme.isDark ? "rgba(255,255,255,0.34)" : "rgba(17,19,18,0.32)");
          --accent: \(theme.isDark ? "#9be0c4" : "#1d4d3a");
        }
      }
      @media (prefers-reduced-motion: reduce) {
        *, *::before, *::after { transition-duration: 0.001ms !important; animation-duration: 0.001ms !important; scroll-behavior: auto !important; }
      }
      """
  }
}

extension MarkdownSplitPreviewDocumentService {
  struct IndexedLine {
    let number: Int
    let text: String
    let utf16Range: NSRange
  }

  struct FenceOpening {
    let marker: Character
    let length: Int
    let info: String
  }

  enum TableAlignment: String {
    case unspecified
    case left
    case center
    case right
  }

  struct TableBlock {
    let headers: [String]
    let alignments: [TableAlignment]
    let rows: [[String]]
    let nextIndex: Int
  }

  struct CalloutBlock {
    let kind: String
    let title: String
    let bodyMarkdown: String
    let nextIndex: Int
  }

  struct RenderState {
    let resolveAttachmentDataURL: ((String) -> String?)?
    var mermaidItems: [MarkdownSplitPreviewMermaidItem] = []
    var mathItems: [MarkdownSplitPreviewMathItem] = []
    var anchorLines: [Int] = []

    mutating func renderMermaid(source: String, sourceLine: Int) -> String {
      let id = "repopress-mermaid-\(mermaidItems.count)"
      mermaidItems.append(
        MarkdownSplitPreviewMermaidItem(id: id, source: source, sourceLine: sourceLine)
      )
      let badge = MarkupEscaping.html("Mermaid")
      let escaped = MarkupEscaping.html(source)
      return """
        <section class="preview-block preview-mermaid-card" data-source-line="\(sourceLine)">
          <div class="preview-badge-row"><span class="preview-badge">\(badge)</span></div>
          <div class="preview-mermaid-canvas" id="\(id)"><pre class="preview-mermaid-fallback"><code>\(escaped)</code></pre></div>
        </section>\n
        """
    }

    mutating func renderDisplayMath(source: String, sourceLine: Int) -> String {
      let id = "repopress-math-\(mathItems.count)"
      mathItems.append(
        MarkdownSplitPreviewMathItem(id: id, source: source, displayMode: true)
      )
      let fallback = LocalKaTeXPreviewService.render(source, displayMode: true)
      return """
        <section class="preview-block preview-math-block" data-source-line="\(sourceLine)" id="\(id)">\(fallback)</section>\n
        """
    }

    mutating func renderTable(_ table: TableBlock, sourceLine: Int) -> String {
      var html =
        "<section class=\"preview-block preview-table-wrap\" data-source-line=\"\(sourceLine)\"><table><thead><tr>"
      for (colIndex, header) in table.headers.enumerated() {
        let align = colIndex < table.alignments.count ? table.alignments[colIndex] : .unspecified
        let style = align == .unspecified ? "" : " style=\"text-align:\(align.rawValue)\""
        html += "<th\(style)>\(renderInlineMarkdown(header))</th>"
      }
      html += "</tr></thead><tbody>"
      for row in table.rows {
        html += "<tr>"
        for colIndex in 0..<table.headers.count {
          let cell = colIndex < row.count ? row[colIndex] : ""
          let align = colIndex < table.alignments.count ? table.alignments[colIndex] : .unspecified
          let style = align == .unspecified ? "" : " style=\"text-align:\(align.rawValue)\""
          html += "<td\(style)>\(renderInlineMarkdown(cell))</td>"
        }
        html += "</tr>"
      }
      html += "</tbody></table></section>\n"
      return html
    }

    mutating func renderCallout(_ callout: CalloutBlock, sourceLine: Int) -> String {
      let tone: String
      switch callout.kind {
      case "WARNING": tone = "warning"
      case "CAUTION", "DANGER": tone = "caution"
      case "TIP", "SUCCESS": tone = "tip"
      case "LETTER": tone = "letter"
      default: tone = "note"
      }
      let body = renderStandardInnerHTML(callout.bodyMarkdown)
      return """
        <aside class="preview-block preview-callout preview-callout-\(tone)" data-source-line="\(sourceLine)">
          <div class="preview-badge-row"><span class="preview-badge">\(MarkupEscaping.html(callout.kind))</span><span>\(MarkupEscaping.html(callout.title))</span></div>
          \(body)
        </aside>\n
        """
    }

    mutating func renderStandardMarkdown(_ chunk: String, sourceLine: Int) -> String {
      let inner = renderStandardInnerHTML(chunk)
      return
        "<section class=\"preview-block\" data-source-line=\"\(sourceLine)\">\n\(inner)</section>\n"
    }

    mutating func renderInlineMarkdown(_ markdown: String) -> String {
      let rendered = renderStandardInnerHTML(markdown)
      if rendered.hasPrefix("<p>"), rendered.hasSuffix("</p>\n") {
        return String(rendered.dropFirst(3).dropLast(5))
      }
      if rendered.hasPrefix("<p>"), rendered.hasSuffix("</p>") {
        return String(rendered.dropFirst(3).dropLast(4))
      }
      return rendered
    }

    private mutating func renderStandardInnerHTML(_ markdown: String) -> String {
      let withTaskMarkers = replaceTaskListPrefixes(in: markdown)
      let mathPrepared = prepareInlineAndBlockMath(in: withTaskMarkers)
      let embeddedPrepared = MarkdownEmbeddedHTMLService.prepare(markdown: mathPrepared.markdown)
      var rendered = MarkdownHTMLRenderingService.renderBody(embeddedPrepared.markdown)
      rendered = MarkdownEmbeddedHTMLService.restore(
        renderedHTML: rendered,
        replacements: embeddedPrepared.replacements
      )
      rendered = LocalKaTeXPreviewService.restoreInlineTokens(
        in: rendered, replacements: mathPrepared.replacements
      )
      rendered = restoreTaskListMarkers(in: rendered)
      guard let resolveAttachmentDataURL else { return rendered }
      return rewriteLocalAttachmentSources(in: rendered, resolve: resolveAttachmentDataURL)
    }

    private mutating func prepareInlineAndBlockMath(
      in markdown: String
    ) -> (markdown: String, replacements: [(token: String, html: String, source: String)]) {
      let prep = LocalKaTeXPreviewService.prepare(markdown: markdown)
      guard !prep.replacements.isEmpty else { return (markdown, []) }
      let rawPrep = extractMathSources(in: markdown)
      var result: [(token: String, html: String, source: String)] = []
      for (idx, replacement) in prep.replacements.enumerated() {
        let id = "repopress-math-\(mathItems.count)"
        let formulaSource = idx < rawPrep.count ? rawPrep[idx].source : replacement.source
        if idx < rawPrep.count {
          mathItems.append(
            MarkdownSplitPreviewMathItem(
              id: id,
              source: rawPrep[idx].source,
              displayMode: replacement.isBlock
            )
          )
        }
        let tag = replacement.isBlock ? "div" : "span"
        let cls = replacement.isBlock ? "preview-math-block" : "preview-math-inline"
        let wrapped = "<\(tag) class=\"\(cls)\" id=\"\(id)\">\(replacement.html)</\(tag)>"
        result.append((replacement.token, wrapped, formulaSource))
      }
      return (prep.markdown, result)
    }
  }
}
