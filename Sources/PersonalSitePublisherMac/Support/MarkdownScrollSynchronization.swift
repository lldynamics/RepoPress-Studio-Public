import AppKit
import Foundation
import PublishingMarkdownCore
import QuartzCore

enum MarkdownScrollSyncSource: Equatable, Hashable {
  case editor
  case preview
  case peerEditor
}

enum MarkdownSplitPreviewPresentationPolicy {
  static let minimumDockedTotalWidth: CGFloat = 620
  static let minimumPaneWidth: CGFloat = 260
  static let defaultFraction: Double = 0.48
  static let minimumFraction: Double = 0.28
  static let maximumFraction: Double = 0.68

  static func clampedFraction(_ fraction: Double) -> Double {
    guard fraction.isFinite else { return defaultFraction }
    return min(max(fraction, minimumFraction), maximumFraction)
  }

  static func usesDockedSplit(isPresented: Bool, availableWidth: CGFloat) -> Bool {
    isPresented && availableWidth >= minimumDockedTotalWidth
  }

  static func previewWidth(availableWidth: CGFloat, preferredFraction: Double) -> CGFloat {
    guard availableWidth > minimumPaneWidth * 2 else {
      return max(0, availableWidth * 0.5)
    }
    let desired = availableWidth * CGFloat(clampedFraction(preferredFraction))
    let maxAllowed = max(minimumPaneWidth, availableWidth - minimumPaneWidth)
    return min(max(desired, minimumPaneWidth), maxAllowed)
  }
}

struct MarkdownScrollSyncUpdate: Equatable, Identifiable {
  let id: UUID
  let source: MarkdownScrollSyncSource
  let position: MarkdownScrollSyncPosition

  var progress: Double { position.progress }
  var sourceLine: Int? { position.sourceLine }

  init(
    source: MarkdownScrollSyncSource,
    progress: Double,
    sourceLine: Int? = nil
  ) {
    id = UUID()
    self.source = source
    position = MarkdownScrollSyncPosition(sourceLine: sourceLine, progress: progress)
  }
}

struct MarkdownScrollSyncPosition: Equatable, Sendable {
  let sourceLine: Int?
  let progress: Double

  init(sourceLine: Int?, progress: Double) {
    self.sourceLine = sourceLine.flatMap { $0 > 0 ? $0 : nil }
    self.progress = min(max(progress.isFinite ? progress : 0, 0), 1)
  }
}

/// Coalesces scroll callbacks until the bridge's next display-link frame. Keeping
/// this state separate makes event semantics deterministic and prevents equal
/// progress values from publishing or persisting again.
struct MarkdownScrollProgressCoalescer: Equatable, Sendable {
  let equalityTolerance: Double
  private(set) var pendingProgress: Double?
  private(set) var deliveredProgress: Double?

  init(equalityTolerance: Double = 0.001) {
    self.equalityTolerance = max(0, equalityTolerance)
  }

  mutating func receive(_ progress: Double) -> Bool {
    let normalized = min(max(progress.isFinite ? progress : 0, 0), 1)
    if let pendingProgress,
      abs(pendingProgress - normalized) < equalityTolerance
    {
      return false
    }
    if pendingProgress == nil,
      let deliveredProgress,
      abs(deliveredProgress - normalized) < equalityTolerance
    {
      return false
    }
    pendingProgress = normalized
    return true
  }

  mutating func deliverLatest() -> Double? {
    guard let pendingProgress else { return nil }
    self.pendingProgress = nil
    guard
      deliveredProgress == nil
        || abs((deliveredProgress ?? pendingProgress) - pendingProgress) >= equalityTolerance
    else {
      return nil
    }
    deliveredProgress = pendingProgress
    return pendingProgress
  }

  mutating func reset() {
    pendingProgress = nil
    deliveredProgress = nil
  }

  mutating func markDelivered(_ progress: Double) {
    pendingProgress = nil
    deliveredProgress = min(max(progress.isFinite ? progress : 0, 0), 1)
  }
}

@MainActor
final class MarkdownScrollViewSyncBridge: NSObject {
  private let source: MarkdownScrollSyncSource
  private var onPositionChanged: ((MarkdownScrollSyncPosition) -> Void)?
  private let service = MarkdownScrollSynchronizationService()
  private weak var scrollView: NSScrollView?
  private var sourceLineProvider: ((NSScrollView) -> Int?)?
  private var sourceLineApplier: ((Int, NSScrollView) -> Bool)?
  private var reportsSourceLine = true
  private var onViewportChanged: (() -> Void)?
  private var lastAppliedSynchronizationUpdateID: UUID?
  private var lastAppliedRestorationUpdateID: UUID?
  private var progressCoalescer = MarkdownScrollProgressCoalescer()
  private var displayLink: CADisplayLink?
  private var hasPendingDisplayLinkDelivery = false
  private var isApplyingUpdate = false

  private enum UpdatePurpose {
    case synchronization
    case restoration
  }

  init(
    source: MarkdownScrollSyncSource,
    onPositionChanged: @escaping (MarkdownScrollSyncPosition) -> Void
  ) {
    self.source = source
    self.onPositionChanged = onPositionChanged
    super.init()
  }

  func invalidate() {
    NotificationCenter.default.removeObserver(self)
    displayLink?.invalidate()
    displayLink = nil
    scrollView = nil
    sourceLineProvider = nil
    sourceLineApplier = nil
    onViewportChanged = nil
    onPositionChanged = nil
    hasPendingDisplayLinkDelivery = false
  }

  func setReportsSourceLine(_ reportsSourceLine: Bool) {
    self.reportsSourceLine = reportsSourceLine
  }

  func observe(
    _ scrollView: NSScrollView,
    sourceLineProvider: ((NSScrollView) -> Int?)? = nil,
    sourceLineApplier: ((Int, NSScrollView) -> Bool)? = nil,
    reportsSourceLine: Bool = true,
    onViewportChanged: (() -> Void)? = nil
  ) {
    NotificationCenter.default.removeObserver(self)
    displayLink?.invalidate()
    self.scrollView = scrollView
    self.sourceLineProvider = sourceLineProvider
    self.sourceLineApplier = sourceLineApplier
    self.reportsSourceLine = reportsSourceLine
    self.onViewportChanged = onViewportChanged
    lastAppliedSynchronizationUpdateID = nil
    lastAppliedRestorationUpdateID = nil
    progressCoalescer.reset()
    hasPendingDisplayLinkDelivery = false
    let displayLink = scrollView.displayLink(
      target: self,
      selector: #selector(displayLinkDidFire(_:))
    )
    displayLink.isPaused = true
    displayLink.add(to: .main, forMode: .common)
    self.displayLink = displayLink
    scrollView.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(scrollBoundsDidChange(_:)),
      name: NSView.boundsDidChangeNotification,
      object: scrollView.contentView
    )
  }

  func apply(
    _ update: MarkdownScrollSyncUpdate?,
    includingOwnSource: Bool = false,
    allowDeferredRetry: Bool = true
  ) {
    apply(
      update,
      includingOwnSource: includingOwnSource,
      allowDeferredRetry: allowDeferredRetry,
      purpose: .synchronization
    )
  }

  func restore(_ update: MarkdownScrollSyncUpdate?) {
    apply(
      update,
      includingOwnSource: true,
      allowDeferredRetry: true,
      purpose: .restoration
    )
  }

  private func apply(
    _ update: MarkdownScrollSyncUpdate?,
    includingOwnSource: Bool,
    allowDeferredRetry: Bool,
    purpose: UpdatePurpose
  ) {
    guard let update,
      let scrollView,
      includingOwnSource || update.source != source,
      update.id != lastAppliedUpdateID(for: purpose)
    else {
      return
    }

    (scrollView as? MarkdownEditorScrollView)?.cancelPendingSelectionReveal()
    scrollView.layoutSubtreeIfNeeded()
    if let sourceLine = update.sourceLine,
      purpose == .synchronization,
      let sourceLineApplier
    {
      let applied: Bool
      do {
        isApplyingUpdate = true
        defer { isApplyingUpdate = false }
        applied = sourceLineApplier(sourceLine, scrollView)
      }
      if applied {
        setLastAppliedUpdateID(update.id, for: purpose)
        progressCoalescer.markDelivered(update.progress)
        return
      }
    }
    let clipView = scrollView.contentView
    let documentRect = clipView.documentRect
    let viewportLength = Double(clipView.bounds.height)
    let contentLength = Double(documentRect.height)
    let scrollableLength = max(0, contentLength - viewportLength)
    guard scrollableLength > 0 || update.progress == 0 else {
      guard allowDeferredRetry else { return }
      DispatchQueue.main.async { [weak self] in
        self?.apply(
          update,
          includingOwnSource: includingOwnSource,
          allowDeferredRetry: false,
          purpose: purpose
        )
      }
      return
    }

    setLastAppliedUpdateID(update.id, for: purpose)
    let y = service.contentOffset(
      progress: update.progress,
      viewportLength: viewportLength,
      contentLength: contentLength
    )
    isApplyingUpdate = true
    clipView.scroll(
      to: NSPoint(x: clipView.bounds.origin.x, y: documentRect.minY + CGFloat(y))
    )
    scrollView.reflectScrolledClipView(clipView)
    progressCoalescer.markDelivered(update.progress)
    DispatchQueue.main.async { [weak self] in
      self?.isApplyingUpdate = false
    }
  }

  private func lastAppliedUpdateID(for purpose: UpdatePurpose) -> UUID? {
    switch purpose {
    case .synchronization:
      return lastAppliedSynchronizationUpdateID
    case .restoration:
      return lastAppliedRestorationUpdateID
    }
  }

  private func setLastAppliedUpdateID(_ id: UUID, for purpose: UpdatePurpose) {
    switch purpose {
    case .synchronization:
      lastAppliedSynchronizationUpdateID = id
    case .restoration:
      lastAppliedRestorationUpdateID = id
    }
  }

  @objc
  private func scrollBoundsDidChange(_ notification: Notification) {
    guard !isApplyingUpdate,
      let scrollView,
      let changedClipView = notification.object as? NSClipView,
      changedClipView === scrollView.contentView
    else {
      return
    }

    _ = progressCoalescer.receive(normalizedProgress(in: changedClipView))
    hasPendingDisplayLinkDelivery = true
    displayLink?.isPaused = false
  }

  func normalizedProgress(in clipView: NSClipView) -> Double {
    // The clip view's document rect starts at the body when Front Matter
    // is folded, even though the document view still contains that text.
    let documentRect = clipView.documentRect
    return service.progress(
      contentOffset: Double(clipView.bounds.minY - documentRect.minY),
      viewportLength: Double(clipView.bounds.height),
      contentLength: Double(documentRect.height)
    )
  }

  @objc
  private func displayLinkDidFire(_ displayLink: CADisplayLink) {
    guard hasPendingDisplayLinkDelivery, !isApplyingUpdate else {
      displayLink.isPaused = true
      return
    }
    hasPendingDisplayLinkDelivery = false
    displayLink.isPaused = true
    onViewportChanged?()
    guard let progress = progressCoalescer.deliverLatest(), let scrollView else { return }
    onPositionChanged?(reportedPosition(for: scrollView, progress: progress))
  }

  func reportedPosition(
    for scrollView: NSScrollView,
    progress: Double
  ) -> MarkdownScrollSyncPosition {
    MarkdownScrollSyncPosition(
      sourceLine: reportsSourceLine ? sourceLineProvider?(scrollView) : nil,
      progress: progress
    )
  }
}
