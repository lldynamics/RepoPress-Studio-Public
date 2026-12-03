import Foundation

public enum RSSDateParser {
  public static func parse(_ value: String) -> Date? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let fractionalISO8601 = ISO8601DateFormatter()
    fractionalISO8601.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractionalISO8601.date(from: trimmed) { return date }

    let iso8601 = ISO8601DateFormatter()
    iso8601.formatOptions = [.withInternetDateTime]
    if let date = iso8601.date(from: trimmed) { return date }

    let formats = [
      "EEE, dd MMM yyyy HH:mm:ss Z",
      "EEE, dd MMM yyyy HH:mm:ss zzz",
      "EEE, d MMM yyyy HH:mm:ss Z",
      "EEE, d MMM yyyy HH:mm:ss zzz",
      "EEE, dd MMM yyyy HH:mm Z",
      "EEE, dd MMM yyyy HH:mm zzz",
      "EEE, dd MMM yy HH:mm:ss Z",
      "EEE, d MMM yy HH:mm:ss Z",
      "dd MMM yyyy HH:mm:ss Z",
      "dd MMM yyyy HH:mm:ss zzz",
      "yyyy-MM-dd'T'HH:mm:ssZZZZZ",
      "yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ",
      "yyyy-MM-dd'T'HH:mm:ss",
      "yyyy-MM-dd HH:mm:ss Z",
      "yyyy-MM-dd HH:mm:ss zzz",
      "yyyy-MM-dd HH:mm:ss",
      "yyyy-MM-dd HH:mm",
      "yyyy-MM-dd",
      "yyyy/MM/dd HH:mm:ss",
      "yyyy/MM/dd",
      "yyyy年M月d日 HH:mm:ss",
      "yyyy年M月d日 HH:mm",
      "yyyy年M月d日",
    ]
    let utc = TimeZone(secondsFromGMT: 0)
    let posix = Locale(identifier: "en_US_POSIX")
    for format in formats {
      let formatter = DateFormatter()
      formatter.locale = posix
      formatter.timeZone = utc
      formatter.dateFormat = format
      if let date = formatter.date(from: trimmed) {
        return date
      }
    }
    return nil
  }

  public static func parseDurationSeconds(_ value: String) -> TimeInterval? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let directSeconds = TimeInterval(trimmed), directSeconds.isFinite, directSeconds > 0 {
      return directSeconds
    }
    let rawParts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
    let parts = rawParts.compactMap { Double($0) }
    guard !parts.isEmpty,
      parts.count == rawParts.count,
      parts.allSatisfy({ $0.isFinite && $0 >= 0 })
    else { return nil }
    let total: TimeInterval
    switch parts.count {
    case 2:
      total = parts[0] * 60 + parts[1]
    case 3:
      total = parts[0] * 3_600 + parts[1] * 60 + parts[2]
    default:
      return nil
    }
    return total.isFinite && total > 0 ? total : nil
  }
}
