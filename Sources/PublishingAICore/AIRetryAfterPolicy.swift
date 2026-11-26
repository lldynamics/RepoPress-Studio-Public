import Foundation
import PublishingCoreSupport

/// Retry hints are untrusted metadata until they are consumed for display or
/// scheduling. Keep unsupported hints distinct from absent hints so discarding
/// a bad duration never authorizes an automatic replay of a provider request.
enum AIRetryAfterPolicy {
  // The existing localized whole-second format uses a signed 32-bit %d.
  // This also keeps Date arithmetic and nanosecond scheduling representable.
  static func usableDelay(_ seconds: TimeInterval?) -> TimeInterval? {
    guard let seconds, seconds.isFinite, seconds >= 0,
      seconds <= TimeInterval(Int32.max)
    else {
      return nil
    }
    return seconds
  }

  static func durationText(_ seconds: TimeInterval) -> String {
    if seconds < 1 {
      return CoreL10n.format("%.1f 秒", seconds)
    }
    if let wholeSeconds = Int32(exactly: ceil(seconds)) {
      return CoreL10n.format("%d 秒", wholeSeconds)
    }
    // Public timeout errors can also be constructed with arbitrary values.
    // Floating-point formatting is total and does not perform a trapping cast.
    return CoreL10n.format("%.1f 秒", seconds)
  }
}
