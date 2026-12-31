import AppKit

final class MarkdownEditorScrollView: NSScrollView {
  /// Paint-only geometry depends on both the column width and the centering inset.
  var onTextColumnReflow: (() -> Void)?
  private var textColumnRepaintScheduled = false
  var onColumnGeometryChange: ((MarkdownEditorColumnGeometry) -> Void)? {
    didSet {
      // A representable may now belong to a different document even when its
      // dimensions have not changed. Publish through its current callback.
      if let currentColumnGeometry { publishColumnGeometry(currentColumnGeometry, force: true) }
    }
  }
  private var currentColumnGeometry: MarkdownEditorColumnGeometry?
  private var deliveredColumnGeometry: MarkdownEditorColumnGeometry?
  private var columnGeometryNotificationScheduled = false

  var foldedFrontMatterBodyOffset = 0 {
    didSet {
      guard oldValue != foldedFrontMatterBodyOffset else { return }
      cachedFoldGeometry = nil
      invalidateDocumentHeight(immediately: true)
    }
  }
  private var cachedFoldGeometry: (prefix: String, width: CGFloat, height: CGFloat)?

  static func canMeasureFrontMatterFold(viewportSize: NSSize) -> Bool {
    viewportSize.width > 1 && viewportSize.height > 1
  }

  func invalidateFrontMatterFoldGeometry() {
    cachedFoldGeometry = nil
    needsLayout = true
  }
  private struct LiveResizeSession {
    let viewportAnchor: MarkdownEditorViewportAnchor?
    let text: String
    let viewportOriginY: CGFloat
    let selectedRange: NSRange?
  }

  private struct DeferredFrameReflow {
    let viewportAnchor: MarkdownEditorViewportAnchor?
    let text: String
    let targetWidth: CGFloat
    let viewportOriginY: CGFloat
  }

  private var previousViewportSize: NSSize?
  private var cachedLayoutWidth: CGFloat = 0
  private var cachedTextHeight: CGFloat?
  private let geometryObserver = MarkdownEditorDocumentGeometry.Observer()
  private var selectionToKeepVisible: NSRange?
  private var selectionRevealUsesCachedLayout = false
  private var heightInvalidationWorkItem: DispatchWorkItem?
  private var liveResizeSession: LiveResizeSession?
  private var pendingLiveResizeAnchor: MarkdownEditorViewportAnchor?
  private var deferredFrameReflow: DeferredFrameReflow?
  private var deferredFrameReflowWorkItem: DispatchWorkItem?
  private var deferredFrameReflowGeneration = 0
  private var isApplyingDeferredFrameReflow = false
  private var requiresImmediateReflow = false
  #if DEBUG || SCREENSHOT_CAPTURE_BUILD
    let performance = PerformanceInteraction()
  #endif
  var preferredBodyWidth = CGFloat(MarkdownEditorComfortConfiguration.defaultBodyWidth) {
    didSet {
      guard abs(oldValue - preferredBodyWidth) > 0.5 else { return }
      invalidateDocumentHeight(immediately: true)
    }
  }

  override var acceptsFirstResponder: Bool { false }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    NotificationCenter.default.removeObserver(
      self, name: NSScrollView.willStartLiveScrollNotification, object: self)
    NotificationCenter.default.removeObserver(
      self, name: NSWindow.didResignKeyNotification, object: nil)
    cancelPendingSelectionReveal()
    if let window {
      NotificationCenter.default.addObserver(
        self, selector: #selector(cancelSelectionRevealForUserInteraction(_:)),
        name: NSScrollView.willStartLiveScrollNotification, object: self
      )
      NotificationCenter.default.addObserver(
        self, selector: #selector(cancelSelectionRevealForUserInteraction(_:)),
        name: NSWindow.didResignKeyNotification, object: window
      )
    }
    #if DEBUG || SCREENSHOT_CAPTURE_BUILD
      if window == nil {
        stopPerformanceInteraction()
      } else {
        schedulePerformanceInteractionIfNeeded()
      }
    #endif
  }

  /// TextKit 2 invalidates both the visible prefix and final fragments when a
  /// container width changes. Holding the current container width through a
  /// window drag avoids doing that full reflow for every pointer update.
  override func viewWillStartLiveResize() {
    super.viewWillStartLiveResize()
    cancelPendingSelectionReveal()
    cancelDeferredFrameReflow()
    let textView = documentView as? NSTextView
    let text = textView?.string ?? ""
    liveResizeSession = LiveResizeSession(
      viewportAnchor: MarkdownEditorViewportAnchor.capture(in: self),
      text: text,
      viewportOriginY: contentView.bounds.minY,
      selectedRange: textView?.selectedRange()
    )
  }

  override func viewDidEndLiveResize() {
    // Keep the session active while AppKit performs its own end-of-resize
    // layout, then apply the final width exactly once below.
    super.viewDidEndLiveResize()
    guard let session = liveResizeSession else { return }
    liveResizeSession = nil
    let textView = documentView as? NSTextView
    let currentText = textView?.string ?? ""
    let viewportChanged = abs(contentView.bounds.minY - session.viewportOriginY) > 0.5
    let missingRange = NSRange(location: NSNotFound, length: 0)
    let selectionChanged = !NSEqualRanges(
      session.selectedRange ?? missingRange,
      textView?.selectedRange() ?? missingRange
    )
    // A live resize can still receive wheel/trackpad input and cursor moves.
    // Those are newer than the anchor captured at resize start, so preserve
    // the viewport currently chosen by the user rather than jumping back.
    pendingLiveResizeAnchor =
      session.text == currentText
      ? (viewportChanged || selectionChanged
        ? MarkdownEditorViewportAnchor.capture(in: self)
        : session.viewportAnchor)
      : nil
    requiresImmediateReflow = true
    cachedTextHeight = nil
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  func invalidateDocumentHeight(
    immediately: Bool = false,
    revealingSelection: Bool = false
  ) {
    selectionRevealUsesCachedLayout = false
    if revealingSelection {
      selectionToKeepVisible = (documentView as? NSTextView)?.selectedRange()
    }
    cancelDeferredFrameReflow()
    requiresImmediateReflow = true
    heightInvalidationWorkItem?.cancel()
    if immediately {
      cachedTextHeight = nil
      needsLayout = true
      return
    }
    let workItem = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.cachedTextHeight = nil
      self.needsLayout = true
    }
    heightInvalidationWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.075, execute: workItem)
  }

  /// Keeps the measured document height only for a selection that TextKit has
  /// already laid out in the current viewport. An offscreen or unknown caret
  /// still uses the full reflow path so its document geometry is exact before
  /// AppKit scrolls it into view.
  func requestSelectionReveal() {
    guard let textView = documentView as? NSTextView else { return }
    let selection = textView.selectedRange()
    guard
      cachedTextHeight != nil,
      let visibleSelection = MarkdownTextKit2RangeAdapter.visibleGeometryRange(
        for: selection,
        in: textView
      ),
      NSEqualRanges(visibleSelection, selection)
    else {
      invalidateDocumentHeight(immediately: true, revealingSelection: true)
      return
    }
    selectionToKeepVisible = selection
    selectionRevealUsesCachedLayout = true
    needsLayout = true
  }

  var cachedDocumentHeightForTesting: CGFloat? {
    cachedTextHeight
  }

  /// Coalesced to the next main-queue turn so the owner repaints against the
  /// settled layout instead of re-entering this layout pass.
  private func scheduleTextColumnRepaint() {
    guard onTextColumnReflow != nil, !textColumnRepaintScheduled else {
      return
    }
    textColumnRepaintScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.textColumnRepaintScheduled = false
      self.onTextColumnReflow?()
    }
  }

  private func publishColumnGeometry(
    _ geometry: MarkdownEditorColumnGeometry, force: Bool = false
  ) {
    currentColumnGeometry = geometry
    guard onColumnGeometryChange != nil,
      force || deliveredColumnGeometry != geometry,
      !columnGeometryNotificationScheduled
    else { return }
    columnGeometryNotificationScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.columnGeometryNotificationScheduled = false
      guard let geometry = self.currentColumnGeometry else { return }
      self.deliveredColumnGeometry = geometry
      self.onColumnGeometryChange?(geometry)
    }
  }

  func cancelPendingSelectionReveal() {
    selectionToKeepVisible = nil
    selectionRevealUsesCachedLayout = false
  }

  @objc private func cancelSelectionRevealForUserInteraction(_ notification: Notification) {
    cancelPendingSelectionReveal()
  }

  override func scrollWheel(with event: NSEvent) {
    // Legacy wheel events need not begin a live-scroll notification sequence.
    cancelPendingSelectionReveal()
    super.scrollWheel(with: event)
  }

  override func layout() {
    // AppKit may scroll before our frame reflow, and attachment painting can
    // invalidate height again later. Keep the active selection visible across
    // those passes until an explicit user scroll or focus change supersedes it.
    // Clip-origin changes alone also include AppKit's own caret reveal.
    let textViewForSelection = documentView as? NSTextView
    if window?.isKeyWindow != true || window?.firstResponder !== textViewForSelection
      || selectionToKeepVisible != textViewForSelection?.selectedRange()
    {
      cancelPendingSelectionReveal()
    }
    let nextBodyWidth = MarkdownEditorColumnGeometry.containerWidth(
      viewportWidth: contentSize.width, preferredBodyWidth: preferredBodyWidth)
    // Keep the current TextKit container while an input method owns marked
    // text. The ordinary text-commit invalidation applies the final width.
    let defersWidthChangeForLiveResize =
      liveResizeSession != nil || textViewForSelection?.hasMarkedText() == true
    let normalViewportAnchor =
      !defersWidthChangeForLiveResize
        && !isApplyingDeferredFrameReflow
        && pendingLiveResizeAnchor == nil
        && deferredFrameReflow == nil
        && cachedLayoutWidth > 0
        && abs(cachedLayoutWidth - nextBodyWidth) > 0.5
      ? MarkdownEditorViewportAnchor.capture(in: self) : nil
    super.layout()
    geometryObserver.observe(textViewForSelection?.textLayoutManager) { [weak self] in
      self?.cachedTextHeight = nil
      self?.cachedFoldGeometry = nil
      self?.needsLayout = true
    }
    guard let textView = documentView as? NSTextView else { return }
    guard contentSize.width > 1, contentSize.height > 1 else { return }

    let viewportSizeChanged = previousViewportSize != contentSize
    previousViewportSize = contentSize
    // Banners and toolbars can shrink the viewport while cached document
    // geometry remains valid. The caret still needs a reveal in that case.
    let shouldRevealSelection =
      selectionToKeepVisible != nil
      && (cachedTextHeight == nil || viewportSizeChanged || selectionRevealUsesCachedLayout)
    let contentHeight = contentSize.height
    let contentWidth = max(contentSize.width, 1)
    let layoutWidth = MarkdownEditorColumnGeometry.containerWidth(
      viewportWidth: contentWidth, preferredBodyWidth: preferredBodyWidth)
    let horizontalInset = MarkdownEditorColumnGeometry.horizontalInset
    let widthChanged = abs(cachedLayoutWidth - layoutWidth) > 0.5
    if let deferredFrameReflow,
      deferredFrameReflow.text != textView.string
    {
      cancelDeferredFrameReflow()
      requiresImmediateReflow = true
    }
    if deferredFrameReflow != nil && !widthChanged {
      cancelDeferredFrameReflow()
    }
    if !widthChanged && !defersWidthChangeForLiveResize {
      requiresImmediateReflow = false
    }
    let finalLiveResizeAnchor = pendingLiveResizeAnchor
    if !defersWidthChangeForLiveResize {
      pendingLiveResizeAnchor = nil
    }
    let shouldDeferFrameReflow =
      widthChanged
      && !defersWidthChangeForLiveResize
      && !isApplyingDeferredFrameReflow
      && !requiresImmediateReflow
      && cachedLayoutWidth > 0
    if shouldDeferFrameReflow {
      if let deferredFrameReflow,
        abs(deferredFrameReflow.targetWidth - layoutWidth) > 0.5
      {
        scheduleDeferredFrameReflow(
          viewportAnchor: deferredFrameReflow.viewportAnchor,
          text: deferredFrameReflow.text,
          targetWidth: layoutWidth
        )
      } else if deferredFrameReflow == nil {
        scheduleDeferredFrameReflow(
          viewportAnchor: normalViewportAnchor,
          text: textView.string,
          targetWidth: layoutWidth
        )
      }
    }
    let isDeferringFrameReflow =
      deferredFrameReflow != nil
      && !isApplyingDeferredFrameReflow
      && !requiresImmediateReflow
    if widthChanged && !defersWidthChangeForLiveResize && !isDeferringFrameReflow {
      textView.textContainer?.containerSize = NSSize(
        width: layoutWidth, height: .greatestFiniteMagnitude)
      cachedTextHeight = nil
      if cachedLayoutWidth > 0 { scheduleTextColumnRepaint() }
      cachedLayoutWidth = layoutWidth
      requiresImmediateReflow = false
    }
    // Center the text column within the full-width document view.
    let containerWidth = textView.textContainer?.containerSize.width ?? layoutWidth
    let centeredInset = max(horizontalInset, ((contentWidth - containerWidth) / 2).rounded(.down))
    let textContainerInset = NSSize(width: centeredInset, height: 16)
    if textView.textContainerInset != textContainerInset {
      textView.textContainerInset = textContainerInset
      scheduleTextColumnRepaint()
    }
    let fragmentPadding =
      textView.textContainer?.lineFragmentPadding
      ?? MarkdownEditorColumnGeometry.lineFragmentPadding
    publishColumnGeometry(
      MarkdownEditorColumnGeometry(
        paneWidth: bounds.width,
        leading: contentView.frame.minX + centeredInset + fragmentPadding,
        width: max(containerWidth - fragmentPadding * 2, 1)
      )
    )
    // Resolving the visible text after reflow refreshes TextKit's lazy height
    // estimate before the document frame can clamp the viewport back to zero.
    let restoredOrigin =
      widthChanged && !defersWidthChangeForLiveResize
      ? (finalLiveResizeAnchor ?? normalViewportAnchor)?.origin(afterReflowIn: textView)
      : nil
    var textHeight = contentHeight
    if textView.textLayoutManager != nil {
      if shouldRevealSelection {
        MarkdownEditorDocumentGeometry.ensureSelectionLayout(in: textView)
      }
      textHeight = cachedTextHeight ?? geometryObserver.height(in: textView) ?? contentHeight
      cachedTextHeight = textHeight
    }

    let foldedPrefixHeight: CGFloat
    let previousFoldPrefixHeight =
      (contentView as? MarkdownFrontMatterClipView)?.hiddenPrefixHeight ?? 0
    let prefix = MarkdownFrontMatterFoldGeometry.prefix(
      at: foldedFrontMatterBodyOffset, in: textView)
    if prefix != nil, !Self.canMeasureFrontMatterFold(viewportSize: contentView.bounds.size) {
      // The first pass can run before the clip view has a size. Measuring then
      // yields a prefix taller than the document, and scrolling to it leaves
      // TextKit 2 anchoring the front matter at the top once the real layout
      // arrives. Keep the previous fold until the viewport is measurable.
      foldedPrefixHeight = previousFoldPrefixHeight
    } else if let prefix {
      if let cache = cachedFoldGeometry, cache.prefix == prefix,
        abs(cache.width - layoutWidth) < 0.5, !widthChanged
      {
        foldedPrefixHeight = cache.height
      } else {
        let bodyOrigin = MarkdownFrontMatterFoldGeometry.bodyOrigin(
          at: foldedFrontMatterBodyOffset, in: textView
        )
        foldedPrefixHeight = max(0, (bodyOrigin ?? 16) - 16)
        if bodyOrigin != nil {
          cachedFoldGeometry = (prefix, layoutWidth, foldedPrefixHeight)
        }
      }
    } else {
      foldedPrefixHeight = 0
      cachedFoldGeometry = nil
    }
    let foldClipView = contentView as? MarkdownFrontMatterClipView
    let previousPrefixHeight = foldClipView?.hiddenPrefixHeight ?? 0
    foldClipView?.hiddenPrefixHeight = foldedPrefixHeight
    let documentSize = NSSize(
      width: contentWidth,
      height: max(contentHeight + foldedPrefixHeight, textHeight, 1)
    )
    if textView.frame.size != documentSize {
      textView.setFrameSize(documentSize)
    }
    if let restoredOrigin {
      let maximumY = max(0, documentSize.height - contentSize.height)
      contentView.scroll(to: NSPoint(x: 0, y: min(max(restoredOrigin, 0), maximumY)))
      reflectScrolledClipView(contentView)
    }
    if abs(previousPrefixHeight - foldedPrefixHeight) > 0.5 {
      let origin = contentView.bounds.origin
      // Reveal metadata when expanding at the beginning of the body, but
      // keep a scrolled paragraph in place when toggling farther down.
      let expandsAtBodyStart =
        foldedPrefixHeight == 0 && origin.y <= previousPrefixHeight + 0.5
      let targetY = expandsAtBodyStart ? 0 : max(origin.y, foldedPrefixHeight)
      contentView.scroll(to: NSPoint(x: origin.x, y: targetY))
      reflectScrolledClipView(contentView)
    }
    // Keep the retained input caret visible after lazy geometry changes,
    // including cached passes whose native range reveal has already run.
    // User scrolling, focus loss and new selections still cancel ownership.
    if selectionToKeepVisible != nil, textView.isEditable {
      MarkdownEditorDocumentGeometry.revealSelection(in: textView, native: shouldRevealSelection)
      selectionRevealUsesCachedLayout = false
    }
    #if DEBUG || SCREENSHOT_CAPTURE_BUILD
      schedulePerformanceInteractionIfNeeded()
    #endif
  }

  /// Inspector animation and ordinary split-view changes can emit several
  /// frames. Keep the old, fully laid-out container until their width settles,
  /// then reuse the normal exact reflow and anchor restoration once.
  private func scheduleDeferredFrameReflow(
    viewportAnchor: MarkdownEditorViewportAnchor?,
    text: String,
    targetWidth: CGFloat
  ) {
    let viewportOriginY = deferredFrameReflow?.viewportOriginY ?? contentView.bounds.minY
    cancelDeferredFrameReflow()
    let generation = deferredFrameReflowGeneration
    deferredFrameReflow = DeferredFrameReflow(
      viewportAnchor: viewportAnchor,
      text: text,
      targetWidth: targetWidth,
      viewportOriginY: viewportOriginY
    )
    let workItem = DispatchWorkItem { [weak self] in
      guard let self,
        self.deferredFrameReflowGeneration == generation
      else { return }
      self.completeDeferredFrameReflow()
    }
    deferredFrameReflowWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.075, execute: workItem)
  }

  private func cancelDeferredFrameReflow() {
    deferredFrameReflowGeneration &+= 1
    deferredFrameReflowWorkItem?.cancel()
    deferredFrameReflowWorkItem = nil
    deferredFrameReflow = nil
  }

  /// Tests use this deterministic completion point instead of relying on a
  /// timing delay. Production calls it from the coalesced main-queue work item.
  func completeDeferredFrameReflow() {
    guard let deferredFrameReflow else { return }
    if (documentView as? NSTextView)?.hasMarkedText() == true {
      cancelDeferredFrameReflow()
      needsLayout = true
      return
    }
    deferredFrameReflowWorkItem?.cancel()
    deferredFrameReflowWorkItem = nil
    self.deferredFrameReflow = nil
    guard let textView = documentView as? NSTextView,
      deferredFrameReflow.text == textView.string
    else {
      requiresImmediateReflow = true
      needsLayout = true
      return
    }
    isApplyingDeferredFrameReflow = true
    // Scrolling or caret navigation during the quiet period belongs to the
    // user. Reflow the current viewport instead of pulling it back to the
    // position captured before that input.
    pendingLiveResizeAnchor =
      abs(contentView.bounds.minY - deferredFrameReflow.viewportOriginY) > 0.5
      ? MarkdownEditorViewportAnchor.capture(in: self)
      : deferredFrameReflow.viewportAnchor
    cachedTextHeight = nil
    needsLayout = true
    layoutSubtreeIfNeeded()
    isApplyingDeferredFrameReflow = false
  }
}
