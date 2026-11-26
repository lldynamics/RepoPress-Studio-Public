import Foundation

/// Search navigation is local to this Settings view, separate from saved preferences.
struct SettingsSearchSession {
  private(set) var query = ""
  private(set) var isShowingResults = true
  private(set) var highlight: SettingsSearchHighlight?
  private(set) var presentedHighlightID: UUID?
  private(set) var selectedResultID: String?

  enum ResultDirection {
    case previous
    case next
  }

  var presentedHighlight: SettingsSearchHighlight? {
    highlight?.id == presentedHighlightID ? highlight : nil
  }

  var canReturnToResults: Bool {
    !isShowingResults && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var sidebarQuery: String { isShowingResults ? query : "" }

  private var hasActiveQuery: Bool {
    isShowingResults && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  mutating func updateQuery(_ query: String) {
    self.query = query
    selectedResultID = nil
    showResults()
  }

  /// Resolve against the current visible results on every key press, rather
  /// than retaining an item that a query or module-visibility change removed.
  func resultToOpen(in results: [SettingsSearchItem]) -> SettingsSearchItem? {
    guard hasActiveQuery else { return nil }
    return results.first { $0.id == selectedResultID } ?? results.first
  }

  @discardableResult
  mutating func moveResultSelection(
    _ direction: ResultDirection, in results: [SettingsSearchItem]
  ) -> Bool {
    guard hasActiveQuery, !results.isEmpty else {
      selectedResultID = nil
      return false
    }
    let index: Int
    if let currentIndex = results.firstIndex(where: { $0.id == selectedResultID }) {
      switch direction {
      case .previous: index = max(0, currentIndex - 1)
      case .next: index = min(results.count - 1, currentIndex + 1)
      }
    } else {
      index = direction == .next ? 0 : results.count - 1
    }
    selectedResultID = results[index].id
    return true
  }

  mutating func reconcileResults(_ results: [SettingsSearchItem]) {
    if !hasActiveQuery || !results.contains(where: { $0.id == selectedResultID }) {
      selectedResultID = nil
    }
  }

  mutating func open(_ item: SettingsSearchItem) {
    selectedResultID = item.id
    isShowingResults = false
    highlight = SettingsSearchHighlight(
      subsection: item.subsection,
      control: item.control
    )
    presentedHighlightID = nil
  }

  mutating func showResults() {
    isShowingResults = true
    highlight = nil
    presentedHighlightID = nil
  }

  /// The timeout starts after the matching scroll finishes, not while a lazy
  /// Form is still realizing the selected row.
  mutating func presentHighlight(id: UUID) {
    guard highlight?.id == id else { return }
    presentedHighlightID = id
  }

  mutating func dismissHighlight(id: UUID? = nil) {
    guard id == nil || highlight?.id == id else { return }
    highlight = nil
    presentedHighlightID = nil
  }
}

struct SettingsSearchHighlight: Equatable, Identifiable {
  let id = UUID()
  let subsection: SettingsSubsection
  var control: SettingsControl? = nil

  /// Intersect the target section with the detail viewport so the cue follows
  /// native scrolling and never draws over the page header or adjacent panes.
  func visibleFrame(
    anchorFrames: [SettingsSubsection: CGRect],
    controlFrames: [SettingsControl: CGRect] = [:],
    viewport: CGRect
  ) -> CGRect? {
    if let control {
      guard control.subsection == subsection,
        let frame = controlFrames[control], frame.width > 0, frame.height > 0
      else { return nil }
      let visible = frame.intersection(viewport)
      return visible.isNull || visible.isEmpty ? nil : visible
    }
    guard let anchor = anchorFrames[subsection], anchor.width > 0 else { return nil }
    let nextTop =
      SettingsSubsection.sections(for: subsection.tab)
      .compactMap { section -> CGFloat? in
        guard let frame = anchorFrames[section], frame.minY > anchor.minY else { return nil }
        return frame.minY
      }
      .min() ?? viewport.maxY
    let sectionFrame = CGRect(
      x: anchor.minX,
      y: anchor.minY,
      width: anchor.width,
      height: max(0, nextTop - anchor.minY)
    )
    let visible = sectionFrame.intersection(viewport)
    return visible.isNull || visible.isEmpty ? nil : visible
  }
}
