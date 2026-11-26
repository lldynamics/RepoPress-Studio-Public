import Foundation

public struct MarkdownScrollHeadingAnchor: Equatable, Sendable {
  public let line: Int
  public let level: Int

  public init(line: Int, level: Int) {
    self.line = max(1, line)
    self.level = min(max(1, level), 6)
  }
}

public struct MarkdownScrollDocumentIndex: Equatable, Sendable {
  public let totalLines: Int
  public let headings: [MarkdownScrollHeadingAnchor]

  public init(totalLines: Int, headings: [MarkdownScrollHeadingAnchor]) {
    self.totalLines = max(1, totalLines)
    self.headings = headings
  }

  public init(markdown: String) {
    guard !markdown.isEmpty else {
      self.totalLines = 1
      self.headings = []
      return
    }
    let ns = markdown as NSString
    var lineNumber = 1
    var location = 0
    var activeFence: (marker: unichar, count: Int)?
    var anchors: [MarkdownScrollHeadingAnchor] = []

    while location < ns.length {
      let lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
      var contentEnd = NSMaxRange(lineRange)
      while contentEnd > lineRange.location {
        let ch = ns.character(at: contentEnd - 1)
        if ch == 10 || ch == 13 { contentEnd -= 1 } else { break }
      }
      var cursor = lineRange.location
      var leadingSpaces = 0
      while cursor < contentEnd, leadingSpaces < 4, ns.character(at: cursor) == 32 {
        leadingSpaces += 1
        cursor += 1
      }
      if leadingSpaces < 4, cursor < contentEnd {
        let ch = ns.character(at: cursor)
        if ch == 96 || ch == 126 {
          var markerCount = 0
          var scan = cursor
          while scan < contentEnd, ns.character(at: scan) == ch {
            markerCount += 1
            scan += 1
          }
          if markerCount >= 3 {
            if let fence = activeFence {
              if fence.marker == ch, markerCount >= fence.count,
                Self.isWhitespaceOnly(in: ns, from: scan, to: contentEnd)
              {
                activeFence = nil
              }
            } else if ch != 96 || !Self.containsBacktick(in: ns, from: scan, to: contentEnd) {
              activeFence = (ch, markerCount)
            }
          }
        } else if activeFence == nil, ch == 35 {
          var level = 0
          var scan = cursor
          while scan < contentEnd, ns.character(at: scan) == 35, level < 7 {
            level += 1
            scan += 1
          }
          if (1...6).contains(level),
            scan < contentEnd,
            ns.character(at: scan) == 32 || ns.character(at: scan) == 9
          {
            anchors.append(MarkdownScrollHeadingAnchor(line: lineNumber, level: level))
          }
        }
      }
      location = NSMaxRange(lineRange)
      if location < ns.length {
        lineNumber += 1
      } else if contentEnd < location {
        lineNumber += 1
      }
    }
    self.totalLines = max(1, lineNumber)
    self.headings = anchors
  }

  private static func isWhitespaceOnly(in ns: NSString, from start: Int, to end: Int) -> Bool {
    var idx = start
    while idx < end {
      let c = ns.character(at: idx)
      if c != 32 && c != 9 { return false }
      idx += 1
    }
    return true
  }

  private static func containsBacktick(in ns: NSString, from start: Int, to end: Int) -> Bool {
    var idx = start
    while idx < end {
      if ns.character(at: idx) == 96 { return true }
      idx += 1
    }
    return false
  }
}

public struct MarkdownPeerScrollTarget: Equatable, Sendable {
  public let sourceLine: Int?
  public let progress: Double

  public init(sourceLine: Int?, progress: Double) {
    self.sourceLine = sourceLine
    self.progress = progress
  }
}

public struct MarkdownScrollSynchronizationService: Sendable {
  public init() {}

  public func progress(
    contentOffset: Double,
    viewportLength: Double,
    contentLength: Double
  ) -> Double {
    let scrollableLength = max(0, contentLength - viewportLength)
    guard scrollableLength > 0 else { return 0 }
    return clamped(contentOffset / scrollableLength)
  }

  public func contentOffset(
    progress: Double,
    viewportLength: Double,
    contentLength: Double
  ) -> Double {
    clamped(progress) * max(0, contentLength - viewportLength)
  }

  /// Maps a scroll position from `sourceIndex` to `targetIndex` using piecewise-linear
  /// heading/section anchor interpolation, preserving exact `0` and `1` scroll bounds.
  public func mapPeerScroll(
    sourcePositionLine: Int?,
    sourceProgress: Double,
    sourceIndex: MarkdownScrollDocumentIndex,
    targetIndex: MarkdownScrollDocumentIndex
  ) -> MarkdownPeerScrollTarget {
    let safeProgress = clamped(sourceProgress)
    if safeProgress <= 0.002 {
      return MarkdownPeerScrollTarget(sourceLine: nil, progress: 0)
    }
    if safeProgress >= 0.998 {
      return MarkdownPeerScrollTarget(sourceLine: nil, progress: 1)
    }

    let pairs = pairedAnchors(source: sourceIndex, target: targetIndex)
    guard pairs.count >= 3 else {
      return MarkdownPeerScrollTarget(sourceLine: nil, progress: safeProgress)
    }

    let effectiveSourceLine: Double
    if let sourcePositionLine, sourcePositionLine > 0 {
      effectiveSourceLine = Double(min(max(1, sourcePositionLine), sourceIndex.totalLines))
    } else {
      effectiveSourceLine = 1.0 + safeProgress * Double(max(0, sourceIndex.totalLines - 1))
    }

    var segmentIndex = 0
    for idx in 0..<(pairs.count - 1) {
      if effectiveSourceLine >= Double(pairs[idx].source)
        && effectiveSourceLine <= Double(pairs[idx + 1].source)
      {
        segmentIndex = idx
        break
      }
    }
    let startPair = pairs[segmentIndex]
    let endPair = pairs[min(segmentIndex + 1, pairs.count - 1)]
    let sourceSpan = Double(max(1, endPair.source - startPair.source))
    let localFraction = min(
      max((effectiveSourceLine - Double(startPair.source)) / sourceSpan, 0), 1)
    let interpolatedTargetLine =
      Double(startPair.target) + localFraction * Double(endPair.target - startPair.target)
    let clampedTargetLine = min(
      max(1, Int(interpolatedTargetLine.rounded())),
      targetIndex.totalLines
    )
    let targetProgress =
      targetIndex.totalLines > 1
      ? clamped((interpolatedTargetLine - 1.0) / Double(targetIndex.totalLines - 1))
      : safeProgress
    return MarkdownPeerScrollTarget(
      sourceLine: clampedTargetLine,
      progress: targetProgress
    )
  }

  private func pairedAnchors(
    source: MarkdownScrollDocumentIndex,
    target: MarkdownScrollDocumentIndex
  ) -> [(source: Int, target: Int)] {
    guard !source.headings.isEmpty, !target.headings.isEmpty else {
      return [(1, 1), (source.totalLines, target.totalLines)]
    }

    var matched: [(source: Int, target: Int)] = [(1, 1)]
    let minLevel = min(
      source.headings.map(\.level).min() ?? 1,
      target.headings.map(\.level).min() ?? 1
    )
    let sourceTop = source.headings.filter { $0.level == minLevel }
    let targetTop = target.headings.filter { $0.level == minLevel }

    // Prefer top-level chapter pairing + intra-chapter subheading pairing when top counts match,
    // otherwise pair ordinal headings monotonically.
    let rawPairs: [(MarkdownScrollHeadingAnchor, MarkdownScrollHeadingAnchor)]
    if !sourceTop.isEmpty, sourceTop.count == targetTop.count,
      source.headings.count != target.headings.count
    {
      rawPairs = Array(zip(sourceTop, targetTop))
    } else {
      rawPairs = Array(zip(source.headings, target.headings))
    }

    for (s, t) in rawPairs {
      let last = matched[matched.count - 1]
      if s.line > last.source, t.line > last.target,
        s.line < source.totalLines, t.line < target.totalLines
      {
        matched.append((s.line, t.line))
      } else if s.line == 1, t.line == 1 {
        continue
      }
    }

    let last = matched[matched.count - 1]
    if source.totalLines > last.source || target.totalLines > last.target {
      matched.append((max(last.source, source.totalLines), max(last.target, target.totalLines)))
    }
    return matched
  }

  private func clamped(_ value: Double) -> Double {
    min(max(value.isFinite ? value : 0, 0), 1)
  }
}
