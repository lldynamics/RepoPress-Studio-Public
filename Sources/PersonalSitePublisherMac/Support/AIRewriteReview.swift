import Foundation
import PublishingMarkdownCore

/// Compares literal values in two Markdown fragments. No model request, URL
/// resolution or factual inference is involved. Keep occurrences in source
/// order so a swap or the loss of a duplicate still prompts a review.
struct AIRewriteReview: Equatable, Sendable {
  let before: String
  let after: String

  enum Kind: CaseIterable, Sendable {
    case date, quantity, link, image, code
  }

  struct Change: Equatable, Sendable {
    let kind: Kind
    let removed: [String]
    let added: [String]
  }

  // Keep large Markdown scans off the main actor and inherit task cancellation.
  nonisolated func changes() async -> [Change] {
    guard before != after, !Task.isCancelled else { return [] }
    let original = Self.values(in: before)
    guard !Task.isCancelled else { return [] }
    let proposed = Self.values(in: after)
    guard !Task.isCancelled else { return [] }
    return Kind.allCases.compactMap { kind in
      let old = original[kind, default: []]
      let new = proposed[kind, default: []]
      guard old != new else { return nil }

      // Trim shared ends first. For very large replacements present the
      // affected span instead of computing a quadratic collection diff.
      let prefix = zip(old, new).prefix(while: ==).count
      var left = old.dropFirst(prefix)
      var right = new.dropFirst(prefix)
      while let previous = left.last, previous == right.last {
        left = left.dropLast()
        right = right.dropLast()
      }
      if left.count + right.count > 512 {
        return Change(kind: kind, removed: Array(left), added: Array(right))
      }
      let delta = right.difference(from: left)
      let removed = delta.removals.compactMap { change -> String? in
        if case .remove(_, let value, _) = change { return value }
        return nil
      }
      let added = delta.insertions.compactMap { change -> String? in
        if case .insert(_, let value, _) = change { return value }
        return nil
      }
      // When values moved, showing the same value twice would conceal the swap.
      if !Set(removed).isDisjoint(with: added) {
        return Change(kind: kind, removed: Array(left), added: Array(right))
      }
      return Change(kind: kind, removed: removed, added: added)
    }
  }

  // Order matters. A URL or image path containing digits should appear once,
  // as a destination. Link text and optional titles are not destinations.
  private static let token = try? NSRegularExpression(
    pattern: #"""
      (?ix)
      (!?) \[ ([^\[\]\r\n]*) \] (?: \( [\t\x20]* | :[\t\x20]+ )
        ( <[^>\r\n]+> | (?: [^\s()<>\\] | \\. | \([^()\s]*\) )+ )
      | ( https?:// [^\s<>"'\[\]，。！？；、（）]+ )
      | ( (?<![\w./-]) (?:\.{0,2}/|[\w-]+/) [^\s<>\[\]，。！？；、（）]*?
            \.(?:png|jpe?g|gif|webp|svg|avif|heic|heif) \b )
      | ( \d{4} (?: [-/]\d{1,2}[-/]\d{1,2}
            | [\t\x20]*年 (?: [\t\x20]*\d{1,2}[\t\x20]*月 (?: [\t\x20]*\d{1,2}[\t\x20]*[日号] )? )? ) )
      | ( [+−-]? \d+ (?: ,\d{3} )* (?: \.\d+ )* (?:e[+−-]?\d+)?
            (?: [\t\x20]* (?: [kmgtp]?i?b(?:/s)? | [kmgt]?hz | [cmun]?m(?:²|³)? | [km]?g
              | ms | [sh] | °[cf] | ℃ | [%％‰] | 万元 | 亿元 | 元 | 万 | 亿 | 毫秒 | 秒
              | 小时 | 分钟 | 公里 | 米 | 千克 | 公斤 | 克 | 岁 | 个 | 次 | 篇 | 天 | 倍 | 折 )
            (?![a-z]) )? )
      """#)

  private static func values(in text: String) -> [Kind: [String]] {
    let source = text as NSString
    var values: [Kind: [String]] = [:]
    func scan(_ range: NSRange) {
      guard range.length > 0 else { return }
      token?.enumerateMatches(in: text, range: range) { match, _, stop in
        if Task.isCancelled {
          stop.pointee = true
          return
        }
        guard let match else { return }
        func capture(_ index: Int) -> String? {
          let range = match.range(at: index)
          return range.location == NSNotFound ? nil : source.substring(with: range)
        }
        if let destination = capture(3) {
          // A link label can itself carry a date or an amount. Its capture
          // excludes brackets, so at most one nested scan is possible.
          scan(match.range(at: 2))
          let target =
            destination.hasPrefix("<") ? String(destination.dropFirst().dropLast()) : destination
          values[capture(1) == "!" ? .image : .link, default: []].append(target)
        } else if let url = capture(4) {
          values[.link, default: []].append(
            url.trimmingCharacters(in: CharacterSet(charactersIn: ".,;!?")))
        } else if let image = capture(5) {
          values[.image, default: []].append(image)
        } else if let date = capture(6) {
          values[.date, default: []].append(date)
        } else if let quantity = capture(7) {
          values[.quantity, default: []].append(quantity)
        }
      }
    }

    var offset = 0
    for range in MarkdownCodeRangeScanner.scan(text).allRanges {
      guard !Task.isCancelled else { return [:] }
      scan(NSRange(location: offset, length: range.location - offset))
      let code = source.substring(with: range).trimmingCharacters(in: .newlines)
      values[.code, default: []].append(code)
      offset = NSMaxRange(range)
    }
    scan(NSRange(location: offset, length: source.length - offset))
    return values
  }
}
