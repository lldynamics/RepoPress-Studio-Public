import Foundation
import PublishingWorkbenchCore

enum WritingDraftListDisplayMode: String, CaseIterable, Identifiable {
  case flat
  case folders
  case publicationDate = "publication-date"

  init?(rawValue: String) {
    switch rawValue {
    case "flat": self = .flat
    case "folders": self = .folders
    case "publication-date", "publication-year", "publication-month", "publication-day":
      self = .publicationDate
    default: return nil
    }
  }

  var id: String { rawValue }
}

/// A presentation tree built from the complete current filtered order. Paging
/// and disclosure affect its flattened entries, never its group counts.
struct WritingDraftPublicationDateProjection {
  struct Row {
    let index: Int
    let draft: ArticleDraft
  }

  struct Node: Identifiable {
    enum Kind: String { case year, month, unknown }
    let id: String
    let kind: Kind
    let periodStart: Date?
    let title: String
    var totalDraftCount = 0
    var children: [Node] = []
    var rows: [Row] = []
  }

  struct Entry: Identifiable {
    let id: String
    let node: Node?
    let row: Row?
    let depth: Int
  }

  private(set) var roots: [Node] = []
  private(set) var ancestorsByDraftID: [UUID: [String]] = [:]

  var allNodeIDs: Set<String> {
    Set(roots.flatMap { [$0.id] + $0.children.map(\.id) })
  }

  init(
    filteredDrafts: [ArticleDraft], calendar: Calendar = .current,
    locale: Locale = .current, publicationDate: (ArticleDraft) -> Date?
  ) {
    let yearFormatter = DateFormatter()
    yearFormatter.locale = locale
    yearFormatter.calendar = calendar
    yearFormatter.timeZone = calendar.timeZone
    yearFormatter.setLocalizedDateFormatFromTemplate("y")
    let monthFormatter = DateFormatter()
    monthFormatter.locale = locale
    monthFormatter.calendar = calendar
    monthFormatter.timeZone = calendar.timeZone
    monthFormatter.setLocalizedDateFormatFromTemplate("MMMM")
    var rootIndices: [String: Int] = [:]
    var monthIndices: [String: Int] = [:]
    var seenDraftIDs: Set<UUID> = []
    for (index, draft) in filteredDrafts.enumerated() {
      guard seenDraftIDs.insert(draft.id).inserted else { continue }
      let row = Row(index: index, draft: draft)
      let date = publicationDate(draft).flatMap {
        $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil
      }
      guard let date,
        let yearStart = calendar.dateInterval(of: .year, for: date)?.start,
        let monthStart = calendar.dateInterval(of: .month, for: date)?.start
      else {
        let id = "publication-date:unknown"
        let rootIndex = rootIndices[id] ?? roots.count
        if rootIndices[id] == nil {
          rootIndices[id] = rootIndex
          roots.append(
            Node(id: id, kind: .unknown, periodStart: nil, title: String(localized: "日期未知")))
        }
        roots[rootIndex].totalDraftCount += 1
        roots[rootIndex].rows.append(row)
        ancestorsByDraftID[draft.id] = [id]
        continue
      }
      let yearID = "publication-date:year:\(yearStart.timeIntervalSinceReferenceDate)"
      let monthID = "\(yearID):month:\(monthStart.timeIntervalSinceReferenceDate)"
      let yearIndex = rootIndices[yearID] ?? roots.count
      if rootIndices[yearID] == nil {
        rootIndices[yearID] = yearIndex
        roots.append(
          Node(
            id: yearID, kind: .year, periodStart: yearStart,
            title: yearFormatter.string(from: yearStart)))
      }
      let monthIndex = monthIndices[monthID] ?? roots[yearIndex].children.count
      if monthIndices[monthID] == nil {
        monthIndices[monthID] = monthIndex
        roots[yearIndex].children.append(
          Node(
            id: monthID, kind: .month, periodStart: monthStart,
            title: monthFormatter.string(from: monthStart)))
      }
      roots[yearIndex].totalDraftCount += 1
      roots[yearIndex].children[monthIndex].totalDraftCount += 1
      roots[yearIndex].children[monthIndex].rows.append(row)
      ancestorsByDraftID[draft.id] = [yearID, monthID]
    }
  }

  /// Only groups containing loaded articles appear. The external load-more
  /// control stays available even when every rendered group is collapsed.
  func entries(loadedDraftIDs: Set<UUID>, expandedNodeIDs: Set<String>) -> [Entry] {
    var entries: [Entry] = []
    for root in roots {
      let loadedRootRows = root.rows.filter { loadedDraftIDs.contains($0.draft.id) }
      let loadedMonths = root.children.filter { month in
        month.rows.contains { loadedDraftIDs.contains($0.draft.id) }
      }
      guard !loadedRootRows.isEmpty || !loadedMonths.isEmpty else { continue }
      entries.append(Entry(id: root.id, node: root, row: nil, depth: 0))
      guard expandedNodeIDs.contains(root.id) else { continue }
      entries += loadedRootRows.map {
        Entry(id: "article:\($0.draft.id.uuidString)", node: nil, row: $0, depth: 1)
      }
      for month in loadedMonths {
        entries.append(Entry(id: month.id, node: month, row: nil, depth: 1))
        guard expandedNodeIDs.contains(month.id) else { continue }
        entries += month.rows.filter { loadedDraftIDs.contains($0.draft.id) }
          .map { Entry(id: "article:\($0.draft.id.uuidString)", node: nil, row: $0, depth: 2) }
      }
    }
    return entries
  }
}

/// Presentation-only expansion state for the writing-draft folder projection.
///
/// Folder IDs are deliberately opaque. The projection owns the relationship
/// between a folder and its ancestors; this value type only remembers which
/// IDs should currently be visible. Draft IDs and path persistence do not
/// belong here.
struct WritingDraftFolderExpansionState: Equatable, Hashable {
  private(set) var userExpandedFolderIDs: Set<String>
  private(set) var transientlyRevealedFolderIDs: Set<String>

  /// Starts with every folder collapsed. A caller can use the other
  /// initializer when a projection has roots it wants open on first render.
  init() {
    userExpandedFolderIDs = []
    transientlyRevealedFolderIDs = []
  }

  /// Creates state with the supplied root IDs expanded for this presentation.
  ///
  /// This is intentionally an in-memory initializer. Callers may choose a
  /// deterministic set of root IDs without making raw or private paths a
  /// process-wide persisted preference.
  init<S: Sequence>(initiallyExpandedFolderIDs: S) where S.Element == String {
    userExpandedFolderIDs = Set(initiallyExpandedFolderIDs)
    transientlyRevealedFolderIDs = []
  }

  /// Applies the writing list's first-render policy to the projection roots.
  /// Ordinary folders stay convenient to scan, while protected content does
  /// not reveal its rows until the user opens it or navigation needs it.
  init(defaultExpandedTopLevelNodes nodes: [DraftFolderNode]) {
    self.init(
      initiallyExpandedFolderIDs: nodes.compactMap { node -> String? in
        node.kind == .protectedContent ? nil : node.id
      }
    )
  }

  /// Convenience spelling for callers whose projection already calls these
  /// IDs its roots.
  init<S: Sequence>(rootFolderIDs: S) where S.Element == String {
    self.init(initiallyExpandedFolderIDs: rootFolderIDs)
  }

  /// The IDs rendered as expanded. Transient reveals never remove a user's
  /// explicit choice; they only add to it while the reveal is active.
  var expandedFolderIDs: Set<String> {
    userExpandedFolderIDs.union(transientlyRevealedFolderIDs)
  }

  /// Alias that makes the union semantics explicit at call sites.
  var effectiveExpandedFolderIDs: Set<String> {
    expandedFolderIDs
  }

  func isExpanded(_ folderID: String) -> Bool {
    expandedFolderIDs.contains(folderID)
  }

  /// Applies a user disclosure action. Transient search reveals are
  /// intentionally left untouched and are cleared by the caller's lifecycle.
  mutating func toggle(_ folderID: String) {
    if userExpandedFolderIDs.contains(folderID) {
      userExpandedFolderIDs.remove(folderID)
    } else {
      userExpandedFolderIDs.insert(folderID)
    }
  }

  mutating func toggle(folderID: String) {
    toggle(folderID)
  }

  mutating func setExpanded(_ isExpanded: Bool, for folderID: String) {
    if isExpanded {
      userExpandedFolderIDs.insert(folderID)
    } else {
      userExpandedFolderIDs.remove(folderID)
    }
  }

  mutating func setExpanded(_ folderID: String, to isExpanded: Bool) {
    setExpanded(isExpanded, for: folderID)
  }

  /// Drops expansion IDs that no longer exist in the current projection.
  /// Both persistent-in-this-session and transient IDs are reconciled so a
  /// deleted or filtered folder cannot remain logically expanded forever.
  mutating func reconcile<S: Sequence>(validFolderIDs: S) where S.Element == String {
    let validIDs = Set(validFolderIDs)
    userExpandedFolderIDs.formIntersection(validIDs)
    transientlyRevealedFolderIDs.formIntersection(validIDs)
  }

  /// Reveals the complete ancestor chain needed to show a programmatically
  /// selected draft. The projection supplies the chain because this type does
  /// not know how folder IDs map to paths.
  mutating func revealAncestorsForSelection<S: Sequence>(_ ancestorFolderIDs: S)
  where S.Element == String {
    userExpandedFolderIDs.formUnion(ancestorFolderIDs)
  }

  /// Temporarily reveals search-result ancestors. This does not change the
  /// user's explicit expansion choices and can be removed when search ends.
  mutating func revealSearchResultAncestors<S: Sequence>(_ ancestorFolderIDs: S)
  where S.Element == String {
    transientlyRevealedFolderIDs.formUnion(ancestorFolderIDs)
  }

  /// Ends the transient reveal lifecycle (normally when search is cleared).
  mutating func clearTransientReveal() {
    transientlyRevealedFolderIDs.removeAll(keepingCapacity: true)
  }
}
