import Foundation
import os

public struct MarkdownEditorAnalysisSnapshot: Hashable, Sendable {
  public var diagnostics: [MarkdownInlineDiagnostic]
  public var outlineItems: [MarkdownOutlineItem]

  public init(
    diagnostics: [MarkdownInlineDiagnostic],
    outlineItems: [MarkdownOutlineItem]
  ) {
    self.diagnostics = diagnostics
    self.outlineItems = outlineItems
  }

  public static let empty = MarkdownEditorAnalysisSnapshot(
    diagnostics: [],
    outlineItems: []
  )
}

final class MarkdownEditorAnalysisCache: Sendable {
  struct Entry: Sendable {
    var markdown: String
    var diagnosticContext: MarkdownInlineDiagnosticContext
    var diagnostics: [MarkdownInlineDiagnostic]
    var outlineItems: [MarkdownOutlineItem]?
    var outlineIncludesPublicRisk: Bool
  }

  private struct State: Sendable {
    var entries: [Entry] = []
    var diagnosticScanCount = 0
    var outlineScanCount = 0
  }

  static let shared = MarkdownEditorAnalysisCache()
  private let capacity: Int
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(capacity: Int = 16) {
    self.capacity = max(2, capacity)
  }

  var diagnosticScanCount: Int { state.withLock { $0.diagnosticScanCount } }
  var outlineScanCount: Int { state.withLock { $0.outlineScanCount } }

  func lookup(
    markdown: String,
    diagnosticContext: MarkdownInlineDiagnosticContext
  ) -> Entry? {
    state.withLock { state in
      guard
        let idx = state.entries.firstIndex(where: {
          $0.diagnosticContext == diagnosticContext
            && $0.markdown.utf8.count == markdown.utf8.count
            && $0.markdown.utf8.elementsEqual(markdown.utf8)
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

  func recordOutlineScan() {
    state.withLock { $0.outlineScanCount += 1 }
  }

  func store(
    markdown: String,
    diagnosticContext: MarkdownInlineDiagnosticContext,
    diagnostics: [MarkdownInlineDiagnostic],
    outlineItems: [MarkdownOutlineItem]?,
    outlineIncludesPublicRisk: Bool
  ) {
    state.withLock { state in
      if let idx = state.entries.firstIndex(where: {
        $0.diagnosticContext == diagnosticContext
          && $0.markdown.utf8.count == markdown.utf8.count
          && $0.markdown.utf8.elementsEqual(markdown.utf8)
      }) {
        var merged = state.entries.remove(at: idx)
        merged.diagnostics = diagnostics
        if let outlineItems {
          if outlineIncludesPublicRisk || merged.outlineItems == nil {
            merged.outlineItems = outlineItems
            merged.outlineIncludesPublicRisk =
              outlineIncludesPublicRisk || merged.outlineIncludesPublicRisk
          }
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
            outlineItems: outlineItems,
            outlineIncludesPublicRisk: outlineIncludesPublicRisk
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
    let localCache = cache
    let worker = Task.detached(priority: .userInitiated) {
      guard !Task.isCancelled else { return MarkdownEditorAnalysisSnapshot.empty }
      return MarkdownEditorAnalysisService(cache: localCache).makeSnapshot(
        markdown,
        diagnosticContext: diagnosticContext,
        includeOutline: includeOutline,
        includeOutlineNavigation: includeOutlineNavigation
      )
    }
    return await withTaskCancellationHandler {
      let snapshot = await worker.value
      return Task.isCancelled ? .empty : snapshot
    } onCancel: {
      worker.cancel()
    }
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
    if let cached {
      diagnostics = cached.diagnostics
    } else {
      diagnostics = MarkdownInlineDiagnosticService.diagnostics(
        in: markdown,
        context: diagnosticContext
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
          outlineItems: nil,
          outlineIncludesPublicRisk: false
        )
      }
      return MarkdownEditorAnalysisSnapshot(diagnostics: diagnostics, outlineItems: [])
    }

    if let cached,
      let existingOutline = cached.outlineItems,
      !includeOutline || cached.outlineIncludesPublicRisk
    {
      let projectedOutline: [MarkdownOutlineItem]
      if !includeOutline, cached.outlineIncludesPublicRisk {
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
        outlineItems: projectedOutline
      )
    }

    let outlineItems = MarkdownOutlineService().outline(
      in: markdown,
      scansPublicRisk: includeOutline
    )
    cache.recordOutlineScan()
    guard !Task.isCancelled else {
      return MarkdownEditorAnalysisSnapshot(diagnostics: diagnostics, outlineItems: outlineItems)
    }
    cache.store(
      markdown: markdown,
      diagnosticContext: diagnosticContext,
      diagnostics: diagnostics,
      outlineItems: outlineItems,
      outlineIncludesPublicRisk: includeOutline
    )
    return MarkdownEditorAnalysisSnapshot(
      diagnostics: diagnostics,
      outlineItems: outlineItems
    )
  }
}
