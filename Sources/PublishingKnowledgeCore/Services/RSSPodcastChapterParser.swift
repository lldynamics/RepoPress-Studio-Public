import Foundation

public struct RSSPodcastChapter: Identifiable, Codable, Hashable, Sendable {
  public var id: String { "\(Int(startSeconds.rounded())):\(title)" }
  public var startSeconds: TimeInterval
  public var title: String
  public var url: URL?

  public init(startSeconds: TimeInterval, title: String, url: URL? = nil) {
    self.startSeconds = max(0, startSeconds.isFinite ? startSeconds : 0)
    self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    self.url = url
  }
}

/// Parses podcast chapters from Podcasting 2.0 JSON Chapters, Podlove Simple
/// Chapters XML, and timestamped shownotes text.
public enum RSSPodcastChapterParser {
  public static func parseJSONChapters(_ data: Data) -> [RSSPodcastChapter] {
    struct JSONPayload: Decodable {
      struct Item: Decodable {
        let startTime: Double
        let title: String?
        let url: String?
      }
      let chapters: [Item]
    }
    let payload: JSONPayload
    do {
      payload = try JSONDecoder().decode(JSONPayload.self, from: data)
    } catch {
      return []
    }
    return deduplicatedSorted(
      payload.chapters.compactMap { item in
        guard item.startTime.isFinite, item.startTime >= 0 else { return nil }
        let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else { return nil }
        let link = item.url.flatMap { URL(string: $0) }
        return RSSPodcastChapter(startSeconds: item.startTime, title: title, url: link)
      }
    )
  }

  public static func parsePodloveXML(_ xml: String) -> [RSSPodcastChapter] {
    let tagRegex: NSRegularExpression
    do {
      tagRegex = try NSRegularExpression(
        pattern: #"<(?:psc:)?chapter\b([^>]+)/?>"#,
        options: [.caseInsensitive]
      )
    } catch {
      return []
    }
    let ns = xml as NSString
    var chapters: [RSSPodcastChapter] = []
    for match in tagRegex.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
      guard match.numberOfRanges > 1 else { continue }
      let attrs = ns.substring(with: match.range(at: 1))
      guard let rawStart = attributeValue(named: "start", in: attrs),
        let seconds = parseTimestampSeconds(rawStart),
        let title = attributeValue(named: "title", in: attrs),
        !title.isEmpty
      else { continue }
      let href = attributeValue(named: "href", in: attrs).flatMap { URL(string: $0) }
      chapters.append(RSSPodcastChapter(startSeconds: seconds, title: title, url: href))
    }
    return deduplicatedSorted(chapters)
  }

  public static func parseShownotes(_ rawTextOrHTML: String) -> [RSSPodcastChapter] {
    let normalized = stripHTMLPreservingLines(rawTextOrHTML)
    let regex: NSRegularExpression
    do {
      regex = try NSRegularExpression(
        pattern:
          #"^[\s\-\*\•]*[\[\(]?(\d{1,2}:\d{2}(?::\d{2})?)[\]\)]?\s*(?:[-–—:：|·]\s*)?(.+?)\s*$"#
      )
    } catch {
      return []
    }

    var chapters: [RSSPodcastChapter] = []
    for rawLine in normalized.components(separatedBy: .newlines) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty else { continue }
      let nsLine = line as NSString
      guard
        let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)),
        match.numberOfRanges >= 3
      else { continue }
      let timeToken = nsLine.substring(with: match.range(at: 1))
      let rawTitle = nsLine.substring(with: match.range(at: 2))
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard let seconds = parseTimestampSeconds(timeToken),
        !rawTitle.isEmpty,
        rawTitle.count <= 200
      else { continue }
      chapters.append(RSSPodcastChapter(startSeconds: seconds, title: rawTitle))
    }
    return deduplicatedSorted(chapters)
  }

  public static func parseTimestampSeconds(_ raw: String) -> TimeInterval? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = trimmed.split(separator: ":")
    guard parts.count == 2 || parts.count == 3 else { return nil }
    let secondsString = String(parts[parts.count - 1])
    guard let seconds = Double(secondsString), seconds >= 0, seconds < 60 else { return nil }
    if parts.count == 2 {
      guard let minutes = Int(parts[0]), minutes >= 0 else { return nil }
      return TimeInterval(minutes * 60) + seconds
    }
    guard let hours = Int(parts[0]), hours >= 0,
      let minutes = Int(parts[1]), minutes >= 0, minutes < 60
    else { return nil }
    return TimeInterval(hours * 3600 + minutes * 60) + seconds
  }

  private static func attributeValue(named name: String, in attrs: String) -> String? {
    let pattern =
      #"\b"# + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*["']([^"']+)["']"#
    let regex: NSRegularExpression
    do {
      regex = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    } catch {
      return nil
    }
    let ns = attrs as NSString
    guard let match = regex.firstMatch(in: attrs, range: NSRange(location: 0, length: ns.length)),
      match.numberOfRanges > 1
    else { return nil }
    return ns.substring(with: match.range(at: 1))
      .replacingOccurrences(of: "&amp;", with: "&")
      .replacingOccurrences(of: "&quot;", with: "\"")
      .replacingOccurrences(of: "&lt;", with: "<")
      .replacingOccurrences(of: "&gt;", with: ">")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func stripHTMLPreservingLines(_ raw: String) -> String {
    guard raw.contains("<") else { return raw }
    var text = raw
    let lineBreakTags = [
      #"(?i)<br\s*/?>"#, #"(?i)</p>"#, #"(?i)</li>"#, #"(?i)</div>"#, #"(?i)</h[1-6]>"#,
    ]
    for pattern in lineBreakTags {
      text = text.replacingOccurrences(of: pattern, with: "\n", options: .regularExpression)
    }
    text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    return
      text
      .replacingOccurrences(of: "&nbsp;", with: " ")
      .replacingOccurrences(of: "&amp;", with: "&")
      .replacingOccurrences(of: "&lt;", with: "<")
      .replacingOccurrences(of: "&gt;", with: ">")
      .replacingOccurrences(of: "&quot;", with: "\"")
  }

  private static func deduplicatedSorted(_ chapters: [RSSPodcastChapter]) -> [RSSPodcastChapter] {
    var seenSeconds = Set<Int>()
    return
      chapters
      .sorted { $0.startSeconds < $1.startSeconds }
      .filter { seenSeconds.insert(Int($0.startSeconds.rounded())).inserted }
  }
}
