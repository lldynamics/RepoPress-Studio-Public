import Foundation
import PublishingCoreSupport

/// Only the preceding revision of the same preview is eligible for reuse.
/// Keep source positions separate from identity: inserting lines above a block
/// must not invalidate its compiled HTML, math slots or diagram.
package struct MarkdownSplitPreviewSnapshot: Sendable {
  fileprivate enum Kind: Hashable, Sendable {
    case title, empty, shortcode, mermaid, displayMath, table, callout, markdown
    case code(language: String, copy: String, copied: String)
  }

  fileprivate struct Key: Hashable, Sendable {
    let kind: Kind
    // Compare the original bytes even for canonically equivalent Unicode.
    let source: Data
  }

  package struct Block: Sendable {
    package fileprivate(set) var id: Int
    package fileprivate(set) var sourceLine: Int
    package fileprivate(set) var mermaidItems: [MarkdownSplitPreviewMermaidItem]
    package let mathItems: [MarkdownSplitPreviewMathItem]
    fileprivate let key: Key
    fileprivate let compiledLine: Int
    fileprivate var imageTemplate: MarkdownSplitPreviewDocumentService.LocalImageTemplate?
    fileprivate var markup: String

    /// Only materialized for a new DOM node or a full-document consumer.
    package var html: String {
      guard compiledLine != sourceLine,
        let anchor = markup.range(of: "data-source-line=\"\(compiledLine)\"")
      else { return markup }
      return markup.replacingCharacters(in: anchor, with: "data-source-line=\"\(sourceLine)\"")
    }
  }

  package fileprivate(set) var blocks: [Block] = []
  package fileprivate(set) var firstNewID = 1
  fileprivate var nextID = 1
  fileprivate var nextMath = 0
  fileprivate var nextMermaid = 0

  /// Keep the existing document API without concatenating all HTML for every
  /// incremental WebKit update.
  package var document: MarkdownSplitPreviewDocument {
    var document = MarkdownSplitPreviewDocument(
      titleHTML: "", bodyHTML: "", mermaidItems: [], mathItems: [], anchorLines: [])
    for block in blocks {
      if block.key.kind == .title {
        document.titleHTML = block.html
        continue
      }
      document.bodyHTML += block.html
      if block.key.kind != .empty || !document.titleHTML.isEmpty {
        document.anchorLines.append(block.sourceLine)
      }
      document.mathItems.append(contentsOf: block.mathItems)
      document.mermaidItems.append(contentsOf: block.mermaidItems)
    }
    return document
  }
}

extension MarkdownSplitPreviewDocumentService {
  private struct BlockBuilder {
    typealias Snapshot = MarkdownSplitPreviewSnapshot
    let resolve: ((String) -> String?)?
    var snapshot = Snapshot()
    private var available: [Snapshot.Key: [Snapshot.Block]] = [:]

    init(previous: Snapshot?, resolve: ((String) -> String?)?) {
      self.resolve = resolve
      guard let previous else { return }
      snapshot.firstNewID = previous.nextID
      snapshot.nextID = previous.nextID
      snapshot.nextMath = previous.nextMath
      snapshot.nextMermaid = previous.nextMermaid
      snapshot.blocks.reserveCapacity(previous.blocks.count)
      // One-to-one matching in document order, including identical paragraphs.
      for block in previous.blocks.reversed() {
        available[block.key, default: []].append(block)
      }
    }

    mutating func append(
      _ kind: Snapshot.Kind, source: String, line: Int, render: (inout RenderState) -> String
    ) {
      let key = Snapshot.Key(kind: kind, source: Data(source.utf8))
      if var block = available[key]?.popLast() {
        block.sourceLine = line
        for index in block.mermaidItems.indices {
          block.mermaidItems[index].sourceLine = line
        }
        // Always visit images in source order, including cache hits. The
        // resolver owns file-version validation and the per-render byte budget.
        if let updated = block.imageTemplate?.updatedMarkup(resolve: resolve) {
          block.markup = updated
          block.id = snapshot.nextID
          snapshot.nextID += 1
        }
        snapshot.blocks.append(block)
        return
      }

      var state = RenderState(mermaidOffset: snapshot.nextMermaid, mathOffset: snapshot.nextMath)
      let template = render(&state)
      var images = LocalImageTemplate(template)
      let markup = images?.updatedMarkup(resolve: resolve) ?? template
      let block = Snapshot.Block(
        id: snapshot.nextID, sourceLine: line, mermaidItems: state.mermaidItems,
        mathItems: state.mathItems, key: key, compiledLine: line,
        imageTemplate: images, markup: markup)
      snapshot.nextID += 1
      snapshot.nextMath += state.mathItems.count
      snapshot.nextMermaid += state.mermaidItems.count
      snapshot.blocks.append(block)
    }
  }

  package static func renderSnapshot(
    title: String, markdown: String, resolveAttachmentDataURL: ((String) -> String?)?,
    copyCodeLabel: String, copiedCodeLabel: String,
    previous: MarkdownSplitPreviewSnapshot? = nil, isCancelled: () -> Bool = { false }
  ) -> MarkdownSplitPreviewSnapshot {
    var builder = BlockBuilder(previous: previous, resolve: resolveAttachmentDataURL)
    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedTitle.isEmpty {
      builder.append(.title, source: trimmedTitle, line: 1) { _ in
        "<h1 class=\"preview-article-title\" data-source-line=\"1\">\(MarkupEscaping.html(trimmedTitle))</h1>\n"
      }
    }
    guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      let hint = CoreL10n.text("开始输入正文后，右侧会实时渲染排版预览。")
      builder.append(.empty, source: hint, line: 1) { _ in
        "<p class=\"preview-empty-hint\" data-source-line=\"1\">\(MarkupEscaping.html(hint))</p>"
      }
      return builder.snapshot
    }

    // Re-scan boundaries: an open fence, a table divider or a shortcode edit
    // can change the meaning of later lines without changing their text.
    let lines = splitLines(markdown)
    let shortcodes = wholeLineShortcodesByStartLine(in: markdown, lines: lines)
    let shortcodeStarts = Set(shortcodes.keys)
    var index = 0
    while index < lines.count && !isCancelled() {
      let line = lines[index]
      let number = line.number
      if line.text.trimmingCharacters(in: .whitespaces).isEmpty {
        index += 1
      } else if let shortcode = shortcodes[number], shortcode.endIndex < lines.count {
        let occurrence = shortcode.occurrence
        builder.append(.shortcode, source: occurrence.source, line: number) { _ in
          renderShortcode(occurrence, sourceLine: number)
        }
        index = shortcode.endIndex + 1
      } else if let fence = parseFenceOpening(line.text) {
        var cursor = index + 1
        while cursor < lines.count && !isClosingFence(lines[cursor].text, opening: fence) {
          cursor += 1
        }
        let inner = lines[(index + 1)..<cursor].map(\.text).joined(separator: "\n")
        if fence.info.lowercased() == "mermaid" {
          builder.append(.mermaid, source: inner, line: number) {
            $0.renderMermaid(source: inner, sourceLine: number)
          }
        } else {
          builder.append(
            .code(language: fence.info, copy: copyCodeLabel, copied: copiedCodeLabel),
            source: inner, line: number
          ) { _ in
            renderCodeFence(
              source: inner, language: fence.info, sourceLine: number,
              copyLabel: copyCodeLabel, copiedLabel: copiedCodeLabel)
          }
        }
        index = min(cursor + 1, lines.count)
      } else if let math = parseDisplayMathBlock(lines: lines, startIndex: index) {
        builder.append(.displayMath, source: math.formula, line: number) {
          $0.renderDisplayMath(source: math.formula, sourceLine: number)
        }
        index = math.nextIndex
      } else if let table = parseTableBlock(lines: lines, startIndex: index) {
        let raw = lines[index..<table.nextIndex].map(\.text).joined(separator: "\n")
        builder.append(.table, source: raw, line: number) {
          $0.renderTable(table, sourceLine: number)
        }
        index = table.nextIndex
      } else if let callout = parseCalloutBlock(lines: lines, startIndex: index) {
        let raw = lines[index..<callout.nextIndex].map(\.text).joined(separator: "\n")
        builder.append(.callout, source: raw, line: number) {
          $0.renderCallout(callout, sourceLine: number)
        }
        index = callout.nextIndex
      } else {
        let chunk = consumeStandardMarkdownChunk(
          lines: lines, startIndex: index, shortcodeStartLines: shortcodeStarts)
        builder.append(.markdown, source: chunk.markdown, line: number) {
          $0.renderStandardMarkdown(chunk.markdown, sourceLine: number)
        }
        index = chunk.nextIndex
      }
    }
    return builder.snapshot
  }
}
