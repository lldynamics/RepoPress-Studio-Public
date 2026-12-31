import AppKit
import PublishingMarkdownCore

/// Track attachment source ranges and reserved paragraph geometry through document edits.
extension MacMarkdownTextView.Coordinator {
  func cachedInlineAttachmentPlan(in document: NSString) -> MarkdownInlineAttachmentPlan {
    if inlineAttachmentPlanDocumentRevision == syntaxDocumentRevision,
      inlineAttachmentPlanBodyUTF16Offset == bodyUTF16Offset,
      let inlineAttachmentPlan
    {
      return inlineAttachmentPlan
    }
    // NSTextView edits arrive before SwiftUI republishes the draft body. Plan
    // from the live TextKit document so an attachment does not miss the edit
    // that introduced it while keeping Front Matter out of attachment parsing.
    let currentBodyMarkdown = document.substring(from: bodyUTF16Offset)
    liveBlockPreviews.cancelPending()
    var plan = MarkdownInlineAttachmentPlanService.plan(in: currentBodyMarkdown)
    if liveBlockPreviews.isEnabled {
      let blocks = MarkdownLiveBlockPlanService.blocks(in: currentBodyMarkdown)
      plan.items.removeAll { item in
        blocks.contains { NSIntersectionRange($0.range, item.range).length > 0 }
      }
      plan.items.append(contentsOf: blocks.map { .init(range: $0.range, kind: .liveBlock($0)) })
      plan.items.sort { $0.range.location < $1.range.location }
    }
    inlineAttachmentPlanComputationCount += 1
    inlineAttachmentPlan = plan
    inlineAttachmentPlanDocumentRevision = syntaxDocumentRevision
    inlineAttachmentPlanBodyUTF16Offset = bodyUTF16Offset
    return plan
  }

  func incrementallyUpdateInlineAttachmentPlan(
    previousBodyMarkdown: String,
    currentBodyMarkdown: String,
    documentEdit: MarkdownTextEdit,
    previousBodyUTF16Offset: Int,
    previousRevision: UInt64
  ) {
    guard bodyUTF16Offset == previousBodyUTF16Offset,
      documentEdit.replacedRange.location >= previousBodyUTF16Offset
    else {
      conservativelyClearInlineAttachmentGeometryReservations(after: documentEdit)
      return
    }

    // Geometry range relocation does not depend on the attachment planner
    // accepting the edit. Structural attachment edits intentionally make that
    // planner fall back, but unrelated cards must still move or be restored.
    relocateInlineAttachmentGeometryReservations(
      previousBodyMarkdown: previousBodyMarkdown,
      currentBodyMarkdown: currentBodyMarkdown,
      documentEdit: documentEdit,
      previousBodyUTF16Offset: previousBodyUTF16Offset
    )

    guard inlineAttachmentPlanDocumentRevision == previousRevision,
      inlineAttachmentPlanBodyUTF16Offset == previousBodyUTF16Offset,
      let inlineAttachmentPlan
    else { return }

    let bodyReplacedRange = NSRange(
      location: documentEdit.replacedRange.location - previousBodyUTF16Offset,
      length: documentEdit.replacedRange.length
    )
    guard
      let updatedPlan = MarkdownInlineAttachmentPlanService.incrementallyUpdatedPlan(
        inlineAttachmentPlan,
        previousMarkdown: previousBodyMarkdown,
        currentMarkdown: currentBodyMarkdown,
        replacedRange: bodyReplacedRange,
        allowStructuralLineUpdates: !liveBlockPreviews.isEnabled
      )
    else {
      return
    }
    self.inlineAttachmentPlan = updatedPlan
    inlineAttachmentPlanDocumentRevision = syntaxDocumentRevision
    inlineAttachmentPlanBodyUTF16Offset = bodyUTF16Offset
    inlineAttachmentPlanIncrementalUpdateCount += 1
  }

  func inlineAttachmentDrawingKey(for range: NSRange) -> String {
    "attachment:\(range.location)"
  }

  func visibleInlineAttachmentItems(
    in plan: MarkdownInlineAttachmentPlan,
    applicationRange: NSRange
  ) -> ArraySlice<MarkdownInlineAttachmentItem> {
    let documentStart = max(applicationRange.location, bodyUTF16Offset)
    let documentEnd = max(documentStart, NSMaxRange(applicationRange))
    let bodyRange = NSRange(
      location: documentStart - bodyUTF16Offset,
      length: documentEnd - documentStart
    )
    var lowerBound = 0
    var upperBound = plan.items.count
    while lowerBound < upperBound {
      let midpoint = lowerBound + ((upperBound - lowerBound) / 2)
      if NSMaxRange(plan.items[midpoint].range) <= bodyRange.location {
        lowerBound = midpoint + 1
      } else {
        upperBound = midpoint
      }
    }
    var end = lowerBound
    let bodyEnd = NSMaxRange(bodyRange)
    while end < plan.items.count, plan.items[end].range.location < bodyEnd {
      end += 1
    }
    return plan.items[lowerBound..<end]
  }

  func removeInlineAttachmentDrawing(
    forKey key: String,
    in textView: NSTextView,
    preservingGeometry: Bool = false
  ) {
    inlineAttachmentImageTasks[key]?.cancel()
    inlineAttachmentImageTasks[key] = nil
    guard let descriptor = inlineAttachmentDrawingDescriptors.removeValue(forKey: key) else {
      return
    }
    if inlineAttachmentDrawingMatchesCurrentReservation(descriptor, in: textView) {
      restoreInlineAttachmentRendering(
        in: descriptor.documentRange,
        textView: textView,
        renderingAttributesSnapshots: descriptor.renderingAttributesSnapshots,
        originalParagraphStyle: descriptor.originalParagraphStyle,
        restoringGeometry:
          !preservingGeometry && inlineAttachmentGeometryReservations[key] == nil
      )
      if !preservingGeometry,
        let reservation = inlineAttachmentGeometryReservations.removeValue(forKey: key)
      {
        restoreInlineAttachmentGeometry(reservation, in: textView)
      }
    }
    inlineAttachmentPaintedRanges.removeAll { $0 == descriptor.documentRange }
    if let droppableTextView = textView as? DroppableMarkdownTextView {
      droppableTextView.markdownInlineAttachmentDrawings = inlineAttachmentDrawingDescriptors
    }
  }

  func restoreInlineAttachmentRendering(
    in range: NSRange,
    textView: NSTextView,
    renderingAttributesSnapshots: [MarkdownInlineAttachmentDrawing.RenderingAttributesSnapshot] =
      [],
    originalParagraphStyle: NSParagraphStyle? = nil,
    restoringGeometry: Bool = true
  ) {
    let documentLength = (textView.string as NSString).length
    guard range.location != NSNotFound, NSMaxRange(range) <= documentLength else { return }
    MarkdownTextKit2RangeAdapter.removeRenderingAttributes(
      [.foregroundColor, .underlineColor],
      for: range,
      in: textView
    )

    if renderingAttributesSnapshots.isEmpty {
      MarkdownTextKit2RangeAdapter.addRenderingAttributes(
        syntaxHighlightPalette.defaultAttributes,
        for: range,
        in: textView
      )
    } else if let manager = textView.textLayoutManager {
      for snapshot in renderingAttributesSnapshots {
        guard
          let textRange = MarkdownTextKit2RangeAdapter.textRange(
            for: snapshot.range,
            in: textView
          )
        else {
          continue
        }
        manager.setRenderingAttributes(snapshot.attributes, for: textRange)
      }
    }

    guard restoringGeometry else { return }
    if let originalParagraphStyle {
      textView.textStorage?.addAttribute(
        .paragraphStyle,
        value: originalParagraphStyle,
        range: range
      )
    } else if let paragraphStyle = syntaxHighlightPalette.defaultAttributes[.paragraphStyle] {
      textView.textStorage?.addAttribute(.paragraphStyle, value: paragraphStyle, range: range)
    }
  }

  func reserveInlineAttachmentGeometry(
    key: String,
    candidate: MarkdownInlineAttachmentDrawingCandidate,
    originalParagraphStyle: NSParagraphStyle?,
    in textView: NSTextView
  ) {
    let document = textView.string as NSString
    guard candidate.documentRange.location != NSNotFound,
      NSMaxRange(candidate.documentRange) <= document.length
    else { return }
    let sourceText = document.substring(with: candidate.documentRange)
    if let existing = inlineAttachmentGeometryReservations[key],
      existing.documentRange == candidate.documentRange,
      existing.content == candidate.content,
      existing.sourceText == sourceText,
      existing.minimumLineHeight == candidate.minimumLineHeight
    {
      return
    }
    if let existing = inlineAttachmentGeometryReservations.removeValue(forKey: key) {
      restoreInlineAttachmentGeometry(existing, in: textView)
    }
    inlineAttachmentGeometryReservations[key] = MarkdownInlineAttachmentGeometryReservation(
      content: candidate.content,
      documentRange: candidate.documentRange,
      sourceText: sourceText,
      originalParagraphStyle: originalParagraphStyle,
      minimumLineHeight: candidate.minimumLineHeight
    )
  }

  func restoreInlineAttachmentGeometry(
    _ reservation: MarkdownInlineAttachmentGeometryReservation,
    in textView: NSTextView
  ) {
    let document = textView.string as NSString
    guard reservation.documentRange.location != NSNotFound,
      NSMaxRange(reservation.documentRange) <= document.length,
      document.substring(with: reservation.documentRange) == reservation.sourceText
    else { return }
    if let originalParagraphStyle = reservation.originalParagraphStyle {
      textView.textStorage?.addAttribute(
        .paragraphStyle,
        value: originalParagraphStyle,
        range: reservation.documentRange
      )
    } else if let paragraphStyle = syntaxHighlightPalette.defaultAttributes[.paragraphStyle] {
      textView.textStorage?.addAttribute(
        .paragraphStyle,
        value: paragraphStyle,
        range: reservation.documentRange
      )
    }
  }

  func inlineAttachmentGeometryIsCurrent(
    forKey key: String,
    in document: NSString,
    plan: MarkdownInlineAttachmentPlan
  ) -> Bool {
    guard let reservation = inlineAttachmentGeometryReservations[key],
      reservation.documentRange.location != NSNotFound,
      NSMaxRange(reservation.documentRange) <= document.length,
      document.substring(with: reservation.documentRange) == reservation.sourceText
    else { return false }
    let bodyRange = NSRange(
      location: reservation.documentRange.location - bodyUTF16Offset,
      length: reservation.documentRange.length
    )
    guard bodyRange.location >= 0,
      let item = plan.item(matching: bodyRange)
    else { return false }
    switch (reservation.content, item.kind) {
    case (.liveBlock(let rendered, _, _, _), .liveBlock(let planned)):
      return rendered.source == planned.source && rendered.kind == planned.kind
    case (.formula(let source, let displayMode, _), .formula(let itemSource, let itemDisplayMode)):
      return source == itemSource && displayMode == itemDisplayMode
    case (.image(let path, _), .image(let reference, _)):
      return inlineAttachmentImageMatches(reference: reference, path: path)
    default:
      return false
    }
  }

  func reconcileInlineAttachmentGeometryReservations(
    in document: NSString,
    plan: MarkdownInlineAttachmentPlan,
    textView: NSTextView
  ) {
    let storage = textView.textStorage
    storage?.beginEditing()
    defer { storage?.endEditing() }
    for key in Array(inlineAttachmentGeometryReservations.keys) {
      guard !inlineAttachmentGeometryIsCurrent(forKey: key, in: document, plan: plan),
        let reservation = inlineAttachmentGeometryReservations[key]
      else { continue }
      if inlineAttachmentDrawingDescriptors[key] != nil {
        removeInlineAttachmentDrawing(forKey: key, in: textView)
        continue
      }
      inlineAttachmentGeometryReservations.removeValue(forKey: key)
      if reservationSourceMatchesDocument(reservation, document: document) {
        restoreInlineAttachmentGeometry(reservation, in: textView)
      } else {
        resetInlineAttachmentGeometry(at: reservation.documentRange, in: textView)
      }
    }
  }

  private func relocateInlineAttachmentGeometryReservations(
    previousBodyMarkdown: String,
    currentBodyMarkdown: String,
    documentEdit: MarkdownTextEdit,
    previousBodyUTF16Offset: Int
  ) {
    guard bodyUTF16Offset == previousBodyUTF16Offset else {
      conservativelyClearInlineAttachmentGeometryReservations(after: documentEdit)
      return
    }
    let previousLength = previousBodyMarkdown.utf16.count + previousBodyUTF16Offset
    let currentLength = currentBodyMarkdown.utf16.count + bodyUTF16Offset
    guard (documentEdit.previousText as NSString).length == previousLength else {
      conservativelyClearInlineAttachmentGeometryReservations(after: documentEdit)
      return
    }
    let currentBody = currentBodyMarkdown as NSString
    var relocated: [String: MarkdownInlineAttachmentGeometryReservation] = [:]
    var needsEditedParagraphReset = false
    var resetRanges: [NSRange] = []
    for reservation in inlineAttachmentGeometryReservations.values {
      let transformedRange = MarkdownSyntaxPaintedRangeTransform.range(
        reservation.documentRange,
        previousLength: previousLength,
        currentLength: currentLength,
        replacedRange: documentEdit.replacedRange
      )
      guard !editRange(documentEdit.replacedRange, touches: reservation.documentRange),
        let transformedRange,
        transformedRange.location >= bodyUTF16Offset
      else {
        needsEditedParagraphReset = true
        if let transformedRange {
          resetRanges.append(transformedRange)
        }
        continue
      }
      let bodyRange = NSRange(
        location: transformedRange.location - bodyUTF16Offset,
        length: transformedRange.length
      )
      guard NSMaxRange(bodyRange) <= currentBody.length,
        currentBody.substring(with: bodyRange) == reservation.sourceText
      else {
        needsEditedParagraphReset = true
        resetRanges.append(transformedRange)
        continue
      }
      let key = inlineAttachmentDrawingKey(for: transformedRange)
      guard relocated[key] == nil else {
        needsEditedParagraphReset = true
        resetRanges.append(transformedRange)
        continue
      }
      relocated[key] = MarkdownInlineAttachmentGeometryReservation(
        content: reservation.content,
        documentRange: transformedRange,
        sourceText: reservation.sourceText,
        originalParagraphStyle: reservation.originalParagraphStyle,
        minimumLineHeight: reservation.minimumLineHeight
      )
    }
    inlineAttachmentGeometryReservations = relocated
    if let textView {
      for range in resetRanges {
        resetInlineAttachmentGeometry(in: range, in: textView)
      }
    }
    if needsEditedParagraphReset {
      resetInlineAttachmentGeometryAroundEdit(documentEdit, in: textView)
    }
  }

  private func resetInlineAttachmentGeometryAroundEdit(
    _ edit: MarkdownTextEdit,
    in textView: NSTextView?
  ) {
    guard let textView,
      let storage = textView.textStorage,
      (textView.string as NSString).length > 0
    else { return }
    let document = textView.string as NSString
    let location = min(max(edit.replacedRange.location, 0), max(document.length - 1, 0))
    let paragraphRange = document.paragraphRange(for: NSRange(location: location, length: 0))
    guard let paragraphStyle = syntaxHighlightPalette.defaultAttributes[.paragraphStyle] else {
      return
    }
    storage.addAttribute(.paragraphStyle, value: paragraphStyle, range: paragraphRange)
  }

  private func resetInlineAttachmentGeometry(at range: NSRange, in textView: NSTextView) {
    let document = textView.string as NSString
    guard range.location != NSNotFound,
      range.location >= 0,
      range.location < document.length
    else { return }
    resetInlineAttachmentGeometry(
      in: NSRange(location: range.location, length: min(1, document.length - range.location)),
      in: textView
    )
  }

  private func resetInlineAttachmentGeometry(in range: NSRange, in textView: NSTextView) {
    let document = textView.string as NSString
    guard range.location != NSNotFound,
      range.location >= 0,
      range.location < document.length
    else { return }
    let boundedRange = NSIntersectionRange(
      range,
      NSRange(location: 0, length: document.length)
    )
    guard boundedRange.length > 0 else { return }
    let paragraphRange = document.paragraphRange(for: boundedRange)
    guard let paragraphStyle = syntaxHighlightPalette.defaultAttributes[.paragraphStyle] else {
      return
    }
    textView.textStorage?.addAttribute(
      .paragraphStyle, value: paragraphStyle, range: paragraphRange)
  }

  private func reservationSourceMatchesDocument(
    _ reservation: MarkdownInlineAttachmentGeometryReservation,
    document: NSString
  ) -> Bool {
    reservation.documentRange.location != NSNotFound
      && NSMaxRange(reservation.documentRange) <= document.length
      && document.substring(with: reservation.documentRange) == reservation.sourceText
  }

  func inlineAttachmentDrawingMatchesCurrentReservation(
    _ drawing: MarkdownInlineAttachmentDrawing,
    in textView: NSTextView
  ) -> Bool {
    let document = textView.string as NSString
    guard drawing.documentRange.location != NSNotFound,
      NSMaxRange(drawing.documentRange) <= document.length,
      document.substring(with: drawing.documentRange) == drawing.sourceText
    else { return false }
    guard let reservation = inlineAttachmentGeometryReservations[drawing.key] else {
      // A partially installed drawing may have lost its reservation while an
      // image task was being cancelled. Its own source check still makes the
      // defensive source restoration safe.
      return true
    }
    return reservation.content == drawing.content
      && reservation.documentRange == drawing.documentRange
      && reservationSourceMatchesDocument(reservation, document: document)
  }

  func restoreSelectedInlineAttachmentGeometry(
    for selection: NSRange,
    in document: NSString,
    plan: MarkdownInlineAttachmentPlan,
    textView: NSTextView
  ) {
    for key in Array(inlineAttachmentGeometryReservations.keys) {
      guard let reservation = inlineAttachmentGeometryReservations[key],
        inlineAttachmentDrawingDescriptors[key] == nil,
        Self.selection(selection, touches: reservation.documentRange),
        inlineAttachmentGeometryIsCurrent(forKey: key, in: document, plan: plan)
      else {
        continue
      }
      inlineAttachmentGeometryReservations.removeValue(forKey: key)
      restoreInlineAttachmentGeometry(reservation, in: textView)
    }
  }

  private func conservativelyClearInlineAttachmentGeometryReservations(after edit: MarkdownTextEdit)
  {
    guard !inlineAttachmentGeometryReservations.isEmpty else { return }
    if let textView {
      let document = textView.string as NSString
      for reservation in inlineAttachmentGeometryReservations.values {
        if reservationSourceMatchesDocument(reservation, document: document) {
          restoreInlineAttachmentGeometry(reservation, in: textView)
        } else {
          // We cannot safely reattach the old style to a transformed range,
          // but leaving its 64/180pt paragraph behind is worse. Reset the
          // current paragraph conservatively; the syntax pass reapplies any
          // non-attachment styling immediately afterwards.
          resetInlineAttachmentGeometry(at: reservation.documentRange, in: textView)
        }
      }
    }
    resetInlineAttachmentGeometryAroundEdit(edit, in: textView)
    inlineAttachmentGeometryReservations.removeAll()
  }

  private func editRange(_ editRange: NSRange, touches range: NSRange) -> Bool {
    if editRange.length == 0 {
      return editRange.location >= range.location && editRange.location <= NSMaxRange(range)
    }
    return NSIntersectionRange(editRange, range).length > 0
  }

  static func selection(_ selection: NSRange, touches range: NSRange) -> Bool {
    guard selection.location != NSNotFound else { return false }
    if selection.length == 0 {
      return selection.location >= range.location && selection.location <= NSMaxRange(range)
    }
    return NSIntersectionRange(selection, range).length > 0
  }
}
