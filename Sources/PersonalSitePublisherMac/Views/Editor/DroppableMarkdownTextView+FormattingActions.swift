import AppKit
import PublishingMarkdownCore

extension DroppableMarkdownTextView {
  @objc(formatMarkdownTable:)
  func formatMarkdownTable(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .format)
  }

  @objc(insertMarkdownTableRowAbove:)
  func insertMarkdownTableRowAbove(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .insertRowAbove)
  }

  @objc(insertMarkdownTableRowBelow:)
  func insertMarkdownTableRowBelow(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .insertRowBelow)
  }

  @objc(deleteMarkdownTableRow:)
  func deleteMarkdownTableRow(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .deleteRow)
  }

  @objc(moveMarkdownTableRowUp:)
  func moveMarkdownTableRowUp(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .moveRowUp)
  }

  @objc(moveMarkdownTableRowDown:)
  func moveMarkdownTableRowDown(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .moveRowDown)
  }

  @objc(insertMarkdownTableColumnBefore:)
  func insertMarkdownTableColumnBefore(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .insertColumnBefore)
  }

  @objc(insertMarkdownTableColumnAfter:)
  func insertMarkdownTableColumnAfter(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .insertColumnAfter)
  }

  @objc(deleteMarkdownTableColumn:)
  func deleteMarkdownTableColumn(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .deleteColumn)
  }

  @objc(moveMarkdownTableColumnLeft:)
  func moveMarkdownTableColumnLeft(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .moveColumnLeft)
  }

  @objc(moveMarkdownTableColumnRight:)
  func moveMarkdownTableColumnRight(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .moveColumnRight)
  }

  @objc(alignMarkdownTableColumnNone:)
  func alignMarkdownTableColumnNone(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .alignColumn(.none))
  }

  @objc(alignMarkdownTableColumnLeft:)
  func alignMarkdownTableColumnLeft(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .alignColumn(.left))
  }

  @objc(alignMarkdownTableColumnCenter:)
  func alignMarkdownTableColumnCenter(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .alignColumn(.center))
  }

  @objc(alignMarkdownTableColumnRight:)
  func alignMarkdownTableColumnRight(_ sender: Any?) {
    _ = markdownTableEditingHandler?(self, .alignColumn(.right))
  }

  func buildMarkdownTableSubmenu(context: MarkdownTableEditingContext) -> NSMenu {
    let tableMenu = NSMenu(title: String(localized: "Markdown 表格"))
    tableMenu.autoenablesItems = false
    tableMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "格式化表格"),
        action: #selector(formatMarkdownTable(_:))
      ))

    let alignmentMenu = NSMenu(title: String(localized: "列对齐"))
    alignmentMenu.autoenablesItems = false
    alignmentMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "默认对齐"),
        action: #selector(alignMarkdownTableColumnNone(_:)),
        isChecked: context.columnAlignment == .none
      ))
    alignmentMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "左对齐"),
        action: #selector(alignMarkdownTableColumnLeft(_:)),
        isChecked: context.columnAlignment == .left
      ))
    alignmentMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "居中对齐"),
        action: #selector(alignMarkdownTableColumnCenter(_:)),
        isChecked: context.columnAlignment == .center
      ))
    alignmentMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "右对齐"),
        action: #selector(alignMarkdownTableColumnRight(_:)),
        isChecked: context.columnAlignment == .right
      ))
    let alignmentItem = NSMenuItem(
      title: String(localized: "列对齐"),
      action: nil,
      keyEquivalent: ""
    )
    alignmentItem.submenu = alignmentMenu
    tableMenu.addItem(alignmentItem)

    tableMenu.addItem(.separator())
    tableMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "在上方插入行"),
        action: #selector(insertMarkdownTableRowAbove(_:))
      ))
    tableMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "在下方插入行"),
        action: #selector(insertMarkdownTableRowBelow(_:))
      ))
    tableMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "上移当前行"),
        action: #selector(moveMarkdownTableRowUp(_:)),
        isEnabled: context.canMoveRowUp
      ))
    tableMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "下移当前行"),
        action: #selector(moveMarkdownTableRowDown(_:)),
        isEnabled: context.canMoveRowDown
      ))
    tableMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "删除当前行"),
        action: #selector(deleteMarkdownTableRow(_:)),
        isEnabled: context.canDeleteRow
      ))

    tableMenu.addItem(.separator())
    tableMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "在左侧插入列"),
        action: #selector(insertMarkdownTableColumnBefore(_:))
      ))
    tableMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "在右侧插入列"),
        action: #selector(insertMarkdownTableColumnAfter(_:))
      ))
    tableMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "左移当前列"),
        action: #selector(moveMarkdownTableColumnLeft(_:)),
        isEnabled: context.canMoveColumnLeft
      ))
    tableMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "右移当前列"),
        action: #selector(moveMarkdownTableColumnRight(_:)),
        isEnabled: context.canMoveColumnRight
      ))
    tableMenu.addItem(
      makeTableMenuItem(
        title: String(localized: "删除当前列"),
        action: #selector(deleteMarkdownTableColumn(_:)),
        isEnabled: context.canDeleteColumn
      ))
    return tableMenu
  }

  private func makeTableMenuItem(
    title: String,
    action: Selector,
    isEnabled: Bool = true,
    isChecked: Bool = false
  ) -> NSMenuItem {
    let item = NSMenuItem(
      title: title,
      action: action,
      keyEquivalent: ""
    )
    item.target = self
    item.isEnabled = isEnabled
    item.state = isChecked ? .on : .off
    return item
  }

  @objc(applyMarkdownBold:)
  func applyMarkdownBold(_ sender: Any?) {
    _ = markdownFormattingHandler?(self, .bold)
  }

  @objc(applyMarkdownItalic:)
  func applyMarkdownItalic(_ sender: Any?) {
    _ = markdownFormattingHandler?(self, .italic)
  }

  @objc(applyMarkdownLink:)
  func applyMarkdownLink(_ sender: Any?) {
    _ = markdownFormattingHandler?(self, .link)
  }

  @objc(applyMarkdownHeading1:)
  func applyMarkdownHeading1(_ sender: Any?) {
    _ = markdownFormattingHandler?(self, .heading(level: 1))
  }

  @objc(applyMarkdownHeading2:)
  func applyMarkdownHeading2(_ sender: Any?) {
    _ = markdownFormattingHandler?(self, .heading(level: 2))
  }

  @objc(applyMarkdownHeading3:)
  func applyMarkdownHeading3(_ sender: Any?) {
    _ = markdownFormattingHandler?(self, .heading(level: 3))
  }

  @objc(applyMarkdownHeading4:)
  func applyMarkdownHeading4(_ sender: Any?) {
    _ = markdownFormattingHandler?(self, .heading(level: 4))
  }

  @objc(applyMarkdownHeading5:)
  func applyMarkdownHeading5(_ sender: Any?) {
    _ = markdownFormattingHandler?(self, .heading(level: 5))
  }

  @objc(applyMarkdownHeading6:)
  func applyMarkdownHeading6(_ sender: Any?) {
    _ = markdownFormattingHandler?(self, .heading(level: 6))
  }

  @objc(moveMarkdownLineUp:)
  func moveMarkdownLineUp(_ sender: Any?) {
    _ = markdownLineEditingHandler?(self, .moveUp)
  }

  @objc(moveMarkdownLineDown:)
  func moveMarkdownLineDown(_ sender: Any?) {
    _ = markdownLineEditingHandler?(self, .moveDown)
  }

  @objc(duplicateMarkdownLineAbove:)
  func duplicateMarkdownLineAbove(_ sender: Any?) {
    _ = markdownLineEditingHandler?(self, .duplicateAbove)
  }

  @objc(duplicateMarkdownLineBelow:)
  func duplicateMarkdownLineBelow(_ sender: Any?) {
    _ = markdownLineEditingHandler?(self, .duplicateBelow)
  }

  @objc(toggleMarkdownTaskCompletion:)
  func toggleMarkdownTaskCompletion(_ sender: Any?) {
    _ = markdownLineEditingHandler?(self, .toggleTaskCompletion)
  }

  @objc(deleteMarkdownLine:)
  func deleteMarkdownLine(_ sender: Any?) {
    _ = markdownLineEditingHandler?(self, .deleteLine)
  }

  @objc(toggleMarkdownLineComment:)
  func toggleMarkdownLineComment(_ sender: Any?) {
    _ = markdownLineEditingHandler?(self, .toggleComment)
  }

  func drawMarkdownInlineAttachments(in dirtyRect: NSRect) {
    for drawing in markdownInlineAttachmentDrawings.values
    where drawing.frame.intersects(dirtyRect) {
      NSGraphicsContext.saveGraphicsState()
      let displayMode: MarkdownFormulaDisplayMode? = {
        guard case .formula(_, let mode, _) = drawing.content else { return nil }
        return mode
      }()
      let cornerRadius = MarkdownInlineAttachmentPresentationStyle.cornerRadius(for: displayMode)
      let cardPath = NSBezierPath(
        roundedRect: drawing.frame,
        xRadius: cornerRadius,
        yRadius: cornerRadius
      )
      if case .image = drawing.content, let image = drawing.image {
        let caption = visibleImageCaptions[drawing.key]
        let region = drawing.frame.insetBy(dx: 1, dy: 4)
        var bounds = region
        if caption != nil { bounds.size.height -= 23 }
        if let rect = MarkdownInlineImageLayout.fittedRect(image: image.size, in: bounds) {
          NSGraphicsContext.saveGraphicsState()
          NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).addClip()
          image.draw(
            in: rect, from: .zero, operation: .sourceOver,
            fraction: inlineImageReveal.opacity(for: drawing),
            respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
          NSGraphicsContext.restoreGraphicsState()
          if let caption {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingTail
            let label = NSRect(x: region.minX, y: rect.maxY + 5, width: region.width, height: 18)
            (caption as NSString).draw(
              in: label,
              withAttributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
              ])
          }
        }
        NSGraphicsContext.restoreGraphicsState()
        continue
      }
      MarkdownInlineAttachmentPresentationStyle.backgroundColor.setFill()
      cardPath.fill()

      switch drawing.content {
      case .image, .liveBlock:
        let inset = MarkdownInlineAttachmentPresentationStyle.imageInset
        let contentRect = drawing.frame.insetBy(dx: inset, dy: inset)
        if let image = drawing.image, image.size.width > 0, image.size.height > 0 {
          let scale = min(
            contentRect.width / image.size.width,
            contentRect.height / image.size.height
          )
          let size = NSSize(
            width: image.size.width * scale,
            height: image.size.height * scale
          )
          let imageRect = NSRect(
            x: contentRect.midX - size.width / 2,
            y: contentRect.midY - size.height / 2,
            width: size.width,
            height: size.height
          )
          image.draw(
            in: imageRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high]
          )
        } else if let placeholder = NSImage(
          systemSymbolName: "photo",
          accessibilityDescription: nil
        )?.withSymbolConfiguration(
          NSImage.SymbolConfiguration(pointSize: 28, weight: .regular)
        ) {
          let placeholderRect = NSRect(
            x: contentRect.midX - placeholder.size.width / 2,
            y: contentRect.midY - placeholder.size.height / 2,
            width: placeholder.size.width,
            height: placeholder.size.height
          )
          placeholder.draw(in: placeholderRect)
        }
      case .formula(let source, _, let fontSize):
        let contentRect = drawing.frame.insetBy(
          dx: MarkdownInlineAttachmentPresentationStyle.formulaHorizontalInset,
          dy: MarkdownInlineAttachmentPresentationStyle.formulaVerticalInset
        )
        let formula = MarkdownInlineFormulaPresentation.attributedString(
          for: source, fontSize: fontSize)
        let height = ceil(
          formula.boundingRect(
            with: NSSize(width: contentRect.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
          ).height)
        let padding = max(0, (contentRect.height - height) * 0.5)
        formula.draw(
          with: contentRect.insetBy(dx: 0, dy: padding),
          options: [
            .usesLineFragmentOrigin,
            .usesFontLeading,
          ]
        )
      }
      NSGraphicsContext.restoreGraphicsState()
    }
  }
}
