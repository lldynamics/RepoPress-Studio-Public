import CryptoKit
import Foundation
import PublishingKnowledgeCore

/// A generated-content checksum is an edit detector, not an authentication token.
/// Legacy notes have no trustworthy generation baseline and must not be replaced.
enum RSSNoteSyncProtection {
  private static let prefix = "<!-- repopress-rss-generated-sha256: "
  private static let suffix = " -->"

  static func stampedMarkdown(_ markdown: String, title: String, sourceURL: URL?) -> String {
    "\(prefix)\(checksum(markdown, title: title, sourceURL: sourceURL))\(suffix)\n\n\(markdown)"
  }

  static func canReplace(_ note: KnowledgeNote) -> Bool {
    guard let split = splitStamp(note.markdown),
      hasRSSOrigin(split.body)
    else { return false }
    return split.digest == checksum(split.body, title: note.title, sourceURL: note.sourceURL)
  }

  static func hasRSSOrigin(_ markdown: String) -> Bool {
    let body = splitStamp(markdown)?.body ?? markdown
    return body.hasPrefix("<!-- repopress-rss-id: ")
  }

  static func hasArticleMarker(_ marker: String, in markdown: String) -> Bool {
    let body = splitStamp(markdown)?.body ?? markdown
    return body == marker || body.hasPrefix(marker + "\n\n")
  }

  private static func splitStamp(_ markdown: String) -> (digest: String, body: String)? {
    guard markdown.hasPrefix(prefix), let end = markdown.range(of: suffix + "\n\n") else {
      return nil
    }
    let start = markdown.index(markdown.startIndex, offsetBy: prefix.count)
    guard start <= end.lowerBound else { return nil }
    let digest = String(markdown[start..<end.lowerBound])
    guard digest.count == 64, digest.allSatisfy({ "0123456789abcdef".contains($0) }) else {
      return nil
    }
    return (digest, String(markdown[end.upperBound...]))
  }

  private static func checksum(_ markdown: String, title: String, sourceURL: URL?) -> String {
    // Length framing prevents field-boundary collisions without relying on delimiters in user text.
    let fields = [title, sourceURL?.absoluteString ?? "", markdown]
    let framed = fields.map { "\($0.utf8.count):\($0)" }.joined()
    return SHA256.hash(data: Data(framed.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}
