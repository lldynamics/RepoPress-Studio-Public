import Combine
import CoreGraphics
import Foundation

struct WritingWorkspaceTab: Identifiable, Equatable, Codable, Sendable {
  let draftID: UUID
  var isPinned: Bool
  var isPreview: Bool

  var id: UUID { draftID }

  init(draftID: UUID, isPinned: Bool = false, isPreview: Bool = false) {
    self.draftID = draftID
    self.isPinned = isPinned
    self.isPreview = isPinned ? false : isPreview
  }
}

enum WritingEditorPane: String, Equatable, Codable, Sendable {
  case primary
  case comparison
}

enum WritingDualEditorLayoutPolicy {
  static let minimumSideBySideWidth: CGFloat = 680
  static let minimumPaneWidth: CGFloat = 300
  static let defaultFraction: Double = 0.5
  static let minimumFraction: Double = 0.30
  static let maximumFraction: Double = 0.70

  static func clampedFraction(_ value: Double) -> Double {
    guard value.isFinite else { return defaultFraction }
    return min(max(value, minimumFraction), maximumFraction)
  }

  static func usesSideBySide(availableWidth: CGFloat) -> Bool {
    availableWidth >= minimumSideBySideWidth
  }

  static func primaryWidth(availableWidth: CGFloat, fraction: Double) -> CGFloat {
    guard availableWidth > minimumPaneWidth * 2 else {
      return max(0, availableWidth * 0.5)
    }
    let desired = availableWidth * CGFloat(clampedFraction(fraction))
    let maxAllowed = max(minimumPaneWidth, availableWidth - minimumPaneWidth)
    return min(max(desired, minimumPaneWidth), maxAllowed)
  }
}

/// Per-window multi-document tab strip (with pinned & preview tabs) and
/// dual-document side-by-side comparison state.
@MainActor
final class WorkspaceWritingTabsState: ObservableObject {
  private struct PersistedSnapshot: Codable, Equatable {
    var tabs: [WritingWorkspaceTab]
    var primaryDraftID: UUID?
    var secondaryDraftID: UUID?
    var activePane: WritingEditorPane
    var splitFraction: Double
    var isDualScrollSyncEnabled: Bool
  }

  @Published private(set) var tabs: [WritingWorkspaceTab] = []
  @Published private(set) var primaryDraftID: UUID?
  @Published private(set) var secondaryDraftID: UUID?
  @Published private(set) var activePane: WritingEditorPane = .primary
  @Published var splitFraction: Double = WritingDualEditorLayoutPolicy.defaultFraction
  @Published var isDualScrollSyncEnabled = false
  // Home is a temporary surface in this window, not a tab close or a change
  // to the persisted primary/comparison pair.
  @Published var isShowingWritingHome = false

  init(initialDraftID: UUID? = nil) {
    if let initialDraftID {
      tabs = [WritingWorkspaceTab(draftID: initialDraftID, isPinned: false, isPreview: true)]
      primaryDraftID = initialDraftID
    }
  }

  var isSplitActive: Bool {
    secondaryDraftID != nil
  }

  var activeDraftID: UUID? {
    switch activePane {
    case .primary:
      return primaryDraftID
    case .comparison:
      return secondaryDraftID ?? primaryDraftID
    }
  }

  func isPinned(_ draftID: UUID) -> Bool {
    tabs.first(where: { $0.draftID == draftID })?.isPinned == true
  }

  func containsTab(_ draftID: UUID) -> Bool {
    tabs.contains(where: { $0.draftID == draftID })
  }

  /// Standard sidebar/navigation selection: reuses an existing tab if open,
  /// otherwise replaces the active unpinned preview tab so casual browsing
  /// never floods the tab strip.
  func selectDraft(_ draftID: UUID?) {
    if isShowingWritingHome { isShowingWritingHome = false }
    guard let draftID else {
      secondaryDraftID = nil
      primaryDraftID = nil
      activePane = .primary
      tabs.removeAll(where: { !$0.isPinned })
      return
    }

    if draftID == primaryDraftID {
      activePane = .primary
      return
    }
    if draftID == secondaryDraftID {
      activePane = .comparison
      return
    }

    let targetPane: WritingEditorPane =
      (activePane == .comparison && secondaryDraftID != nil) ? .comparison : .primary
    let protectedDraftID = targetPane == .primary ? secondaryDraftID : primaryDraftID

    if !containsTab(draftID) {
      let currentTargetDraftID = targetPane == .primary ? primaryDraftID : secondaryDraftID
      if let currentTargetDraftID,
        let replaceIdx = tabs.firstIndex(where: {
          $0.draftID == currentTargetDraftID && $0.isPreview && !$0.isPinned
            && $0.draftID != protectedDraftID
        })
      {
        tabs[replaceIdx] = WritingWorkspaceTab(draftID: draftID, isPinned: false, isPreview: true)
      } else if let previewIdx = tabs.lastIndex(where: {
        $0.isPreview && !$0.isPinned && $0.draftID != protectedDraftID
      }) {
        tabs[previewIdx] = WritingWorkspaceTab(draftID: draftID, isPinned: false, isPreview: true)
      } else {
        tabs.append(WritingWorkspaceTab(draftID: draftID, isPinned: false, isPreview: true))
      }
    }

    assign(draftID: draftID, to: targetPane)
    normalizeInvariants()
  }

  /// Opens a persistent tab (not overwritten by preview clicks) and optionally pins it.
  func openTab(_ draftID: UUID, pinned: Bool = false, activate: Bool = true) {
    if activate && isShowingWritingHome { isShowingWritingHome = false }
    if let index = tabs.firstIndex(where: { $0.draftID == draftID }) {
      tabs[index].isPreview = false
      if pinned {
        tabs[index].isPinned = true
      }
    } else {
      // Promote any current preview tab so opening a new tab keeps the previous draft visible.
      for idx in tabs.indices where tabs[idx].draftID == activeDraftID && tabs[idx].isPreview {
        tabs[idx].isPreview = false
      }
      tabs.append(WritingWorkspaceTab(draftID: draftID, isPinned: pinned, isPreview: false))
    }

    if activate {
      if draftID == primaryDraftID {
        activePane = .primary
      } else if draftID == secondaryDraftID {
        activePane = .comparison
      } else {
        let pane: WritingEditorPane =
          (activePane == .comparison && secondaryDraftID != nil) ? .comparison : .primary
        assign(draftID: draftID, to: pane)
      }
    }
    normalizeInvariants()
  }

  func activateTab(_ draftID: UUID) {
    if isShowingWritingHome { isShowingWritingHome = false }
    guard containsTab(draftID) else {
      selectDraft(draftID)
      return
    }
    if draftID == primaryDraftID {
      activePane = .primary
    } else if draftID == secondaryDraftID {
      activePane = .comparison
    } else {
      let pane: WritingEditorPane =
        (activePane == .comparison && secondaryDraftID != nil) ? .comparison : .primary
      assign(draftID: draftID, to: pane)
    }
    normalizeInvariants()
  }

  func togglePin(_ draftID: UUID) {
    if let index = tabs.firstIndex(where: { $0.draftID == draftID }) {
      let nextPinned = !tabs[index].isPinned
      tabs[index].isPinned = nextPinned
      tabs[index].isPreview = false
    } else {
      tabs.append(WritingWorkspaceTab(draftID: draftID, isPinned: true, isPreview: false))
      if primaryDraftID == nil {
        primaryDraftID = draftID
      }
    }
    normalizeInvariants()
  }

  func promotePreviewTabIfNeeded(_ draftID: UUID) {
    guard let index = tabs.firstIndex(where: { $0.draftID == draftID && $0.isPreview }) else {
      return
    }
    tabs[index].isPreview = false
  }

  /// Opens `draftID` in the right-hand comparison pane while keeping the current
  /// primary draft anchored on the left.
  func openInSecondaryPane(_ draftID: UUID, pinPrimary: Bool = false) {
    if isShowingWritingHome { isShowingWritingHome = false }
    guard let primary = primaryDraftID else {
      openTab(draftID, pinned: pinPrimary, activate: true)
      return
    }
    if primary == draftID {
      promotePreviewTabIfNeeded(draftID)
      if pinPrimary, !isPinned(draftID) {
        togglePin(draftID)
      }
      activePane = .primary
      return
    }

    promotePreviewTabIfNeeded(primary)
    if pinPrimary, let idx = tabs.firstIndex(where: { $0.draftID == primary }) {
      tabs[idx].isPinned = true
      tabs[idx].isPreview = false
    }
    openTab(draftID, pinned: false, activate: false)
    secondaryDraftID = draftID
    activePane = .comparison
    normalizeInvariants()
  }

  func closeSecondaryPane() {
    guard secondaryDraftID != nil else { return }
    secondaryDraftID = nil
    activePane = .primary
    isDualScrollSyncEnabled = false
  }

  func swapPanes() {
    guard let primary = primaryDraftID, let secondary = secondaryDraftID else { return }
    primaryDraftID = secondary
    secondaryDraftID = primary
    activePane = activePane == .primary ? .comparison : .primary
  }

  func setActivePane(_ pane: WritingEditorPane) {
    switch pane {
    case .primary:
      activePane = .primary
    case .comparison:
      guard secondaryDraftID != nil else {
        activePane = .primary
        return
      }
      activePane = .comparison
    }
  }

  func closeTab(_ draftID: UUID) {
    guard let removedIndex = tabs.firstIndex(where: { $0.draftID == draftID }) else { return }
    tabs.remove(at: removedIndex)

    if secondaryDraftID == draftID {
      secondaryDraftID = nil
      activePane = .primary
      isDualScrollSyncEnabled = false
    } else if primaryDraftID == draftID {
      if let secondary = secondaryDraftID {
        primaryDraftID = secondary
        secondaryDraftID = nil
        activePane = .primary
        isDualScrollSyncEnabled = false
      } else if !tabs.isEmpty {
        let fallbackIndex = min(removedIndex, tabs.count - 1)
        primaryDraftID = tabs[fallbackIndex].draftID
        activePane = .primary
      } else {
        primaryDraftID = nil
        activePane = .primary
      }
    }
    normalizeInvariants()
  }

  func closeUnpinnedTabs() {
    tabs.removeAll(where: { !$0.isPinned })
    reconcileDisplayedPanesAfterTabRemoval()
    normalizeInvariants()
  }

  func closeOtherTabs(keeping draftID: UUID) {
    tabs.removeAll(where: { !$0.isPinned && $0.draftID != draftID })
    if let index = tabs.firstIndex(where: { $0.draftID == draftID }) {
      tabs[index].isPreview = false
    }
    if secondaryDraftID != draftID, secondaryDraftID.map(isPinned) != true {
      secondaryDraftID = nil
      isDualScrollSyncEnabled = false
    }
    if primaryDraftID != draftID, primaryDraftID.map(isPinned) != true {
      primaryDraftID = draftID
      if secondaryDraftID == draftID {
        secondaryDraftID = nil
        isDualScrollSyncEnabled = false
      }
    }
    reconcileDisplayedPanesAfterTabRemoval()
    if secondaryDraftID == draftID {
      activePane = .comparison
    } else if primaryDraftID == draftID {
      activePane = .primary
    }
    normalizeInvariants()
  }

  /// Reconciliation only needs membership for the window's own identities.
  /// The caller can use the document index even for a very large workspace.
  func validReferencedIDs(including selections: [UUID?], exists: (UUID) -> Bool) -> Set<UUID> {
    var referenced = Set(tabs.map(\.draftID))
    for id in selections + [primaryDraftID, secondaryDraftID] {
      if let id { referenced.insert(id) }
    }
    return referenced.filter(exists)
  }

  func reconcile(validDraftIDs: Set<UUID>, fallbackDraftID: UUID?) {
    // Mutating a @Published array notifies every pane even when nothing was removed.
    if tabs.contains(where: { !validDraftIDs.contains($0.draftID) }) {
      tabs.removeAll(where: { !validDraftIDs.contains($0.draftID) })
    }
    if let secondary = secondaryDraftID, !validDraftIDs.contains(secondary) {
      secondaryDraftID = nil
      activePane = .primary
      isDualScrollSyncEnabled = false
    }
    if let primary = primaryDraftID, !validDraftIDs.contains(primary) {
      if let secondary = secondaryDraftID {
        primaryDraftID = secondary
        secondaryDraftID = nil
        activePane = .primary
        isDualScrollSyncEnabled = false
      } else if let nextTab = tabs.first {
        primaryDraftID = nextTab.draftID
        activePane = .primary
      } else if let fallback = fallbackDraftID, validDraftIDs.contains(fallback) {
        tabs = [WritingWorkspaceTab(draftID: fallback, isPinned: false, isPreview: true)]
        primaryDraftID = fallback
        activePane = .primary
      } else {
        primaryDraftID = nil
        activePane = .primary
      }
    } else if primaryDraftID == nil,
      let fallback = fallbackDraftID,
      validDraftIDs.contains(fallback),
      let existing = tabs.first(where: { $0.draftID == fallback })
    {
      primaryDraftID = existing.draftID
    }
    normalizeInvariants()
  }

  var encodedStorageString: String {
    let snapshot = PersistedSnapshot(
      tabs: tabs,
      primaryDraftID: primaryDraftID,
      secondaryDraftID: secondaryDraftID,
      activePane: activePane,
      splitFraction: WritingDualEditorLayoutPolicy.clampedFraction(splitFraction),
      isDualScrollSyncEnabled: isDualScrollSyncEnabled
    )
    do {
      let data = try JSONEncoder().encode(snapshot)
      return String(data: data, encoding: .utf8) ?? ""
    } catch {
      return ""
    }
  }

  @discardableResult
  func restore(from encoded: String, fallbackDraftID: UUID?) -> Bool {
    if !encoded.isEmpty, let data = encoded.data(using: .utf8) {
      do {
        let snapshot = try JSONDecoder().decode(PersistedSnapshot.self, from: data)
        tabs = snapshot.tabs
        primaryDraftID = snapshot.primaryDraftID
        secondaryDraftID = snapshot.secondaryDraftID
        activePane = snapshot.activePane
        splitFraction = WritingDualEditorLayoutPolicy.clampedFraction(snapshot.splitFraction)
        isDualScrollSyncEnabled = snapshot.isDualScrollSyncEnabled
        normalizeInvariants()
        return true
      } catch {
        // Fall through to clean fallback initialization.
      }
    }
    if let fallbackDraftID {
      selectDraft(fallbackDraftID)
    }
    return false
  }

  private func assign(draftID: UUID, to pane: WritingEditorPane) {
    switch pane {
    case .primary:
      if secondaryDraftID == draftID {
        secondaryDraftID = primaryDraftID
      }
      primaryDraftID = draftID
      activePane = .primary
    case .comparison:
      if primaryDraftID == nil {
        primaryDraftID = draftID
        activePane = .primary
      } else if primaryDraftID == draftID {
        activePane = .primary
      } else {
        secondaryDraftID = draftID
        activePane = .comparison
      }
    }
  }

  private func reconcileDisplayedPanesAfterTabRemoval() {
    let remaining = Set(tabs.map(\.draftID))
    if let secondary = secondaryDraftID, !remaining.contains(secondary) {
      secondaryDraftID = nil
      isDualScrollSyncEnabled = false
    }
    if let primary = primaryDraftID, !remaining.contains(primary) {
      if let secondary = secondaryDraftID {
        primaryDraftID = secondary
        secondaryDraftID = nil
        isDualScrollSyncEnabled = false
      } else {
        primaryDraftID = tabs.first?.draftID
      }
    }
    if secondaryDraftID == nil {
      activePane = .primary
    }
  }

  private func normalizeInvariants() {
    if let primary = primaryDraftID, secondaryDraftID == primary {
      secondaryDraftID = nil
      activePane = .primary
      isDualScrollSyncEnabled = false
    }
    if secondaryDraftID == nil, activePane != .primary {
      activePane = .primary
    }
    if let primary = primaryDraftID, !containsTab(primary) {
      tabs.append(WritingWorkspaceTab(draftID: primary, isPinned: false, isPreview: true))
    }
    if let secondary = secondaryDraftID, !containsTab(secondary) {
      tabs.append(WritingWorkspaceTab(draftID: secondary, isPinned: false, isPreview: false))
    }

    var seen = Set<UUID>()
    var pinned: [WritingWorkspaceTab] = []
    var unpinned: [WritingWorkspaceTab] = []
    for var tab in tabs {
      guard seen.insert(tab.draftID).inserted else { continue }
      if tab.isPinned {
        tab.isPreview = false
        pinned.append(tab)
      } else {
        unpinned.append(tab)
      }
    }
    let ordered = pinned + unpinned
    if tabs != ordered {
      tabs = ordered
    }
  }
}
