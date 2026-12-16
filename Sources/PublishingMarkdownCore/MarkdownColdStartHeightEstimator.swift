import CoreGraphics
import Foundation

/// Estimates cold-start scrollable height for ultra-long Markdown documents
/// (`>= 64,000` UTF-16 code units, e.g. 500k UTF-16 manuscripts) with a
/// bounded UTF-16 buffer, without forcing TextKit 2 to lay out the entire
/// document synchronously on mount.
public enum MarkdownColdStartHeightEstimator {
  public static let thresholdUTF16Length = 64_000
  public static let calibrationSampleUTF16Length = 4_096

  public struct Metrics: Equatable, Sendable {
    public let utf16Length: Int
    public let physicalLineCount: Int
    public let estimatedWrappedLineCount: Int

    public init(utf16Length: Int, physicalLineCount: Int, estimatedWrappedLineCount: Int) {
      self.utf16Length = utf16Length
      self.physicalLineCount = physicalLineCount
      self.estimatedWrappedLineCount = estimatedWrappedLineCount
    }
  }

  public static func scanMetrics(
    in source: NSString,
    range: NSRange? = nil,
    columnsPerWrappedLine: Int
  ) -> Metrics {
    let targetRange = range ?? NSRange(location: 0, length: source.length)
    guard targetRange.length > 0, NSMaxRange(targetRange) <= source.length else {
      return Metrics(utf16Length: 0, physicalLineCount: 1, estimatedWrappedLineCount: 1)
    }
    let wrapColumns = max(16, columnsPerWrappedLine)
    var physicalLines = 1
    var wrappedLines = 0
    var currentColumns = 0

    let end = NSMaxRange(targetRange)
    withUnsafeTemporaryAllocation(of: unichar.self, capacity: min(targetRange.length, 4_096)) {
      buffer in
      guard let pointer = buffer.baseAddress else { return }
      var offset = targetRange.location
      while offset < end {
        let count = min(buffer.count, end - offset)
        source.getCharacters(pointer, range: NSRange(location: offset, length: count))
        var index = 0
        while index < count {
          let unit = pointer[index]
          index += 1
          if unit == 10 {
            physicalLines += 1
            wrappedLines += max(1, (currentColumns + wrapColumns - 1) / wrapColumns)
            currentColumns = 0
          } else if unit != 13 {
            // CJK & full-width characters occupy ~2 narrow columns.
            currentColumns += unit >= 0x2E80 ? 2 : 1
          }
        }
        offset += count
      }
    }
    wrappedLines += max(1, (currentColumns + wrapColumns - 1) / wrapColumns)
    return Metrics(
      utf16Length: targetRange.length,
      physicalLineCount: physicalLines,
      estimatedWrappedLineCount: max(physicalLines, wrappedLines)
    )
  }

  public static func estimatedDocumentHeight(
    in source: NSString,
    containerWidth: CGFloat,
    fontSize: CGFloat,
    lineSpacing: CGFloat,
    verticalInset: CGFloat,
    calibratedSampleRange: NSRange? = nil,
    calibratedSampleHeight: CGFloat? = nil
  ) -> CGFloat {
    let safeFontSize = max(11, fontSize)
    let usableWidth = max(120, containerWidth - 10)
    let narrowAdvance = max(5.5, safeFontSize * 0.54)
    let columnsPerLine = max(18, Int((usableWidth / narrowAdvance).rounded(.down)))
    let totalMetrics = scanMetrics(in: source, columnsPerWrappedLine: columnsPerLine)

    let fallbackLineHeight = safeFontSize * 1.38 + max(0, lineSpacing)
    let effectiveLineHeight: CGFloat
    if let sampleRange = calibratedSampleRange,
      let sampleHeight = calibratedSampleHeight,
      sampleRange.length >= 256,
      sampleHeight > fallbackLineHeight * 2
    {
      let sampleMetrics = scanMetrics(
        in: source,
        range: sampleRange,
        columnsPerWrappedLine: columnsPerLine
      )
      let empirical = sampleHeight / CGFloat(max(1, sampleMetrics.estimatedWrappedLineCount))
      effectiveLineHeight = min(
        max(empirical, fallbackLineHeight * 0.75),
        fallbackLineHeight * 1.85
      )
    } else {
      effectiveLineHeight = fallbackLineHeight
    }

    return CGFloat(totalMetrics.estimatedWrappedLineCount) * effectiveLineHeight + verticalInset * 2
  }
}
