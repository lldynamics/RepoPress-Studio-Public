import Foundation

/// Owns the statistics cache and delayed work for one represented editor.
/// The AppKit coordinator supplies current document identity without giving
/// this session ownership of a text view or its text/selection bindings.
@MainActor
final class MarkdownEditorStatisticsSession {
  struct DocumentContext: Equatable, Sendable {
    let documentRevision: UInt64
    let bodyUTF16Offset: Int
    let hasValidDocumentBodyMapping: Bool
  }

  let clock: any Clock<Duration>
  var currentContext: (() -> DocumentContext?)?
  var onStatisticsChanged: ((MarkdownEditorStatistics) -> Void)?
  var statisticsTask: Task<Void, Never>?
  var statisticsGeneration = 0
  var statisticsContextGeneration = 0
  var statisticsText: String?
  var statisticsDocumentRevision: UInt64?
  var statisticsBodyUTF16Offset: Int?
  var statistics = MarkdownEditorStatistics.empty
  var statisticsFullScanCount = 0
  var statisticsIncrementalUpdateCount = 0
  var statisticsRevisionValidatedUpdateCount = 0
  private(set) var pendingFullScanIsInitialLoad: Bool?
  private(set) var isInvalidated = false

  init(clock: any Clock<Duration> = ContinuousClock()) {
    self.clock = clock
  }

  deinit {
    statisticsTask?.cancel()
  }

  func invalidate() {
    isInvalidated = true
    statisticsGeneration += 1
    statisticsContextGeneration += 1
    statisticsTask?.cancel()
    statisticsTask = nil
    pendingFullScanIsInitialLoad = nil
    statisticsDocumentRevision = nil
    statisticsBodyUTF16Offset = nil
    currentContext = nil
    onStatisticsChanged = nil
  }

  func updateDocumentContext(bodyChanged: Bool, bodyOffsetChanged: Bool) {
    if bodyChanged || bodyOffsetChanged {
      // A scan queued for a previous represented body cannot publish into
      // this context, even when its revision and offset happen to match.
      statisticsContextGeneration += 1
      if pendingFullScanIsInitialLoad != nil {
        statisticsTask?.cancel()
        statisticsTask = nil
      }
    }
    if bodyOffsetChanged {
      statisticsDocumentRevision = nil
      statisticsBodyUTF16Offset = nil
    }
  }

  func scheduleFullStatistics(
    for text: String,
    isInitialLoad: Bool = false,
    context: DocumentContext
  ) {
    guard !isInvalidated else { return }
    statisticsFullScanCount += 1
    pendingFullScanIsInitialLoad = isInitialLoad
    statisticsTask?.cancel()
    statisticsDocumentRevision = nil
    statisticsBodyUTF16Offset = nil
    statisticsGeneration += 1
    let generation = statisticsGeneration
    let contextGeneration = statisticsContextGeneration
    let delay = MarkdownEditorStatisticsDelayPolicy.fullScanDelay(
      for: text,
      isInitialLoad: isInitialLoad
    )
    let clock = self.clock
    statisticsTask = Task.detached(priority: .userInitiated) { [weak self, text] in
      do {
        try await clock.sleep(for: .seconds(delay))
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      let updatedStatistics = MarkdownEditorStatistics.make(for: text)
      await self?.applyFullStatistics(
        updatedStatistics,
        for: text,
        generation: generation,
        context: context,
        contextGeneration: contextGeneration
      )
    }
  }

  func updateStatistics(
    afterEditing updatedText: String,
    edit: MarkdownTextEdit?,
    previousDocumentRevision: UInt64? = nil,
    context: DocumentContext
  ) {
    guard !isInvalidated else { return }
    let bodyUTF16Offset = context.bodyUTF16Offset
    let syntaxDocumentRevision = context.documentRevision
    let hasValidDocumentBodyMapping = context.hasValidDocumentBodyMapping
    guard let edit,
      edit.replacedRange.location >= bodyUTF16Offset,
      let previousStatisticsText = statisticsText
    else {
      scheduleFullStatistics(for: updatedText, context: context)
      return
    }

    let previousDocument = edit.previousText as NSString
    guard bodyUTF16Offset <= previousDocument.length else {
      scheduleFullStatistics(for: updatedText, context: context)
      return
    }
    let hasContinuousDocumentRevision =
      previousDocumentRevision.map {
        statisticsDocumentRevision == $0
          && syntaxDocumentRevision == $0 &+ 1
          && statisticsBodyUTF16Offset == bodyUTF16Offset
          && hasValidDocumentBodyMapping
          && (previousStatisticsText as NSString).length
            == previousDocument.length - bodyUTF16Offset
      } ?? false
    let previousBody: String
    if hasContinuousDocumentRevision {
      // The cache belongs to the immediately preceding document and body
      // mapping. Reuse it without copying or comparing the entire document.
      previousBody = previousStatisticsText
    } else {
      previousBody = previousDocument.substring(from: bodyUTF16Offset)
      // Preserve the prior canonical-equivalence behavior when no continuous
      // edit proof is available (for example inferred IME edits).
      let statisticsTextMatchesPreviousBody =
        previousStatisticsText.compare(previousBody, options: .literal) == .orderedSame
        || previousStatisticsText == previousBody
      guard statisticsTextMatchesPreviousBody else {
        scheduleFullStatistics(for: updatedText, context: context)
        return
      }
    }

    let bodyReplacedRange = NSRange(
      location: edit.replacedRange.location - bodyUTF16Offset,
      length: edit.replacedRange.length
    )
    let previousBodyLength = (previousBody as NSString).length
    let updatedBodyLength = (updatedText as NSString).length
    let insertedLength = max(
      0,
      updatedBodyLength - previousBodyLength + bodyReplacedRange.length
    )
    let isSmallRelativeEdit =
      previousBodyLength <= Self.incrementalStatisticsMaximumEditLength
      || (bodyReplacedRange.length * 4 <= previousBodyLength
        && insertedLength * 4 <= max(updatedBodyLength, 1))
    // Local word statistics are safe and cheap for ordinary typing. Large
    // replacements (paste, replace-all, or a stale range) deliberately use
    // the full scanner so a broad edit cannot accumulate drift.
    guard bodyReplacedRange.location >= 0,
      NSMaxRange(bodyReplacedRange) <= previousBodyLength,
      insertedLength <= Self.incrementalStatisticsMaximumEditLength,
      bodyReplacedRange.length <= Self.incrementalStatisticsMaximumEditLength,
      isSmallRelativeEdit
    else {
      scheduleFullStatistics(for: updatedText, context: context)
      return
    }

    let insertedRange = NSRange(
      location: bodyReplacedRange.location, length: insertedLength)
    // A non-continuous cache can be canonically equivalent while using a
    // different UTF-16 spelling (for example `e + combining acute` versus
    // `é`). Its counts belong to `previousBody`, which was validated above;
    // use that spelling for the bounded delta instead of forcing a scan.
    let incrementalBaseText =
      hasContinuousDocumentRevision ? previousStatisticsText : previousBody
    guard
      let updatedStatistics = statistics.applyingBounded(
        replacing: bodyReplacedRange,
        in: incrementalBaseText,
        with: insertedRange,
        in: updatedText
      )
    else {
      // A bounded failure has no exact delta. Keep the last published value
      // and use the delayed detached scanner; never compute an approximation
      // or resume a document-wide scan on this edit callback.
      // The cached text no longer describes the current body. Clearing it also
      // prevents the next keystroke from comparing or slicing the whole stale
      // document while a newer full scan is pending.
      statisticsText = nil
      scheduleFullStatistics(for: updatedText, context: context)
      return
    }
    statistics = updatedStatistics
    statisticsText = updatedText
    let canCertifyCurrentDocument =
      previousDocumentRevision.map { syntaxDocumentRevision == $0 &+ 1 } == true
      && hasValidDocumentBodyMapping
    statisticsDocumentRevision = canCertifyCurrentDocument ? syntaxDocumentRevision : nil
    statisticsBodyUTF16Offset = canCertifyCurrentDocument ? bodyUTF16Offset : nil
    statisticsIncrementalUpdateCount += 1
    if hasContinuousDocumentRevision {
      statisticsRevisionValidatedUpdateCount += 1
    }
    scheduleStatisticsDelivery()
  }

  func waitForPendingStatisticsDelivery() async {
    await statisticsTask?.value
  }

  private static let incrementalStatisticsMaximumEditLength = 4_096

  private func applyFullStatistics(
    _ updatedStatistics: MarkdownEditorStatistics,
    for text: String,
    generation: Int,
    context: DocumentContext,
    contextGeneration: Int
  ) {
    guard !isInvalidated,
      statisticsGeneration == generation,
      statisticsContextGeneration == contextGeneration,
      let current = currentContext?(),
      current.documentRevision == context.documentRevision,
      current.bodyUTF16Offset == context.bodyUTF16Offset
    else { return }
    statistics = updatedStatistics
    statisticsText = text
    statisticsDocumentRevision =
      current.hasValidDocumentBodyMapping ? context.documentRevision : nil
    statisticsBodyUTF16Offset = current.hasValidDocumentBodyMapping ? context.bodyUTF16Offset : nil
    statisticsTask = nil
    pendingFullScanIsInitialLoad = nil
    onStatisticsChanged?(updatedStatistics)
  }

  private func scheduleStatisticsDelivery() {
    pendingFullScanIsInitialLoad = nil
    statisticsTask?.cancel()
    statisticsGeneration += 1
    let generation = statisticsGeneration
    let clock = self.clock
    statisticsTask = Task { [weak self] in
      do {
        try await clock.sleep(
          for: .seconds(MarkdownEditorStatisticsDelayPolicy.incrementalDeliveryDelay))
      } catch {
        return
      }
      guard !Task.isCancelled, let self,
        !self.isInvalidated, self.statisticsGeneration == generation
      else { return }
      self.statisticsTask = nil
      self.onStatisticsChanged?(self.statistics)
    }
  }
}
