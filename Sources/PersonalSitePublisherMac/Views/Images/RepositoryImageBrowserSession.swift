import Combine
import Foundation
import PublishingDomainContracts

enum RepositoryImageDisplayMode: String, CaseIterable {
  case grid, list
}

struct RepositoryImageInventorySource: Equatable {
  let profileID: UUID
  let repositoryPath: String
  let assetRoot: String

}

struct RepositoryImageProjectionInput: Equatable {
  let revision: UUID?
  let scope: RepositoryImageBrowserScope
  let query: String
  let filter: RepositoryImageFilter
  let sortOrder: RepositoryImageSortOrder
  let includesSubfolders: Bool
}

struct RepositoryImageDuplicateRequest: Identifiable {
  let id = UUID()
  let inventory: RepositoryImageInventory
  let visiblePaths: Set<String>
  let title: String
  let source: RepositoryImageInventorySource
  let projection: RepositoryImageProjectionInput
  let refreshRequestID: UUID
}

/// SwiftUI writes the first visible path as the grid scrolls. Keep those
/// notifications out of the inspector, sidebar and browser session.
@MainActor
final class RepositoryImageGridPosition: ObservableObject {
  @Published var path: String?
}

/// Owned by a window, observed only by image feature leaves.
@MainActor
final class RepositoryImageBrowserSession: ObservableObject {
  @Published var inventory: RepositoryImageInventory? {
    didSet { inventoryIndices = Self.index(inventory?.assets ?? []) }
  }
  @Published var isLoading = false
  @Published var errorMessage: String?
  @Published var importReport: RepositoryImageImportReport?
  @Published var scope: RepositoryImageBrowserScope = .all
  @Published var expandedPaths: Set<String> = []
  @Published var selectedPaths: Set<String> = []
  @Published var targetDraftID: UUID?
  @Published var query = ""
  @Published var filter: RepositoryImageFilter = .all
  @Published var sortOrder: RepositoryImageSortOrder = .nameAsc
  @Published var includesSubfolders = true
  @Published var displayMode: RepositoryImageDisplayMode = .grid
  @Published var thumbnailSize: Double = 210
  @Published var visibleAssets: [RepositoryImageAsset] = [] {
    didSet { visibleIndices = Self.index(visibleAssets) }
  }
  @Published var isProjecting = false
  @Published var resourceMode: ImageWorkbenchResourceMode = .repository
  @Published var refreshRequestID = UUID()
  @Published var previewURL: URL?
  let gridPosition = RepositoryImageGridPosition()
  var scrollAnchor: String? {
    get { gridPosition.path }
    set { gridPosition.path = newValue }
  }
  // A refreshed inventory can arrive before its filtered projection. Use each
  // snapshot's own ordering for inspector lookups and keyboard navigation.
  private var inventoryIndices: [String: Int] = [:]
  private var visibleIndices: [String: Int] = [:]
  private(set) var source: RepositoryImageInventorySource?
  private var selectionAnchor: String?
  private var focusedPath: String?
  private var projectionID = UUID()
  private var displayedProjection: RepositoryImageProjectionInput?

  private static func index(_ assets: [RepositoryImageAsset]) -> [String: Int] {
    Dictionary(
      assets.indices.lazy.map { (assets[$0].repositoryPath, $0) },
      uniquingKeysWith: { first, _ in first })
  }

  var projectionInput: RepositoryImageProjectionInput {
    .init(
      revision: inventory?.revisionID, scope: scope, query: query, filter: filter,
      sortOrder: sortOrder, includesSubfolders: includesSubfolders)
  }

  var canCompareDuplicates: Bool {
    !isLoading && !isProjecting && errorMessage == nil && resourceMode == .repository
      && visibleAssets.count > 1 && displayedProjection == projectionInput
  }

  func duplicateRequest() -> RepositoryImageDuplicateRequest? {
    guard canCompareDuplicates, let source, matches(source: source), let inventory else {
      return nil
    }
    return RepositoryImageDuplicateRequest(
      inventory: inventory, visiblePaths: Set(visibleAssets.map(\.repositoryPath)), title: title,
      source: source, projection: projectionInput, refreshRequestID: refreshRequestID)
  }

  func accepts(_ request: RepositoryImageDuplicateRequest) -> Bool {
    canCompareDuplicates && matches(source: request.source)
      && refreshRequestID == request.refreshRequestID && projectionInput == request.projection
  }

  func revealDuplicate(_ path: String, in request: RepositoryImageDuplicateRequest) -> Bool {
    guard accepts(request), request.visiblePaths.contains(path),
      visibleIndices[path] != nil
    else { return false }
    select(path)
    scrollAnchor = path
    return true
  }

  var selectedAsset: RepositoryImageAsset? {
    guard selectedPaths.count == 1, let path = selectedPaths.first,
      let index = inventoryIndices[path]
    else { return nil }
    return inventory?.assets[index]
  }

  var selectedAssets: [RepositoryImageAsset] {
    visibleAssets.filter { selectedPaths.contains($0.repositoryPath) }
  }

  var title: String {
    switch scope {
    case .all: String(localized: "全部图片")
    case .recent: String(localized: "最近修改")
    case .folder(let path): (path as NSString).lastPathComponent
    }
  }

  func prepare(for source: RepositoryImageInventorySource, preferredDraftID: UUID?) {
    guard self.source != source else { return }
    self.source = source
    displayedProjection = nil
    inventory = nil
    visibleAssets = []
    selectedPaths = []
    expandedPaths = []
    selectionAnchor = nil
    focusedPath = nil
    scrollAnchor = nil
    scope = .all
    query = ""
    errorMessage = nil
    importReport = nil
    targetDraftID = preferredDraftID
    previewURL = nil
  }

  func matches(source: RepositoryImageInventorySource) -> Bool {
    self.source == source && inventory?.profileID == source.profileID
  }

  func apply(_ newInventory: RepositoryImageInventory) {
    inventory = newInventory
    errorMessage = nil
    expandedPaths.insert(newInventory.assetRootPath)
    selectedPaths = selectedPaths.filter { inventoryIndices[$0] != nil }
    if case .folder(let path) = scope,
      !newInventory.directoryPaths.contains(path),
      !newInventory.assets.contains(where: { $0.repositoryPath.hasPrefix(path + "/") }),
      !newInventory.wasTruncated
    {
      scope = .all
    }
  }

  func rebuildProjection() async {
    guard let inventory else {
      visibleAssets = []
      return
    }
    let input = projectionInput
    let scope = scope
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let filter = filter
    let sorting = sortOrder
    let recursive = includesSubfolders
    let taskID = UUID()
    projectionID = taskID
    isProjecting = true
    defer { if projectionID == taskID { isProjecting = false } }
    do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
    let assets = inventory.assets
    let projectionTask = Task.detached(priority: .userInitiated) {
      try RepositoryImageBrowserProjection.project(
        assets, scope: scope, includesSubfolders: recursive,
        query: query, filter: filter, sortOrder: sorting,
        checkCancellation: { try Task.checkCancellation() }
      )
    }
    let projected: [RepositoryImageAsset]
    do {
      projected = try await withTaskCancellationHandler {
        try await projectionTask.value
      } onCancel: {
        projectionTask.cancel()
      }
    } catch { return }
    guard !Task.isCancelled, projectionInput == input, projectionID == taskID else {
      return
    }
    displayedProjection = input
    visibleAssets = projected
    selectedPaths = selectedPaths.filter { visibleIndices[$0] != nil }
    if selectedPaths.isEmpty, let first = projected.first {
      selectedPaths.insert(first.repositoryPath)
      selectionAnchor = first.repositoryPath
      focusedPath = first.repositoryPath
    }
  }

  func select(_ path: String, extending: Bool = false, toggling: Bool = false) {
    guard let end = visibleIndices[path] else { return }
    focusedPath = path
    if extending, let anchor = selectionAnchor, let start = visibleIndices[anchor] {
      selectedPaths = Set(visibleAssets[min(start, end)...max(start, end)].map(\.repositoryPath))
    } else if toggling {
      if !selectedPaths.insert(path).inserted { selectedPaths.remove(path) }
      selectionAnchor = path
    } else {
      selectedPaths = [path]
      selectionAnchor = path
    }
  }

  private var activeIndex: Int? {
    if let focusedPath, selectedPaths.contains(focusedPath), let index = visibleIndices[focusedPath]
    {
      return index
    }
    guard let path = selectedPaths.first else { return nil }
    if selectedPaths.count == 1 { return visibleIndices[path] }
    // A list selection without a focused tile starts at its first visible item.
    return visibleAssets.firstIndex { selectedPaths.contains($0.repositoryPath) }
  }

  func moveSelection(by offset: Int, extending: Bool) {
    guard !visibleAssets.isEmpty else { return }
    let current = activeIndex ?? 0
    let next = max(0, min(visibleAssets.count - 1, current + offset))
    let path = visibleAssets[next].repositoryPath
    select(path, extending: extending)
    if !extending { selectionAnchor = path }
    scrollAnchor = path
  }

  func previewSelection() {
    previewURL = selectedAsset?.fileURL
  }
}
