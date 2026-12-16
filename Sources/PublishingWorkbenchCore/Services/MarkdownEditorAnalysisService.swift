import Foundation
import PublishingMarkdownCore
import os

public struct MarkdownOutlineActions: Hashable, Sendable {
  public let canPromoteSubtree: Bool
  public let canDemoteSubtree: Bool
  public let canFoldBody: Bool
}

public struct MarkdownEditorAnalysisSnapshot: Hashable, Sendable {
  public var diagnostics: [MarkdownInlineDiagnostic]
  public var outlineItems: [MarkdownOutlineItem]
  /// Keyed by UTF-16 heading location. Only full panel snapshots include actions.
  public private(set) var outlineActions: [Int: MarkdownOutlineActions]

  public init(
    diagnostics: [MarkdownInlineDiagnostic],
    outlineItems: [MarkdownOutlineItem],
    outlineActions: [Int: MarkdownOutlineActions] = [:]
  ) {
    self.diagnostics = diagnostics
    self.outlineItems = outlineItems
    self.outlineActions = outlineActions
  }

  public static let empty = MarkdownEditorAnalysisSnapshot(
    diagnostics: [],
    outlineItems: []
  )
}

/// A window owns its subscription, not the calculation shared by other windows.
/// Keep only unfinished work here. Completed snapshots live in the bounded LRU.
actor MarkdownAnalysisRequests {
  struct Input: Sendable, Equatable {
    let markdown: String
    let context: MarkdownInlineDiagnosticContext
    let outline: Bool
    let navigation: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.outline == rhs.outline && lhs.navigation == rhs.navigation
        && lhs.context == rhs.context
        && DraftMarkdownSnapshot.sameSource(lhs.markdown, rhs.markdown)
    }
  }

  private struct Pending {
    let input: Input
    let worker: Task<Void, Never>
    var observers: [UUID: CheckedContinuation<MarkdownEditorAnalysisSnapshot, Never>]
  }

  private var pending: [UUID: Pending] = [:]

  var observerCount: Int { pending.values.reduce(0) { $0 + $1.observers.count } }

  func snapshot(
    for input: Input, compute: @escaping @Sendable () async -> MarkdownEditorAnalysisSnapshot
  ) async -> MarkdownEditorAnalysisSnapshot {
    guard !Task.isCancelled else { return .empty }
    let observer = UUID()
    let id = pending.first(where: { $0.value.input == input })?.key ?? UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if pending[id] != nil {
          pending[id]?.observers[observer] = continuation
          return
        }
        let worker = Task.detached(priority: .userInitiated) {
          guard !Task.isCancelled else { return }
          let result = await compute()
          await self.finish(id, result: result)
        }
        pending[id] = Pending(input: input, worker: worker, observers: [observer: continuation])
      }
    } onCancel: {
      Task { await self.cancel(id, observer: observer) }
    }
  }

  private func cancel(_ id: UUID, observer: UUID) {
    guard let continuation = pending[id]?.observers.removeValue(forKey: observer) else { return }
    if pending[id]?.observers.isEmpty == true {
      pending.removeValue(forKey: id)?.worker.cancel()
    }
    continuation.resume(returning: .empty)
  }

  private func finish(_ id: UUID, result: MarkdownEditorAnalysisSnapshot) {
    guard let completed = pending.removeValue(forKey: id) else { return }
    for observer in completed.observers.values { observer.resume(returning: result) }
  }
}

final class MarkdownEditorAnalysisCache: Sendable {
  struct Entry: Sendable {
    var markdown: String
    var diagnosticContext: MarkdownInlineDiagnosticContext
    var diagnostics: [MarkdownInlineDiagnostic]
    var codeBlockRanges: [NSRange]
    var outlineItems: [MarkdownOutlineItem]?
    // A full scan always provides both risk summaries and actions, even when
    // its action table is empty. A navigation-only scan provides neither.
    var outlineActions: [Int: MarkdownOutlineActions]?
    var hasFullOutline: Bool { outlineActions != nil }
  }

  private struct State: Sendable {
    var entries: [Entry] = []
    var diagnosticScanCount = 0
    var outlineScanCount = 0
    var sectionRiskScanCount = 0
  }

  static let shared = MarkdownEditorAnalysisCache()
  let requests = MarkdownAnalysisRequests()
  private let capacity: Int
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(capacity: Int = 16) {
    self.capacity = max(2, capacity)
  }

  var diagnosticScanCount: Int { state.withLock { $0.diagnosticScanCount } }
  var outlineScanCount: Int { state.withLock { $0.outlineScanCount } }
  var sectionRiskScanCount: Int { state.withLock { $0.sectionRiskScanCount } }

  /// Take a copy-on-write reference to one completed snapshot. Compare
  /// individual sections outside the lock and keep the LRU order unchanged.
  func latestFullOutline(
    matching context: MarkdownInlineDiagnosticContext
  ) -> (markdown: String, items: [MarkdownOutlineItem])? {
    state.withLock { state in
      guard
        let entry = state.entries.last(where: {
          $0.hasFullOutline && $0.diagnosticContext == context
        }), let items = entry.outlineItems
      else { return nil }
      return (entry.markdown, items)
    }
  }

  func lookup(
    markdown: String,
    diagnosticContext: MarkdownInlineDiagnosticContext
  ) -> Entry? {
    state.withLock { state in
      guard
        let idx = state.entries.firstIndex(where: {
          $0.diagnosticContext == diagnosticContext
            && DraftMarkdownSnapshot.sameSource($0.markdown, markdown)
        })
      else {
        return nil
      }
      let entry = state.entries.remove(at: idx)
      state.entries.append(entry)
      return entry
    }
  }

  func recordDiagnosticScan() {
    state.withLock { $0.diagnosticScanCount += 1 }
  }

  func recordOutlineWork(scannedHeadings: Bool, sectionRiskScans: Int) {
    state.withLock {
      if scannedHeadings { $0.outlineScanCount += 1 }
      $0.sectionRiskScanCount += sectionRiskScans
    }
  }

  func store(
    markdown: String,
    diagnosticContext: MarkdownInlineDiagnosticContext,
    diagnostics: [MarkdownInlineDiagnostic],
    codeBlockRanges: [NSRange],
    outlineItems: [MarkdownOutlineItem]?,
    outlineActions: [Int: MarkdownOutlineActions]?
  ) {
    state.withLock { state in
      if let idx = state.entries.firstIndex(where: {
        $0.diagnosticContext == diagnosticContext
          && DraftMarkdownSnapshot.sameSource($0.markdown, markdown)
      }) {
        var merged = state.entries.remove(at: idx)
        merged.diagnostics = diagnostics
        if let outlineItems, outlineActions != nil || merged.outlineItems == nil {
          merged.outlineItems = outlineItems
          merged.outlineActions = outlineActions
        }
        state.entries.append(merged)
      } else {
        if state.entries.count >= capacity {
          state.entries.removeFirst()
        }
        state.entries.append(
          Entry(
            markdown: markdown,
            diagnosticContext: diagnosticContext,
            diagnostics: diagnostics,
            codeBlockRanges: codeBlockRanges,
            outlineItems: outlineItems,
            outlineActions: outlineActions
          )
        )
      }
    }
  }
}

/// Builds the editor's derived Markdown data once per source revision and shares
/// cached diagnostics/outlines across tab switches, dual-editor panes, and outline toggles.
public struct MarkdownEditorAnalysisService: Sendable {
  let cache: MarkdownEditorAnalysisCache

  var debugDiagnosticScanCount: Int { cache.diagnosticScanCount }
  var debugOutlineScanCount: Int { cache.outlineScanCount }
  var debugSectionRiskScanCount: Int { cache.sectionRiskScanCount }

  public init() {
    self.cache = .shared
  }

  init(cache: MarkdownEditorAnalysisCache) {
    self.cache = cache
  }

  public func analyze(
    _ markdown: String,
    diagnosticContext: MarkdownInlineDiagnosticContext = .empty,
    includeOutline: Bool = true,
    includeOutlineNavigation: Bool = false
  ) -> MarkdownEditorAnalysisSnapshot {
    makeSnapshot(
      markdown,
      diagnosticContext: diagnosticContext,
      includeOutline: includeOutline,
      includeOutlineNavigation: includeOutlineNavigation
    )
  }

  public func analyzeInBackground(
    _ markdown: String,
    diagnosticContext: MarkdownInlineDiagnosticContext = .empty,
    includeOutline: Bool = true,
    includeOutlineNavigation: Bool = false
  ) async -> MarkdownEditorAnalysisSnapshot {
    guard !Task.isCancelled else { return .empty }
    let input = MarkdownAnalysisRequests.Input(
      markdown: markdown, context: diagnosticContext, outline: includeOutline,
      navigation: !includeOutline && includeOutlineNavigation)
    let result = await cache.requests.snapshot(for: input) {
      guard !Task.isCancelled else { return .empty }
      return makeSnapshot(
        markdown, diagnosticContext: diagnosticContext, includeOutline: includeOutline,
        includeOutlineNavigation: includeOutlineNavigation)
    }
    return Task.isCancelled ? .empty : result
  }

  private func makeSnapshot(
    _ markdown: String,
    diagnosticContext: MarkdownInlineDiagnosticContext,
    includeOutline: Bool,
    includeOutlineNavigation: Bool
  ) -> MarkdownEditorAnalysisSnapshot {
    let wantsOutline = includeOutline || includeOutlineNavigation
    let cached = cache.lookup(markdown: markdown, diagnosticContext: diagnosticContext)

    let diagnostics: [MarkdownInlineDiagnostic]
    let blocks: [NSRange]
    if let cached {
      diagnostics = cached.diagnostics
      blocks = cached.codeBlockRanges
    } else {
      let scan = MarkdownCodeRangeScanner.scan(markdown)
      blocks = scan.blockRanges
      guard !Task.isCancelled else { return .empty }
      diagnostics = MarkdownInlineDiagnosticService.diagnostics(
        in: markdown,
        context: diagnosticContext,
        scan: scan
      )
      cache.recordDiagnosticScan()
    }

    guard !Task.isCancelled else {
      return MarkdownEditorAnalysisSnapshot(diagnostics: diagnostics, outlineItems: [])
    }

    if !wantsOutline {
      if cached == nil {
        cache.store(
          markdown: markdown,
          diagnosticContext: diagnosticContext,
          diagnostics: diagnostics,
          codeBlockRanges: blocks,
          outlineItems: nil,
          outlineActions: nil
        )
      }
      return MarkdownEditorAnalysisSnapshot(diagnostics: diagnostics, outlineItems: [])
    }

    if let cached,
      let existingOutline = cached.outlineItems,
      !includeOutline || cached.hasFullOutline
    {
      let projectedOutline: [MarkdownOutlineItem]
      if !includeOutline, cached.hasFullOutline {
        projectedOutline = existingOutline.map { item in
          var copy = item
          copy.publicRiskSummary = PublicRiskSummary(issues: [])
          return copy
        }
      } else {
        projectedOutline = existingOutline
      }
      return MarkdownEditorAnalysisSnapshot(
        diagnostics: diagnostics,
        outlineItems: projectedOutline,
        outlineActions: includeOutline ? cached.outlineActions ?? [:] : [:]
      )
    }

    let service = MarkdownOutlineService()
    // Navigation already parsed the heading tree for this exact source.
    // Its empty risk summaries do not establish that a section was scanned.
    var outlineItems =
      cached?.outlineItems ?? service.outline(in: markdown, codeBlockRanges: blocks)
    guard !Task.isCancelled else { return .empty }
    var sectionRiskScans = 0
    if includeOutline {
      sectionRiskScans = service.scanSectionRisks(
        in: markdown, items: &outlineItems,
        previous: cache.latestFullOutline(matching: diagnosticContext),
        isCancelled: { Task.isCancelled })
    }
    guard !Task.isCancelled else { return .empty }
    cache.recordOutlineWork(
      scannedHeadings: cached?.outlineItems == nil, sectionRiskScans: sectionRiskScans)
    let actions =
      includeOutline
      ? service.actions(for: outlineItems, in: markdown, codeBlockRanges: blocks) : nil
    guard !Task.isCancelled else { return .empty }
    cache.store(
      markdown: markdown,
      diagnosticContext: diagnosticContext,
      diagnostics: diagnostics,
      codeBlockRanges: blocks,
      outlineItems: outlineItems,
      outlineActions: actions
    )
    return MarkdownEditorAnalysisSnapshot(
      diagnostics: diagnostics,
      outlineItems: outlineItems,
      outlineActions: actions ?? [:]
    )
  }
}
