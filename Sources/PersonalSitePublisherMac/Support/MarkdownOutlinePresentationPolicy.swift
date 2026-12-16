import CoreGraphics
import Foundation
import PublishingWorkbenchCore

enum MarkdownOutlinePresentationPolicy {
  static let dockMinimumWidth: CGFloat = 780
  static let minimumDockWidth: CGFloat = 220
  static let defaultDockWidth: CGFloat = 280
  static let maximumDockWidth: CGFloat = 400
  static let minimumEditorWidth: CGFloat = 480
  static let resizeHandleWidth: CGFloat = 8

  /// Keep the saved preference separate from this geometry-constrained width.
  static func dockedWidth(
    availableWidth: CGFloat,
    preferredWidth: CGFloat = defaultDockWidth
  ) -> CGFloat {
    guard availableWidth.isFinite else { return minimumDockWidth }
    let upperBound = min(
      maximumDockWidth,
      max(minimumDockWidth, availableWidth - minimumEditorWidth - resizeHandleWidth)
    )
    let preference = preferredWidth.isFinite ? preferredWidth : defaultDockWidth
    return min(upperBound, max(minimumDockWidth, preference))
  }

  static func usesDockedLayout(isPresented: Bool, availableWidth: CGFloat) -> Bool {
    isPresented && availableWidth.isFinite && availableWidth >= dockMinimumWidth
  }

  static func resizedWidth(
    startingWidth: CGFloat,
    translation: CGFloat,
    side: MarkdownOutlineDockSide,
    availableWidth: CGFloat
  ) -> CGFloat {
    let delta = translation.isFinite ? translation : 0
    return dockedWidth(
      availableWidth: availableWidth,
      preferredWidth: startingWidth + (side == .left ? delta : -delta)
    )
  }

  static func activeItemID(
    in items: [MarkdownOutlineItem],
    selectedRange: NSRange
  ) -> String? {
    items.last(where: { $0.headingLocation <= selectedRange.location })?.id
  }

  static func visibleItems(
    _ items: [MarkdownOutlineItem],
    collapsedItemIDs: Set<String>
  ) -> [MarkdownOutlineItem] {
    var collapsedLevel: Int?
    return items.filter { item in
      if let level = collapsedLevel {
        if item.level > level { return false }
        collapsedLevel = nil
      }
      if collapsedItemIDs.contains(item.id) {
        collapsedLevel = item.level
      }
      return true
    }
  }

  /// Carries presentation state across an analysis refresh without relying on
  /// location-based IDs (which intentionally change when text is inserted).
  /// A match is accepted only when its complete ancestor-title path is unique;
  /// this keeps repeated headings conservative rather than collapsing the
  /// wrong section.
  static func remappedCollapsedItemIDs(
    oldItems: [MarkdownOutlineItem],
    newItems: [MarkdownOutlineItem],
    collapsedItemIDs: Set<String>
  ) -> Set<String> {
    guard !collapsedItemIDs.isEmpty, !oldItems.isEmpty, !newItems.isEmpty else { return [] }

    // Count every heading, including expanded siblings that can make a
    // collapsed heading ambiguous. Index each outline once per refresh.
    func matches(in items: [MarkdownOutlineItem]) -> [OutlineMatchKey: (id: String, count: Int)] {
      let paths = ancestorTitlePaths(for: items)
      var index: [OutlineMatchKey: (id: String, count: Int)] = [:]
      index.reserveCapacity(items.count)
      for item in items {
        let id = item.id
        let key = OutlineMatchKey(level: item.level, title: item.title, path: paths[id] ?? [])
        index[key, default: (id, 0)].count += 1
      }
      return index
    }

    let oldMatches = matches(in: oldItems)
    let newMatches = matches(in: newItems)
    var result = Set<String>()
    for (key, old) in oldMatches where old.count == 1 && collapsedItemIDs.contains(old.id) {
      if let updated = newMatches[key], updated.count == 1 { result.insert(updated.id) }
    }
    return result
  }

  private struct OutlineMatchKey: Hashable {
    let level: Int
    let title: String
    let path: [String]
  }

  private static func ancestorTitlePaths(
    for items: [MarkdownOutlineItem]
  ) -> [String: [String]] {
    var stack: [(level: Int, title: String)] = []
    var result: [String: [String]] = [:]
    for item in items {
      while let last = stack.last, last.level >= item.level { stack.removeLast() }
      result[item.id] = stack.map(\.title)
      stack.append((item.level, item.title))
    }
    return result
  }
}

/// Only docked positions are supported; chapter reordering remains independent.
enum MarkdownOutlineDockSide: String {
  case left
  case right
}
