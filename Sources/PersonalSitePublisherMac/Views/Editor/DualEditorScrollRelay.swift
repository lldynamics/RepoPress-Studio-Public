import Foundation
import PublishingMarkdownCore

@MainActor
final class DualEditorScrollRelay {
  weak var primaryCommandTarget: MarkdownEditorCommandTarget?
  weak var secondaryCommandTarget: MarkdownEditorCommandTarget?
  private let syncService = MarkdownScrollSynchronizationService()
  private var suppressPrimaryUntil: ContinuousClock.Instant = .now
  private var suppressSecondaryUntil: ContinuousClock.Instant = .now
  private var primaryIndexCache: (body: String, index: MarkdownScrollDocumentIndex)?
  private var secondaryIndexCache: (body: String, index: MarkdownScrollDocumentIndex)?

  func handlePrimaryScroll(
    _ position: MarkdownScrollSyncPosition,
    primaryBody: String,
    secondaryBody: String,
    isEnabled: Bool
  ) {
    guard isEnabled, ContinuousClock.now >= suppressPrimaryUntil else { return }
    suppressSecondaryUntil = ContinuousClock.now.advanced(by: .milliseconds(120))
    let mapped = mappedUpdate(
      from: position,
      sourceBody: primaryBody,
      targetBody: secondaryBody,
      isPrimaryToSecondary: true
    )
    secondaryCommandTarget?.applySynchronizedScroll(mapped)
  }

  func handleSecondaryScroll(
    _ position: MarkdownScrollSyncPosition,
    primaryBody: String,
    secondaryBody: String,
    isEnabled: Bool
  ) {
    guard isEnabled, ContinuousClock.now >= suppressSecondaryUntil else { return }
    suppressPrimaryUntil = ContinuousClock.now.advanced(by: .milliseconds(120))
    let mapped = mappedUpdate(
      from: position,
      sourceBody: secondaryBody,
      targetBody: primaryBody,
      isPrimaryToSecondary: false
    )
    primaryCommandTarget?.applySynchronizedScroll(mapped)
  }

  func mappedUpdate(
    from position: MarkdownScrollSyncPosition,
    sourceBody: String,
    targetBody: String,
    isPrimaryToSecondary: Bool
  ) -> MarkdownScrollSyncUpdate {
    let sourceIndex: MarkdownScrollDocumentIndex
    let targetIndex: MarkdownScrollDocumentIndex
    if isPrimaryToSecondary {
      sourceIndex = resolvedIndex(for: sourceBody, cache: &primaryIndexCache)
      targetIndex = resolvedIndex(for: targetBody, cache: &secondaryIndexCache)
    } else {
      sourceIndex = resolvedIndex(for: sourceBody, cache: &secondaryIndexCache)
      targetIndex = resolvedIndex(for: targetBody, cache: &primaryIndexCache)
    }
    let target = syncService.mapPeerScroll(
      sourcePositionLine: position.sourceLine,
      sourceProgress: position.progress,
      sourceIndex: sourceIndex,
      targetIndex: targetIndex
    )
    return MarkdownScrollSyncUpdate(
      source: .peerEditor,
      progress: target.progress,
      sourceLine: target.sourceLine
    )
  }

  private func resolvedIndex(
    for body: String,
    cache: inout (body: String, index: MarkdownScrollDocumentIndex)?
  ) -> MarkdownScrollDocumentIndex {
    if let existing = cache,
      existing.body.utf8.count == body.utf8.count,
      existing.body.utf8.elementsEqual(body.utf8)
    {
      return existing.index
    }
    let built = MarkdownScrollDocumentIndex(markdown: body)
    cache = (body, built)
    return built
  }
}
