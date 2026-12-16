import Foundation
import PublishingKnowledgeCore
import SwiftUI
import os

extension RSSHighlightColor {
  var swatchColor: Color {
    switch self {
    case .amber:
      WorkbenchAdaptiveColor(
        light: (0.86, 0.62, 0.02),
        dark: (0.98, 0.82, 0.18)
      ).color
    case .emerald:
      WorkbenchAdaptiveColor(
        light: (0.15, 0.62, 0.32),
        dark: (0.28, 0.84, 0.48)
      ).color
    case .sapphire:
      WorkbenchAdaptiveColor(
        light: (0.08, 0.46, 0.88),
        dark: (0.34, 0.68, 1.00)
      ).color
    case .coral:
      WorkbenchAdaptiveColor(
        light: (0.85, 0.22, 0.38),
        dark: (1.00, 0.44, 0.56)
      ).color
    case .violet:
      WorkbenchAdaptiveColor(
        light: (0.56, 0.26, 0.84),
        dark: (0.76, 0.50, 0.98)
      ).color
    }
  }
}

struct RSSArticleHeading: Identifiable, Equatable, Sendable {
  let id: Int
  let level: Int
  let title: String
}

struct RSSArticleTappedImage: Identifiable, Equatable, Sendable {
  var id: String { src }
  let src: String
  let alt: String
}

enum RSSHTMLHeadingImageSupport {
  private static let headingExpression = try? NSRegularExpression(
    pattern: "<h([1-6])(?:\\b[^>]*)?>([\\s\\S]*?)</h\\1>",
    options: [.caseInsensitive]
  )

  static let extraCSS = """
    .rss-cached-image { cursor: zoom-in; }
    .rss-cached-image:focus-visible { outline: 2px solid var(--rss-link, #0a84ff); outline-offset: 2px; }
    mark.rss-find-match { background: color-mix(in srgb, #ffd60a 48%, transparent); color: inherit; border-radius: 3px; padding: 0 2px; }
    mark.rss-find-match.rss-find-active { background: #ff9f0a; color: #111; box-shadow: 0 0 0 1px rgba(255, 159, 10, 0.7); }
    mark.rss-highlight[data-highlight-color="amber"] { background: color-mix(in srgb, #ffd60a 52%, transparent); }
    mark.rss-highlight[data-highlight-color="emerald"] { background: color-mix(in srgb, #30d158 42%, transparent); }
    mark.rss-highlight[data-highlight-color="sapphire"] { background: color-mix(in srgb, #0a84ff 36%, transparent); }
    mark.rss-highlight[data-highlight-color="coral"] { background: color-mix(in srgb, #ff375f 36%, transparent); }
    mark.rss-highlight[data-highlight-color="violet"] { background: color-mix(in srgb, #bf5af2 38%, transparent); }
    mark.rss-highlight.rss-highlight-focused { box-shadow: 0 0 0 2px var(--rss-link, #0a84ff); border-radius: 4px; transition: box-shadow 0.2s ease; }
    @media (prefers-color-scheme: dark) {
      :root[data-reading-theme="system"] { --rss-secondary-foreground: #b8b8c0 !important; }
      :root[data-reading-theme="warmPaper"] {
        --rss-background: #23201b !important;
        --rss-foreground: #ede6d8 !important;
        --rss-secondary-foreground: #bfb6a4 !important;
        --rss-link: #e5a96c !important;
        --rss-code-foreground: #e5dfd3;
        --rss-code-background: #1a1814;
        --rss-code-border: rgba(255, 255, 255, 0.16);
      }
    }
    @media (prefers-contrast: more) {
      :root {
        --rss-background: #ffffff !important;
        --rss-foreground: #111312 !important;
        --rss-secondary-foreground: #333735 !important;
        --rss-link: #0047ab !important;
      }
      :root[data-reading-theme="dark"] {
        --rss-background: #121314 !important;
        --rss-foreground: #f6f7f6 !important;
        --rss-secondary-foreground: #d7ddd9 !important;
        --rss-link: #8cc4ff !important;
      }
    }
    @media (prefers-color-scheme: dark) and (prefers-contrast: more) {
      :root[data-reading-theme="system"], :root[data-reading-theme="warmPaper"] {
        --rss-background: #121314 !important;
        --rss-foreground: #f6f7f6 !important;
        --rss-secondary-foreground: #d7ddd9 !important;
        --rss-link: #8cc4ff !important;
      }
    }
    @media (prefers-reduced-motion: reduce) {
      *, *::before, *::after { transition-duration: 0.001ms !important; animation-duration: 0.001ms !important; scroll-behavior: auto !important; }
    }
    """

  static func extractHeadings(from article: RSSArticle) -> [RSSArticleHeading] {
    let bodyHTML = RSSArticleHTMLRenderer.preferredSanitizedBodyHTML(for: article)
    return extractHeadings(fromSanitizedBody: bodyHTML)
  }

  static func extractHeadings(fromSanitizedBody bodyHTML: String) -> [RSSArticleHeading] {
    guard !bodyHTML.isEmpty, let headingExpression else { return [] }
    let fullRange = NSRange(bodyHTML.startIndex..., in: bodyHTML)
    var headings: [RSSArticleHeading] = []
    headingExpression.enumerateMatches(in: bodyHTML, range: fullRange) { match, _, _ in
      guard let match,
        let levelRange = Range(match.range(at: 1), in: bodyHTML),
        let innerRange = Range(match.range(at: 2), in: bodyHTML),
        let level = Int(bodyHTML[levelRange])
      else { return }
      let rawInner = String(bodyHTML[innerRange])
      let stripped = strippingTagsAndDecodingEntities(rawInner)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let index = headings.count
      guard !stripped.isEmpty else { return }
      headings.append(RSSArticleHeading(id: index, level: level, title: stripped))
    }
    return headings
  }

  private static func strippingTagsAndDecodingEntities(_ source: String) -> String {
    source
      .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
      .replacingOccurrences(of: "&amp;", with: "&")
      .replacingOccurrences(of: "&lt;", with: "<")
      .replacingOccurrences(of: "&gt;", with: ">")
      .replacingOccurrences(of: "&quot;", with: "\"")
      .replacingOccurrences(of: "&#39;", with: "'")
      .replacingOccurrences(of: "&apos;", with: "'")
      .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
  }
}

extension RSSArticleHTMLRenderer {
  final class RSSArticleRenderCache: Sendable {
    static let shared = RSSArticleRenderCache()
    static let defaultCostLimit = 4 * 1024 * 1024

    private struct Entry: Sendable {
      let html: String
      let byteCost: Int
    }

    private struct State: Sendable {
      var retentionEnabled = true
      var cache: [String: Entry] = [:]
      var keys: [String] = []
      var currentCost = 0
    }

    private let costLimit: Int
    private let state: OSAllocatedUnfairLock<State>

    init(costLimit: Int = RSSArticleRenderCache.defaultCostLimit) {
      self.costLimit = max(1, costLimit)
      self.state = OSAllocatedUnfairLock(initialState: State())
    }

    func html(forKey key: String) -> String? {
      state.withLock { state in
        guard let entry = state.cache[key] else { return nil }
        touch(key, in: &state)
        return entry.html
      }
    }

    func setHTML(_ html: String, forKey key: String) {
      state.withLock { state in
        guard state.retentionEnabled else { return }
        let byteCost = html.utf8.count
        if let previous = state.cache.removeValue(forKey: key) {
          state.currentCost -= previous.byteCost
          state.keys.removeAll { $0 == key }
        }
        guard byteCost <= costLimit else {
          return
        }
        while state.currentCost + byteCost > costLimit, let oldest = state.keys.first {
          state.keys.removeFirst()
          if let removed = state.cache.removeValue(forKey: oldest) {
            state.currentCost -= removed.byteCost
          }
        }
        state.keys.append(key)
        state.cache[key] = Entry(html: html, byteCost: byteCost)
        state.currentCost += byteCost
      }
    }

    func invalidate(articleID: String) {
      state.withLock { state in
        let matchingKeys = state.cache.keys.filter { $0.hasPrefix("\(articleID)|") }
        for key in matchingKeys {
          if let removed = state.cache.removeValue(forKey: key) {
            state.currentCost -= removed.byteCost
          }
        }
        state.keys.removeAll { matchingKeys.contains($0) }
      }
    }

    var byteCost: Int {
      state.withLock { $0.currentCost }
    }

    var count: Int {
      state.withLock { $0.cache.count }
    }

    func setCacheRetentionEnabled(_ isEnabled: Bool) {
      state.withLock { state in
        guard state.retentionEnabled != isEnabled else { return }
        state = State(retentionEnabled: isEnabled)
      }
    }

    func clear() {
      state.withLock { state in
        state.cache.removeAll()
        state.keys.removeAll()
        state.currentCost = 0
      }
    }

    private func touch(_ key: String, in state: inout State) {
      state.keys.removeAll { $0 == key }
      state.keys.append(key)
    }
  }
}
