import Foundation

public struct KnowledgeFolderTreeEntry: Identifiable, Hashable, Sendable {
  public var id: UUID { folder.id }
  public let folder: KnowledgeFolder
  public let depth: Int
  public let hasChildren: Bool

  public init(folder: KnowledgeFolder, depth: Int, hasChildren: Bool) {
    self.folder = folder
    self.depth = depth
    self.hasChildren = hasChildren
  }
}

extension KnowledgeFolder {
  /// Returns folders ordered as a depth-first tree while remaining resilient to
  /// orphaned or cyclic parent references from older or externally repaired databases.
  public static func flattenedTree(
    from folders: [KnowledgeFolder],
    collapsedFolderIDs: Set<UUID> = []
  ) -> [KnowledgeFolderTreeEntry] {
    let byID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
    var childrenByParent: [UUID?: [KnowledgeFolder]] = [:]
    for folder in folders {
      let validParentID: UUID? =
        if let parentID = folder.parentID, parentID != folder.id, byID[parentID] != nil {
          parentID
        } else {
          nil
        }
      childrenByParent[validParentID, default: []].append(folder)
    }
    for key in childrenByParent.keys {
      childrenByParent[key]?.sort {
        let comparison = $0.name.localizedStandardCompare($1.name)
        if comparison != .orderedSame { return comparison == .orderedAscending }
        return $0.createdAt < $1.createdAt
      }
    }

    var result: [KnowledgeFolderTreeEntry] = []
    var visited = Set<UUID>()

    func markDescendantsVisited(parentID: UUID) {
      for child in childrenByParent[parentID] ?? [] where visited.insert(child.id).inserted {
        markDescendantsVisited(parentID: child.id)
      }
    }

    func appendSubtree(parentID: UUID?, depth: Int) {
      for child in childrenByParent[parentID] ?? [] {
        guard visited.insert(child.id).inserted else { continue }
        let childHasChildren = !(childrenByParent[child.id] ?? []).isEmpty
        result.append(
          KnowledgeFolderTreeEntry(
            folder: child,
            depth: depth,
            hasChildren: childHasChildren
          )
        )
        if childHasChildren {
          if collapsedFolderIDs.contains(child.id) {
            markDescendantsVisited(parentID: child.id)
          } else {
            appendSubtree(parentID: child.id, depth: depth + 1)
          }
        }
      }
    }

    appendSubtree(parentID: nil, depth: 0)

    let remaining = folders.filter { !visited.contains($0.id) }.sorted {
      $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
    for folder in remaining {
      guard visited.insert(folder.id).inserted else { continue }
      let childHasChildren = !(childrenByParent[folder.id] ?? []).isEmpty
      result.append(
        KnowledgeFolderTreeEntry(
          folder: folder,
          depth: 0,
          hasChildren: childHasChildren
        )
      )
      if childHasChildren {
        if collapsedFolderIDs.contains(folder.id) {
          markDescendantsVisited(parentID: folder.id)
        } else {
          appendSubtree(parentID: folder.id, depth: 1)
        }
      }
    }

    return result
  }

  /// Returns `folderID` together with every descendant folder ID (cycle-safe).
  public static func descendantFolderIDs(
    of folderID: UUID,
    in folders: [KnowledgeFolder]
  ) -> Set<UUID> {
    var childrenByParent: [UUID: [UUID]] = [:]
    for folder in folders {
      if let parentID = folder.parentID, parentID != folder.id {
        childrenByParent[parentID, default: []].append(folder.id)
      }
    }
    var visited: Set<UUID> = [folderID]
    var stack: [UUID] = [folderID]
    while let current = stack.popLast() {
      for childID in childrenByParent[current] ?? [] where visited.insert(childID).inserted {
        stack.append(childID)
      }
    }
    return visited
  }

  package static func recursiveCounts(
    direct directFolderDocumentCounts: [UUID: Int], byID foldersByID: [UUID: KnowledgeFolder]
  ) -> [UUID: Int] {
    var recursiveFolderDocumentCounts: [UUID: Int] = [:]
    for (folderID, directCount) in directFolderDocumentCounts {
      var visited = Set<UUID>()
      var currentID: UUID? = folderID
      while let id = currentID, visited.insert(id).inserted {
        recursiveFolderDocumentCounts[id, default: 0] += directCount
        currentID = foldersByID[id]?.parentID
      }
    }
    return recursiveFolderDocumentCounts
  }

  /// Returns a slash-separated display path such as "AI 研究 / Prompt 语料".
  public static func displayPath(
    for folderID: UUID,
    in folders: [KnowledgeFolder]
  ) -> String? {
    displayPath(for: folderID, byID: Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) }))
  }

  package static func displayPath(for folderID: UUID, byID: [UUID: KnowledgeFolder]) -> String? {
    guard byID[folderID] != nil else { return nil }
    var names: [String] = []
    var visited = Set<UUID>()
    var currentID: UUID? = folderID
    while let id = currentID, visited.insert(id).inserted, let folder = byID[id] {
      names.append(folder.name)
      currentID = folder.parentID
    }
    return names.reversed().joined(separator: " / ")
  }

  /// Walks upward from `folderID` to resolve the nearest configured default AI corpus role.
  public static func effectiveDefaultCorpusRole(
    for folderID: UUID,
    in folders: [KnowledgeFolder]
  ) -> KnowledgeCorpusRole? {
    let byID = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
    var visited = Set<UUID>()
    var currentID: UUID? = folderID
    while let id = currentID, visited.insert(id).inserted, let folder = byID[id] {
      if let role = folder.defaultCorpusRole {
        return role
      }
      currentID = folder.parentID
    }
    return nil
  }
}

public struct KnowledgeNavigationSnapshot: Sendable {
  public let documentCount: Int
  public let unfiledDocumentCount: Int
  public let folderDocumentCounts: [UUID: Int]
  public let directFolderDocumentCounts: [UUID: Int]
  public let corpusRoleCounts: [KnowledgeCorpusRole: Int]
  public let smartCollections: [KnowledgeSmartCollection]
  private let savedCollectionCounts: [KnowledgeSavedCollection: Int]

  init(
    documentCount: Int,
    unfiledDocumentCount: Int,
    folderDocumentCounts: [UUID: Int],
    directFolderDocumentCounts: [UUID: Int] = [:],
    corpusRoleCounts: [KnowledgeCorpusRole: Int] = [:],
    smartCollections: [KnowledgeSmartCollection],
    savedCollectionCounts: [KnowledgeSavedCollection: Int] = [:]
  ) {
    self.documentCount = documentCount
    self.unfiledDocumentCount = unfiledDocumentCount
    self.folderDocumentCounts = folderDocumentCounts
    self.directFolderDocumentCounts =
      directFolderDocumentCounts.isEmpty ? folderDocumentCounts : directFolderDocumentCounts
    self.corpusRoleCounts = corpusRoleCounts
    self.smartCollections = smartCollections
    self.savedCollectionCounts = savedCollectionCounts
  }

  public func documentCount(forFolderID folderID: UUID) -> Int {
    folderDocumentCounts[folderID, default: 0]
  }

  public func directDocumentCount(forFolderID folderID: UUID) -> Int {
    directFolderDocumentCounts[folderID, default: 0]
  }

  public func documentCount(for role: KnowledgeCorpusRole) -> Int {
    corpusRoleCounts[role, default: 0]
  }

  public func documentCount(for collection: KnowledgeSavedCollection) -> Int {
    savedCollectionCounts[collection, default: 0]
  }

  static let empty = KnowledgeNavigationSnapshot(
    documentCount: 0,
    unfiledDocumentCount: 0,
    folderDocumentCounts: [:],
    directFolderDocumentCounts: [:],
    corpusRoleCounts: [:],
    smartCollections: []
  )
}

@MainActor
extension KnowledgeStore {
  package func folderInventory() async throws -> [KnowledgeFolder] {
    try await service.foldersAsync()
  }

  public func corpusRole(for document: KnowledgeDocument) -> KnowledgeCorpusRole {
    KnowledgeCorpusRole.resolve(
      allowsRemoteAIUse: document.allowsRemoteAIUse,
      isPinned: pinnedDocumentIDs.contains(document.id)
    )
  }

  public func effectiveDefaultCorpusRole(forFolderID folderID: UUID?) -> KnowledgeCorpusRole? {
    guard let folderID else { return nil }
    return KnowledgeFolder.effectiveDefaultCorpusRole(for: folderID, in: folders)
  }

  public func folderDisplayPath(for folderID: UUID?) -> String? {
    guard let folderID else { return nil }
    return KnowledgeFolder.displayPath(for: folderID, in: folders)
  }

  public func setKindFilter(_ filter: KnowledgeDocumentKindFilter) {
    kindFilter = filter
    if searchFilter.scope == .currentCollection,
      !searchText.trimmedForPublishing.isEmpty
    {
      updateSearchText(searchText)
    }
    ensureVisibleSelection()
  }

  @discardableResult
  public func createFolder(
    name: String,
    parentID: UUID?,
    defaultCorpusRole: KnowledgeCorpusRole? = nil,
    selectAfterCreate: Bool = true
  ) async -> KnowledgeFolder? {
    var created: KnowledgeFolder?
    await enqueueKnowledgeIO { [weak self] in
      guard let self else { return }
      created = await self.createNestedFolderAsync(
        name: name,
        parentID: parentID,
        defaultCorpusRole: defaultCorpusRole,
        selectAfterCreate: selectAfterCreate
      )
    }
    return created
  }

  private func createNestedFolderAsync(
    name: String,
    parentID: UUID?,
    defaultCorpusRole: KnowledgeCorpusRole?,
    selectAfterCreate: Bool
  ) async -> KnowledgeFolder? {
    do {
      let folder = try await service.createFolderAsync(
        name: name,
        parentID: parentID,
        defaultCorpusRole: defaultCorpusRole
      )
      var updated = folders
      updated.append(folder)
      updated.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      folders = updated
      if selectAfterCreate {
        folderScope = .folder(folder.id)
      }
      ensureVisibleSelection()
      statusMessage = "已创建资料文件夹“\(folder.name)”。"
      lastError = nil
      return folder
    } catch {
      lastError = error.localizedDescription
      statusMessage = "新建文件夹失败：\(error.localizedDescription)"
      return nil
    }
  }

  public func moveFolder(id: UUID, toParentID parentID: UUID?) async {
    await enqueueKnowledgeIO { [weak self] in
      await self?.moveFolderAsync(id: id, toParentID: parentID)
    }
  }

  public func deleteFolder(id: UUID) async {
    let name = folder(id: id)?.name ?? "文件夹"
    await enqueueKnowledgeIO { [weak self] in
      await self?.deleteFolderAsync(id: id, name: name)
    }
  }

  private func deleteFolderAsync(id: UUID, name: String) async {
    let parentID = folder(id: id)?.parentID
    do {
      try await service.deleteFolderAsync(id: id)
      folders = folders.compactMap { folder in
        guard folder.id != id else { return nil }
        var copy = folder
        if copy.parentID == id { copy.parentID = parentID }
        return copy
      }
      var updatedDocuments = documents
      for index in updatedDocuments.indices where updatedDocuments[index].folderID == id {
        updatedDocuments[index].folderID = parentID
      }
      documents = updatedDocuments
      searchResults = searchResults.map { result in
        guard result.document.folderID == id else { return result }
        var updated = result
        updated.document.folderID = parentID
        return updated
      }
      if folderScope == .folder(id) {
        folderScope = parentID.map(KnowledgeFolderScope.folder) ?? .unfiled
      }
      ensureVisibleSelection()
      let destination = folder(id: parentID)?.name ?? "未分类"
      statusMessage = "已删除“\(name)”，其中资料已移到\(destination)。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "删除文件夹失败：\(error.localizedDescription)"
    }
  }

  private func moveFolderAsync(id: UUID, toParentID parentID: UUID?) async {
    do {
      _ = try await service.moveFolderAsync(id: id, parentID: parentID)
      folders = try await service.foldersAsync()
      ensureVisibleSelection()
      statusMessage = "已更新文件夹层级。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "移动文件夹失败：\(error.localizedDescription)"
    }
  }

  public func setFolderDefaultCorpusRole(
    _ role: KnowledgeCorpusRole?,
    folderID: UUID,
    applyToExisting: Bool = false
  ) async {
    await enqueueKnowledgeIO { [weak self] in
      await self?.setFolderDefaultCorpusRoleAsync(
        role,
        folderID: folderID,
        applyToExisting: applyToExisting
      )
    }
  }

  private func setFolderDefaultCorpusRoleAsync(
    _ role: KnowledgeCorpusRole?,
    folderID: UUID,
    applyToExisting: Bool
  ) async {
    do {
      let updatedFolder = try await service.setFolderDefaultCorpusRoleAsync(
        role,
        folderID: folderID
      )
      folders = folders.map { $0.id == folderID ? updatedFolder : $0 }
      if applyToExisting, let role {
        let descendantIDs = KnowledgeFolder.descendantFolderIDs(of: folderID, in: folders)
        let targetDocumentIDs = Set(
          documents.compactMap { document -> UUID? in
            guard let docFolderID = document.folderID, descendantIDs.contains(docFolderID) else {
              return nil
            }
            return document.id
          }
        )
        if !targetDocumentIDs.isEmpty {
          await setCorpusRoleAsync(role, documentIDs: targetDocumentIDs)
          return
        }
      }
      statusMessage =
        role.map { "已将“\(updatedFolder.name)”默认语料角色设为\($0.displayName)。" }
        ?? "已清除“\(updatedFolder.name)”的默认语料角色。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "设置文件夹默认语料角色失败：\(error.localizedDescription)"
    }
  }

  public func setCorpusRole(_ role: KnowledgeCorpusRole, documentID: UUID) async {
    await setCorpusRole(role, documentIDs: Set([documentID]))
  }

  public func setCorpusRole(_ role: KnowledgeCorpusRole, documentIDs: Set<UUID>) async {
    guard !documentIDs.isEmpty else { return }
    await enqueueKnowledgeIO { [weak self] in
      await self?.setCorpusRoleAsync(role, documentIDs: documentIDs)
    }
  }

  private func setCorpusRoleAsync(_ role: KnowledgeCorpusRole, documentIDs: Set<UUID>) async {
    do {
      try await service.setCorpusRoleAsync(role, documentIDs: documentIDs)
      let now = Date()
      documents = documents.map { document in
        guard documentIDs.contains(document.id) else { return document }
        var updated = document
        updated.allowsRemoteAIUse = role.allowsRemoteAIUse
        if role.allowsRemoteAIUse {
          updated.allowsLocalSemanticIndex = true
        }
        updated.updatedAt = now
        return updated
      }
      var updatedPins = pinnedDocumentIDs
      if role.isPinnedToAI {
        updatedPins.formUnion(documentIDs)
      } else {
        updatedPins.subtract(documentIDs)
      }
      pinnedDocumentIDs = updatedPins
      searchResults = searchResults.map { result in
        guard documentIDs.contains(result.document.id) else { return result }
        var updated = result
        updated.document.allowsRemoteAIUse = role.allowsRemoteAIUse
        if role.allowsRemoteAIUse {
          updated.document.allowsLocalSemanticIndex = true
        }
        updated.document.updatedAt = now
        return updated
      }
      ensureVisibleSelection()
      statusMessage =
        documentIDs.count == 1
        ? "已将资料设为“\(role.displayName)”。"
        : "已将 \(documentIDs.count) 条资料设为“\(role.displayName)”。"
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      statusMessage = "语料角色设置失败：\(error.localizedDescription)"
    }
  }

  @discardableResult
  public func createQuickNote(inFolderID folderID: UUID?) async -> KnowledgeNote? {
    guard let saved = await createNote(KnowledgeNote()) else { return nil }
    if let folderID {
      await moveDocument(saved.id, to: folderID)
      if let role = effectiveDefaultCorpusRole(forFolderID: folderID) {
        await setCorpusRole(role, documentID: saved.id)
      }
    }
    return saved
  }

  /// Returns the navigation counts from one document-revision snapshot. The
  /// saved-collection input replaces, rather than accumulates, the cached
  /// rules so AppStorage edits cannot grow the cache without bound.
  public func navigationSnapshot(
    savedCollections: [KnowledgeSavedCollection]
  ) -> KnowledgeNavigationSnapshot {
    let now = Date()
    let calendar = Calendar.current
    let documentSnapshot = navigationDocumentSnapshot(now: now, calendar: calendar)

    guard navigationSavedCollectionsCache != savedCollections else {
      return documentSnapshot.withSavedCollectionCounts(navigationSavedCollectionCounts)
    }

    var counts: [KnowledgeSavedCollection: Int] = [:]
    for collection in savedCollections {
      counts[collection] = 0
    }
    for document in documents {
      for collection in savedCollections
      where smartCollectionService.matches(
        document,
        rules: collection.rules,
        matchMode: collection.matchMode,
        now: now,
        calendar: calendar
      ) {
        counts[collection, default: 0] += 1
      }
    }
    #if DEBUG
      navigationSavedCollectionCountBuildCount += 1
    #endif
    navigationSavedCollectionsCache = savedCollections
    navigationSavedCollectionCounts = counts
    return documentSnapshot.withSavedCollectionCounts(counts)
  }

  #if DEBUG
    var navigationSavedCollectionCacheEntryCount: Int {
      navigationSavedCollectionsCache.isEmpty ? 0 : 1
    }
  #endif

  func navigationDocumentSnapshot() -> KnowledgeNavigationSnapshot {
    let now = Date()
    return navigationDocumentSnapshot(now: now, calendar: .current)
  }

  private func navigationDocumentSnapshot(
    now: Date,
    calendar: Calendar
  ) -> KnowledgeNavigationSnapshot {
    let day = calendar.startOfDay(for: now)
    if navigationSnapshotRevision == navigationRevision,
      navigationSnapshotDay == day
    {
      return navigationSnapshot
    }

    var unfiledDocumentCount = 0
    var directFolderDocumentCounts: [UUID: Int] = [:]
    var corpusRoleCounts: [KnowledgeCorpusRole: Int] = [:]
    for document in documents {
      if let folderID = document.folderID {
        directFolderDocumentCounts[folderID, default: 0] += 1
      } else {
        unfiledDocumentCount += 1
      }
      let role = corpusRole(for: document)
      corpusRoleCounts[role, default: 0] += 1
    }
    let recursiveFolderDocumentCounts = KnowledgeFolder.recursiveCounts(
      direct: directFolderDocumentCounts,
      byID: Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) }))
    let snapshot = KnowledgeNavigationSnapshot(
      documentCount: documents.count,
      unfiledDocumentCount: unfiledDocumentCount,
      folderDocumentCounts: recursiveFolderDocumentCounts,
      directFolderDocumentCounts: directFolderDocumentCounts,
      corpusRoleCounts: corpusRoleCounts,
      smartCollections: smartCollectionService.collections(
        for: documents,
        now: now,
        calendar: calendar
      )
    )
    #if DEBUG
      navigationSnapshotBuildCount += 1
    #endif
    navigationSnapshotRevision = navigationRevision
    navigationSnapshotDay = day
    navigationSnapshot = snapshot
    navigationSavedCollectionsCache = []
    navigationSavedCollectionCounts = [:]
    return snapshot
  }
}

extension KnowledgeNavigationSnapshot {
  fileprivate func withSavedCollectionCounts(
    _ savedCollectionCounts: [KnowledgeSavedCollection: Int]
  ) -> KnowledgeNavigationSnapshot {
    KnowledgeNavigationSnapshot(
      documentCount: documentCount,
      unfiledDocumentCount: unfiledDocumentCount,
      folderDocumentCounts: folderDocumentCounts,
      directFolderDocumentCounts: directFolderDocumentCounts,
      corpusRoleCounts: corpusRoleCounts,
      smartCollections: smartCollections,
      savedCollectionCounts: savedCollectionCounts
    )
  }
}
