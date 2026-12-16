import Foundation
import PublishingMarkdownCore

/// Both passes merge against the same immutable, tree-backed snapshot.
struct MarkdownSyntaxHighlightRequest: Sendable {
  let parser: MarkdownSyntaxHighlightParser
  let text: String
  let revision: UInt64
  let bodyUTF16Offset: Int
  let plan: MarkdownSyntaxHighlightPlan
  let edit: MarkdownSyntaxHighlightEdit?
  let previousSnapshot: MarkdownSyntaxHighlightSnapshot?

  var delay: TimeInterval {
    MarkdownSyntaxHighlightSchedulingPolicy.delay(
      for: plan, documentUTF16Length: (text as NSString).length)
  }

  func canPreview(beforeUpdatingTreeAt treeRevision: UInt64?) -> Bool {
    guard let edit, let treeRevision, edit.previousRevision == treeRevision,
      (text as NSString).length >= 100_000,
      delay == MarkdownSyntaxHighlightSchedulingPolicy.localEditDelay
    else { return false }
    // A partial snapshot could cause a second viewport request while the
    // final pass is pending. Keep those requests on the synchronized path.
    return previousSnapshot?.range
      == NSRange(location: 0, length: (edit.previousText as NSString).length)
  }

  func compute(synchronizesTree: Bool) async -> MarkdownSyntaxHighlightComputation? {
    let resolvedPlan = MarkdownSyntaxHighlightRangeService.resolvingCodeBlockRanges(
      in: text,
      plan: plan
    )
    guard !Task.isCancelled else { return nil }
    guard
      let parsedSnapshot = await parser.snapshot(
        in: text,
        range: resolvedPlan.range,
        revision: revision,
        edit: synchronizesTree ? edit : nil,
        mode: synchronizesTree ? .synchronized : .lightweight,
        knownCodeBlockRanges: resolvedPlan.codeBlockRanges
      )
    else {
      return nil
    }
    let snapshot = MarkdownSyntaxHighlightSnapshot(
      range: parsedSnapshot.range,
      runs: parsedSnapshot.runs.filter { run in
        run.style != .html || run.range.location >= bodyUTF16Offset
      }
    )
    guard !Task.isCancelled else { return nil }
    let mergedResult = MarkdownSyntaxSnapshotMerger.merge(
      current: snapshot,
      previous: previousSnapshot,
      previousText: edit?.previousText,
      replacedRange: edit?.replacedRange,
      currentText: text
    )
    guard !Task.isCancelled else { return nil }
    let parserMetrics = await parser.metrics()
    return MarkdownSyntaxHighlightComputation(
      text: text,
      revision: revision,
      plan: resolvedPlan,
      snapshot: mergedResult.snapshot,
      runIndex: mergedResult.runIndex,
      synchronizedTree: synchronizesTree,
      parserMetrics: parserMetrics
    )
  }
}

private struct MarkdownSyntaxSnapshotMergeResult: Sendable {
  let snapshot: MarkdownSyntaxHighlightSnapshot
  let runIndex: MarkdownSyntaxHighlightRunIndex
}

private enum MarkdownSyntaxSnapshotMerger {
  static func merge(
    current: MarkdownSyntaxHighlightSnapshot,
    previous: MarkdownSyntaxHighlightSnapshot?,
    previousText: String?,
    replacedRange: NSRange?,
    currentText: String
  ) -> MarkdownSyntaxSnapshotMergeResult {
    guard let previous,
      let previousText,
      let replacedRange,
      contains(replacedRange, in: previous.range)
    else {
      return MarkdownSyntaxSnapshotMergeResult(
        snapshot: current,
        runIndex: MarkdownSyntaxHighlightRunIndex(runs: current.runs)
      )
    }

    let previousLength = (previousText as NSString).length
    let currentLength = (currentText as NSString).length
    guard contains(replacedRange, in: NSRange(location: 0, length: previousLength)) else {
      return MarkdownSyntaxSnapshotMergeResult(
        snapshot: current,
        runIndex: MarkdownSyntaxHighlightRunIndex(runs: current.runs)
      )
    }
    let insertedLength = currentLength - (previousLength - replacedRange.length)
    guard insertedLength >= 0 else {
      return MarkdownSyntaxSnapshotMergeResult(
        snapshot: current,
        runIndex: MarkdownSyntaxHighlightRunIndex(runs: current.runs)
      )
    }
    let delta = insertedLength - replacedRange.length
    let oldEditEnd = NSMaxRange(replacedRange)

    let retainedRuns = previous.runs.compactMap { run -> MarkdownSyntaxHighlightRun? in
      let transformedRange: NSRange
      if NSMaxRange(run.range) <= replacedRange.location {
        transformedRange = run.range
      } else if run.range.location >= oldEditEnd {
        transformedRange = NSRange(
          location: run.range.location + delta,
          length: run.range.length
        )
      } else {
        return nil
      }
      guard transformedRange.location >= 0,
        NSMaxRange(transformedRange) <= currentLength,
        NSIntersectionRange(transformedRange, current.range).length == 0
      else {
        return nil
      }
      return MarkdownSyntaxHighlightRun(style: run.style, range: transformedRange)
    }

    let transformedPreviousRange = NSRange(
      location: min(previous.range.location, currentLength),
      length: min(
        currentLength - min(previous.range.location, currentLength),
        max(0, previous.range.length + delta)
      )
    )
    let mergedRange = NSUnionRange(transformedPreviousRange, current.range)
    let mergedRuns = (retainedRuns + current.runs).sorted { lhs, rhs in
      if lhs.range.location == rhs.range.location {
        return lhs.range.length < rhs.range.length
      }
      return lhs.range.location < rhs.range.location
    }
    return MarkdownSyntaxSnapshotMergeResult(
      snapshot: MarkdownSyntaxHighlightSnapshot(range: mergedRange, runs: mergedRuns),
      runIndex: MarkdownSyntaxHighlightRunIndex(locationSortedRuns: mergedRuns)
    )
  }

  private static func contains(_ inner: NSRange, in outer: NSRange) -> Bool {
    inner.location != NSNotFound
      && outer.location != NSNotFound
      && inner.location >= outer.location
      && NSMaxRange(inner) <= NSMaxRange(outer)
  }
}
