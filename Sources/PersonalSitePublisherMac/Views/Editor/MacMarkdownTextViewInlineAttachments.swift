import AppKit
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingMarkdownCore
import UniformTypeIdentifiers

extension MacMarkdownTextView.Coordinator {
  /// Invalidates attachment caches; the next viewport repaint restores source attributes.
  func invalidateInlineAttachmentCaches() {
    inlineAttachmentImagePreparation.reset()
    for task in inlineAttachmentImageTasks.values { task.cancel() }
    inlineAttachmentImageTasks.removeAll()
    inlineAttachmentReferenceLookupCache = nil
  }

  func clearInlineAttachmentDrawings(
    in textView: NSTextView? = nil,
    preservingGeometry: Bool = false
  ) {
    let targetTextView = textView ?? self.textView
    let paintedDescriptors = Array(inlineAttachmentDrawingDescriptors.values)
    let paintedRanges = inlineAttachmentPaintedRanges
    for task in inlineAttachmentImageTasks.values {
      task.cancel()
    }
    inlineAttachmentImageTasks.removeAll()
    inlineAttachmentDrawingDescriptors.removeAll()
    inlineAttachmentPaintedRanges.removeAll()

    if let droppableTextView = targetTextView as? DroppableMarkdownTextView {
      droppableTextView.markdownInlineAttachmentDrawings = [:]
    }
    guard let targetTextView else {
      inlineAttachmentGeometryReservations.removeAll()
      return
    }
    let documentLength = (targetTextView.string as NSString).length
    var restoredRanges = Set<NSRange>()
    let descriptorRanges = Set(paintedDescriptors.map(\.documentRange))
    for descriptor in paintedDescriptors
    where descriptor.documentRange.location != NSNotFound
      && descriptor.documentRange.location >= 0
      && descriptor.documentRange.location < documentLength
    {
      guard
        inlineAttachmentDrawingMatchesCurrentReservation(
          descriptor,
          in: targetTextView
        )
      else {
        if !preservingGeometry {
          // A full cleanup cannot leave a stale card's transparent rendering
          // attributes behind. Do not replay its old snapshot or paragraph
          // style onto a range that may now contain different source text.
          restoreInlineAttachmentRendering(
            in: NSIntersectionRange(
              descriptor.documentRange,
              NSRange(location: 0, length: documentLength)
            ),
            textView: targetTextView,
            restoringGeometry: false
          )
        }
        continue
      }
      restoreInlineAttachmentRendering(
        in: descriptor.documentRange,
        textView: targetTextView,
        renderingAttributesSnapshots: descriptor.renderingAttributesSnapshots,
        originalParagraphStyle: descriptor.originalParagraphStyle,
        restoringGeometry:
          !preservingGeometry
          && inlineAttachmentGeometryReservations[descriptor.key] == nil
      )
      restoredRanges.insert(descriptor.documentRange)
    }

    // Keep the cleanup path defensive for a partially installed drawing. A
    // descriptor is normally present for every painted range, but restoring a
    // remaining range is safer than leaving the source permanently hidden.
    for range in paintedRanges
    where !restoredRanges.contains(range)
      && !descriptorRanges.contains(range)
      && range.location != NSNotFound
      && range.location >= 0
      && range.location < documentLength
    {
      restoreInlineAttachmentRendering(
        in: NSIntersectionRange(range, NSRange(location: 0, length: documentLength)),
        textView: targetTextView,
        restoringGeometry: !preservingGeometry
      )
    }
    guard !preservingGeometry else { return }
    for reservation in inlineAttachmentGeometryReservations.values {
      restoreInlineAttachmentGeometry(reservation, in: targetTextView)
    }
    inlineAttachmentGeometryReservations.removeAll()
  }

  func applyInlineAttachmentDrawings(
    in textView: NSTextView,
    applicationRange: NSRange,
    preservingExisting: Bool = false
  ) {
    guard let droppableTextView = textView as? DroppableMarkdownTextView else { return }
    self.textView = textView
    if !preservingExisting {
      clearInlineAttachmentDrawings(in: textView, preservingGeometry: true)
    }
    let document = textView.string as NSString
    guard bodyUTF16Offset >= 0, bodyUTF16Offset <= document.length else { return }
    let plan = cachedInlineAttachmentPlan(in: document)
    let visibleItems = visibleInlineAttachmentItems(in: plan, applicationRange: applicationRange)
    // Include complete source spans of cards crossing either viewport edge.
    let layoutRange = visibleItems.reduce(applicationRange) {
      NSUnionRange(
        $0, NSRange(location: bodyUTF16Offset + $1.range.location, length: $1.range.length))
    }
    let rangeResolver = MarkdownTextKit2RangeAdapter.rangeResolver(
      for: layoutRange, in: textView)
    guard let rangeResolver else { return }
    reconcileInlineAttachmentGeometryReservations(
      in: document,
      plan: plan,
      textView: textView
    )
    let selection = textView.selectedRange()
    restoreSelectedInlineAttachmentGeometry(
      for: selection,
      in: document,
      plan: plan,
      textView: textView
    )
    let attachmentByReference = attachmentReferenceLookup()
    var desiredCandidates: [String: MarkdownInlineAttachmentDrawingCandidate] = [:]
    var desiredKeys = Set<String>()
    var captions: [String: String] = [:]
    var liveBlockCount = 0
    for item in visibleItems {
      let documentRange = NSRange(
        location: bodyUTF16Offset + item.range.location,
        length: item.range.length
      )
      let touchesSelection: Bool
      if case .liveBlock(let block) = item.kind, block.kind == .table || block.kind == .mermaid,
        selection.length == 0
      {
        touchesSelection = NSLocationInRange(selection.location, documentRange)
      } else {
        touchesSelection = Self.selection(selection, touches: documentRange)
      }
      guard NSIntersectionRange(documentRange, applicationRange).length > 0,
        !touchesSelection,
        !intersectsFoldedSection(documentRange)
      else { continue }

      let key = inlineAttachmentDrawingKey(for: documentRange)
      switch item.kind {
      case .liveBlock(let block):
        guard liveBlockCount < 8, !textView.hasMarkedText() else { continue }
        liveBlockCount += 1
        let width = min(
          1200, max(0, textView.bounds.width - 2 * (textView.textContainerInset.width + 6)))
        let dark = textView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fontSize = syntaxHighlightPalette.baseFont.pointSize
        guard
          let image = liveBlockPreviews.image(
            for: block, width: width, fontSize: fontSize, dark: dark,
            onReady: { [weak self, weak textView] in
              guard let self, let textView, self.liveBlockPreviews.isEnabled else { return }
              self.repaintVisibleSyntaxViewport(in: textView, reason: .appearance)
            })
        else { continue }
        let sourceText = document.substring(with: documentRange)
        let height = image.size.height + 8
        desiredKeys.insert(key)
        desiredCandidates[key] = MarkdownInlineAttachmentDrawingCandidate(
          content: .liveBlock(block, width: Int(width), fontSize: Int(fontSize), dark: dark),
          sourceURL: nil, documentRange: documentRange, layout: .block,
          preferredWidth: width, preferredHeight: height,
          minimumLineHeight: MarkdownInlineAttachmentDrawingLayout.formulaMinimumLineHeight(
            presentationHeight: height, sourceText: sourceText,
            laidOutSourceLineCount: inlineAttachmentSourceLineCount(
              for: documentRange, using: rangeResolver)),
          renderedImage: image)
      case .image(let reference, let altText):
        let attachment = Self.referenceVariants(reference).compactMap {
          attachmentByReference[$0]
        }.first
        let sourcePath = attachment?.sourceFilePath?.nilIfEmpty
        let sourceURL = sourcePath.flatMap(resolvedInlineAttachmentImageURL)
        guard
          let attachment,
          let sourceURL
        else { continue }
        let sourceLine = document.substring(with: documentRange)
        let height = MarkdownInlineImageLayout.height(
          column: textView.bounds.width - 2 * (textView.textContainerInset.width + 6),
          html: sourceLine.hasPrefix("<"))
        captions[key] =
          attachment.caption.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let accessibilityText =
          altText.nilIfEmpty
          ?? attachment.altText.nilIfEmpty
          ?? attachment.originalFilename
        desiredKeys.insert(key)
        desiredCandidates[key] =
          MarkdownInlineAttachmentDrawingCandidate(
            content: .image(path: sourceURL.path, accessibilityText: accessibilityText),
            sourceURL: sourceURL,
            documentRange: documentRange,
            layout: .block,
            preferredWidth: nil,
            preferredHeight: height,
            minimumLineHeight: MarkdownInlineAttachmentDrawingLayout.formulaMinimumLineHeight(
              presentationHeight: height + 8,
              sourceText: sourceLine,
              laidOutSourceLineCount: inlineAttachmentSourceLineCount(
                for: documentRange, using: rangeResolver))
          )
      case .formula(let source, let displayMode):
        let fontSize =
          displayMode == .inline
          ? syntaxHighlightPalette.baseFont.pointSize
          : max(19, syntaxHighlightPalette.baseFont.pointSize)
        let containerWidth = textView.textContainer?.containerSize.width ?? 0
        let viewWidth = textView.bounds.width > 0 ? textView.bounds.width : containerWidth
        let availableWidth = max(1, viewWidth - 2 * (textView.textContainerInset.width + 6))
        let presentationSize = MarkdownInlineFormulaPresentation.size(
          for: source,
          displayMode: displayMode,
          fontSize: fontSize,
          availableWidth: availableWidth
        )
        let isInline = displayMode == .inline
        let sourceText = document.substring(with: documentRange)
        let minimumLineHeight =
          isInline
          ? presentationSize.height + 2
          : MarkdownInlineAttachmentDrawingLayout.formulaMinimumLineHeight(
            presentationHeight: presentationSize.height,
            sourceText: sourceText,
            laidOutSourceLineCount: inlineAttachmentSourceLineCount(
              for: documentRange, using: rangeResolver)
          )
        let inlineWidth =
          isInline
          ? ceil(
            MarkdownInlineFormulaPresentation.attributedString(
              for: source, fontSize: fontSize
            ).size().width
          ) + MarkdownInlineAttachmentPresentationStyle.formulaHorizontalInset * 2
          : nil
        desiredKeys.insert(key)
        desiredCandidates[key] =
          MarkdownInlineAttachmentDrawingCandidate(
            content: .formula(
              source: source,
              displayMode: displayMode,
              fontSize: fontSize
            ),
            sourceURL: nil,
            documentRange: documentRange,
            layout: isInline ? .inline : .block,
            preferredWidth: inlineWidth,
            preferredHeight: presentationSize.height,
            minimumLineHeight: minimumLineHeight
          )
      }
    }

    droppableTextView.visibleImageCaptions = captions
    let obsoleteKeys = inlineAttachmentDrawingDescriptors.keys.filter { key in
      guard let desired = desiredCandidates[key],
        let current = inlineAttachmentDrawingDescriptors[key]
      else { return !desiredKeys.contains(key) }
      return current.content != desired.content || current.documentRange != desired.documentRange
        || current.minimumLineHeight != desired.minimumLineHeight
    }
    let storage = textView.textStorage
    storage?.beginEditing()
    for key in obsoleteKeys {
      let currentRange =
        inlineAttachmentDrawingDescriptors[key]?.documentRange
        ?? NSRange(location: NSNotFound, length: 0)
      // A selected card is deliberately shown as editable Markdown.  Its
      // geometry must be restored immediately, unlike a card merely leaving
      // the viewport.
      let isLeavingViewport = NSIntersectionRange(currentRange, applicationRange).length == 0
      let preservesGeometry =
        isLeavingViewport
        && inlineAttachmentGeometryIsCurrent(
          forKey: key,
          in: document,
          plan: plan
        )
      removeInlineAttachmentDrawing(
        forKey: key,
        in: textView,
        preservingGeometry: preservesGeometry
      )
    }

    var didMutateDrawings = !obsoleteKeys.isEmpty
    var newlyInstalledKeys: Set<String> = []
    for (key, candidate) in desiredCandidates {
      if let current = inlineAttachmentDrawingDescriptors[key],
        current.content == candidate.content,
        current.documentRange == candidate.documentRange
      {
        // Keep the loaded image and task identity; all visible frames are
        // remeasured together once paragraph styles have settled below.
        applyInlineAttachmentDrawingRendering(current, in: textView)
        if let url = candidate.sourceURL, inlineAttachmentImageTasks[key] == nil,
          inlineAttachmentImagePreparation.needsRefresh(url.path)
        {
          loadInlineAttachmentImage(from: url, content: candidate.content, key: key, in: textView)
        }
        continue
      }
      if installInlineAttachmentDrawing(
        candidate: candidate,
        key: key,
        in: textView,
        rangeResolver: rangeResolver
      ) {
        newlyInstalledKeys.insert(key)
      }
    }
    storage?.endEditing()
    // A newly expanded card can shift every following card. Measure only
    // after all visible paragraph styles are installed, independent of the
    // dictionary iteration order used above.
    rangeResolver.manager.ensureLayout(for: rangeResolver.baseTextRange)
    for (key, candidate) in desiredCandidates {
      guard let current = inlineAttachmentDrawingDescriptors[key] else { continue }
      let frame = inlineAttachmentDrawingFrame(
        for: candidate, in: textView, rangeResolver: rangeResolver)
      let isNewlyInstalled = newlyInstalledKeys.contains(key)
      guard let frame else {
        if isNewlyInstalled {
          inlineAttachmentDrawingDescriptors.removeValue(forKey: key)
          inlineAttachmentGeometryReservations.removeValue(forKey: key)
          restoreInlineAttachmentRendering(
            in: current.documentRange,
            textView: textView,
            renderingAttributesSnapshots: current.renderingAttributesSnapshots,
            originalParagraphStyle: current.originalParagraphStyle
          )
        }
        continue
      }
      if isNewlyInstalled || frame != current.frame {
        inlineAttachmentDrawingDescriptors[key] = current.withFrame(frame)
        didMutateDrawings = true
      }
      if isNewlyInstalled, let sourceURL = candidate.sourceURL {
        loadInlineAttachmentImage(
          from: sourceURL, content: candidate.content, key: key, in: textView)
      }
    }
    inlineAttachmentPaintedRanges = inlineAttachmentDrawingDescriptors.values
      .map(\.documentRange)
      .sorted { $0.location < $1.location }
    droppableTextView.markdownInlineAttachmentDrawings = inlineAttachmentDrawingDescriptors
    // The syntax pass paints list markers before this deferred attachment
    // pass. Expanded cards can move the following lists, so refresh only the
    // already-visible markers against the settled paragraph geometry.
    if !droppableTextView.markdownBlockMarkerDrawings.isEmpty {
      applyBlockMarkerDrawings(
        droppableTextView.markdownBlockMarkerDrawings.map(\.marker),
        in: textView,
        rangeResolver: rangeResolver
      )
    }
    if didMutateDrawings {
      (textView.enclosingScrollView as? MarkdownEditorScrollView)?.invalidateDocumentHeight()
    }
  }

  private func installInlineAttachmentDrawing(
    candidate: MarkdownInlineAttachmentDrawingCandidate,
    key: String,
    in textView: NSTextView,
    rangeResolver: MarkdownTextKit2RangeAdapter.RangeResolver
  ) -> Bool {
    // Resolve once before changing rendering attributes so an unsafe inline
    // source span remains visible. The final frame is measured once after
    // all visible attachment line-heights take part in TextKit layout.
    guard
      inlineAttachmentDrawingFrame(
        for: candidate,
        in: textView,
        rangeResolver: rangeResolver
      ) != nil
    else {
      return false
    }

    let renderingAttributesSnapshots = captureRenderingAttributes(
      for: candidate.documentRange,
      in: textView,
      rangeResolver: rangeResolver
    )
    let originalParagraphStyle =
      textView.textStorage?.attribute(
        .paragraphStyle,
        at: candidate.documentRange.location,
        effectiveRange: nil
      ) as? NSParagraphStyle
    let sourceText = (textView.string as NSString).substring(
      with: candidate.documentRange
    )
    reserveInlineAttachmentGeometry(
      key: key,
      candidate: candidate,
      originalParagraphStyle: originalParagraphStyle,
      in: textView
    )
    let provisionalDrawing = MarkdownInlineAttachmentDrawing(
      key: key,
      content: candidate.content,
      documentRange: candidate.documentRange,
      sourceText: sourceText,
      frame: .zero,
      renderingAttributesSnapshots: renderingAttributesSnapshots,
      originalParagraphStyle: originalParagraphStyle,
      minimumLineHeight: candidate.minimumLineHeight,
      image: candidate.renderedImage,
      isImageLoading: candidate.sourceURL != nil
    )
    applyInlineAttachmentDrawingRendering(provisionalDrawing, in: textView)
    inlineAttachmentDrawingDescriptors[key] = provisionalDrawing
    return true
  }

  private func applyInlineAttachmentDrawingRendering(
    _ drawing: MarkdownInlineAttachmentDrawing,
    in textView: NSTextView
  ) {
    MarkdownTextKit2RangeAdapter.addRenderingAttributes(
      [
        .foregroundColor: NSColor.clear,
        .underlineColor: NSColor.clear,
      ],
      for: drawing.documentRange,
      in: textView
    )
    let paragraphStyle =
      (syntaxHighlightPalette.defaultAttributes[.paragraphStyle] as? NSParagraphStyle)?
      .mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
    paragraphStyle.minimumLineHeight = drawing.minimumLineHeight
    guard let storage = textView.textStorage else { return }
    var needsParagraphUpdate = false
    storage.enumerateAttribute(.paragraphStyle, in: drawing.documentRange) { value, _, stop in
      if (value as? NSParagraphStyle)?.isEqual(paragraphStyle) != true {
        needsParagraphUpdate = true
        stop.pointee = true
      }
    }
    if needsParagraphUpdate {
      storage.addAttribute(.paragraphStyle, value: paragraphStyle, range: drawing.documentRange)
    }
  }

  private func inlineAttachmentDrawingFrame(
    for candidate: MarkdownInlineAttachmentDrawingCandidate,
    in textView: NSTextView,
    rangeResolver: MarkdownTextKit2RangeAdapter.RangeResolver
  ) -> NSRect? {
    guard
      let sourceRect = MarkdownTextKit2RangeAdapter.rect(
        for: candidate.documentRange,
        using: rangeResolver,
        in: textView,
        ensuringLayout: false
      )
    else { return nil }
    let horizontalInset = textView.textContainerInset.width + 6
    let containerSize = textView.textContainer?.containerSize ?? .zero
    // Unit tests and the initial TextKit construction can have a zero-sized
    // view frame while the text container already has its real width. Use the
    // container as a geometry fallback without weakening the production
    // bounds clamp.
    let viewBounds = NSRect(
      x: textView.bounds.minX,
      y: textView.bounds.minY,
      width: textView.bounds.width > 0 ? textView.bounds.width : containerSize.width,
      height: textView.bounds.height > 0 ? textView.bounds.height : containerSize.height
    )
    let frame = MarkdownInlineAttachmentDrawingLayout.frame(
      sourceRect: sourceRect,
      textViewBounds: viewBounds,
      horizontalInset: horizontalInset,
      mode: candidate.layout,
      preferredWidth: candidate.preferredWidth,
      preferredHeight: candidate.preferredHeight
    )
    guard let frame, case .image = candidate.content,
      let source = MarkdownImageSource.parse(
        (textView.string as NSString).substring(with: candidate.documentRange))
    else { return frame }
    return MarkdownInlineImageLayout.frame(for: source, in: frame)
  }

  private func captureRenderingAttributes(
    for range: NSRange,
    in textView: NSTextView,
    rangeResolver: MarkdownTextKit2RangeAdapter.RangeResolver
  ) -> [MarkdownInlineAttachmentDrawing.RenderingAttributesSnapshot] {
    guard let manager = textView.textLayoutManager,
      let textRange = rangeResolver.textRange(for: range)
    else {
      return []
    }

    let renderingKeys: Set<NSAttributedString.Key> = [
      .foregroundColor,
      .underlineColor,
    ]
    var snapshots: [MarkdownInlineAttachmentDrawing.RenderingAttributesSnapshot] = []
    manager.enumerateRenderingAttributes(from: textRange.location, reverse: false) {
      _, attributes, renderingRange in
      guard
        let fullRenderingRange = MarkdownTextKit2RangeAdapter.range(
          for: renderingRange,
          in: textView
        )
      else {
        return true
      }
      let intersection = NSIntersectionRange(fullRenderingRange, range)
      guard intersection.length > 0 else {
        return NSMaxRange(fullRenderingRange) <= range.location
      }
      let selectedAttributes = attributes.filter { renderingKeys.contains($0.key) }
      if !selectedAttributes.isEmpty {
        snapshots.append(
          MarkdownInlineAttachmentDrawing.RenderingAttributesSnapshot(
            range: intersection,
            attributes: selectedAttributes
          )
        )
      }
      return NSMaxRange(fullRenderingRange) < NSMaxRange(range)
    }
    return snapshots
  }

  func inlineAttachmentImageMatches(reference: String, path: String) -> Bool {
    let lookup = attachmentReferenceLookup()
    let attachment = Self.referenceVariants(reference).lazy.compactMap { lookup[$0] }.first
    return attachment?.sourceFilePath.flatMap(resolvedInlineAttachmentImageURL)?.path == path
  }

  private func attachmentReferenceLookup() -> [String: DraftAttachment] {
    if let inlineAttachmentReferenceLookupCache {
      return inlineAttachmentReferenceLookupCache
    }
    var result: [String: DraftAttachment] = [:]
    for attachment in attachments {
      for reference in [attachment.relativePublishPath, attachment.repositoryPath]
        .flatMap(Self.referenceVariants)
      where result[reference] == nil {
        result[reference] = attachment
      }
    }
    inlineAttachmentReferenceLookupCache = result
    return result
  }

  private func resolvedInlineAttachmentImageURL(for path: String) -> URL? {
    // Explicit file kind avoids URL's directory inference. Standardization,
    // symlink resolution, metadata, and decoding belong to the cache actor.
    let url = URL(fileURLWithPath: path, isDirectory: false)
    return inlineAttachmentImagePreparation.canAttempt(url.path) ? url : nil
  }
}
