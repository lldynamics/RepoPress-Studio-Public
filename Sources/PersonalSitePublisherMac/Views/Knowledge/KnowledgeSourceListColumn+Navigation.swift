import PublishingCoreSupport
import PublishingKnowledgeCore
import SwiftUI

extension KnowledgeSourceListColumn {
  func documentFolderMenu(
    _ document: KnowledgeDocument,
    usesDocumentListSelection: Bool = true
  ) -> some View {
    let targetIDs = KnowledgeSourceListContextActionSelection.documentIDs(
      contextDocumentID: document.id,
      selectedDocumentIDs: selectedDocumentIDs,
      isDocumentListSelectionActive: usesDocumentListSelection
    )
    let folderEntries = KnowledgeFolder.flattenedTree(from: knowledge.folders)
    return Menu(String(localized: "移动到文件夹")) {
      Button {
        moveContextDocuments(targetIDs, to: nil)
      } label: {
        Label(
          String(localized: "未分类"),
          systemImage: document.folderID == nil ? "checkmark" : "tray"
        )
      }
      if !folderEntries.isEmpty {
        Divider()
        ForEach(folderEntries) { entry in
          Button {
            moveContextDocuments(targetIDs, to: entry.folder.id)
          } label: {
            Label(
              String(repeating: "　", count: entry.depth) + entry.folder.name,
              systemImage: document.folderID == entry.folder.id ? "checkmark" : "folder"
            )
          }
        }
      }
      Divider()
      Button {
        beginCreatingFolder(parentID: activeFolderID, moveDocumentIDsAfterCreate: targetIDs)
      } label: {
        Label("新建文件夹并移入…", systemImage: "folder.badge.plus")
      }
    }
  }

  private func moveContextDocuments(
    _ documentIDs: Set<UUID>,
    to folderID: UUID?
  ) {
    Task {
      await knowledge.moveDocuments(documentIDs, to: folderID)
      retainVisibleBatchSelection()
    }
  }

  var activeFolderID: UUID? {
    if case .folder(let folderID) = knowledge.folderScope {
      return folderID
    }
    return nil
  }

  var resolvedImportDestination: KnowledgeImportDestination {
    if let importDestinationOverride {
      return importDestinationOverride
    }
    if let activeFolderID {
      return .folder(activeFolderID)
    }
    if case .unfiled = knowledge.folderScope {
      return .unfiled
    }
    return .preserveExisting
  }

  var selectedFolderTitle: String {
    switch knowledge.folderScope {
    case .all:
      String(localized: "全部资料")
    case .unfiled:
      String(localized: "未分类")
    case .corpusRole(let role):
      role.localizedDisplayName
    case .folder(let folderID):
      knowledge.folderDisplayPath(for: folderID) ?? String(localized: "资料文件夹")
    case .smartCollection(let rule):
      rule.localizedDisplayName
    case .savedCollection(let collection):
      collection.name
    }
  }

  @ViewBuilder
  var emptyFolderState: some View {
    let showsImportAction = !knowledge.documents.isEmpty
    if knowledge.kindFilter != .all {
      EmptyStateView(
        title: "没有符合类型筛选的资料",
        message: "当前筛选为“\(knowledge.kindFilter.localizedDisplayName)”。",
        systemImage: "line.3.horizontal.decrease.circle",
        density: .inline,
        actionTitle: "显示全部类型",
        actionSystemImage: "square.grid.2x2",
        action: { knowledge.setKindFilter(.all) }
      )
    } else {
      switch knowledge.folderScope {
      case .all where knowledge.documents.isEmpty:
        EmptyView()
      case .all:
        EmptyStateView(
          title: "还没有资料",
          message: "导入资料，或从其他文件夹移动到这里。",
          systemImage: "books.vertical",
          density: .inline,
          actionTitle: showsImportAction ? "导入资料" : nil,
          actionSystemImage: "plus",
          action: showsImportAction ? { beginImportingIntoFolder(nil) } : nil
        )
      case .unfiled:
        EmptyStateView(
          title: "没有未分类资料",
          message: "导入资料，或从其他文件夹移动到这里。",
          systemImage: "tray",
          density: .inline,
          actionTitle: showsImportAction ? "导入资料" : nil,
          actionSystemImage: "plus",
          action: showsImportAction ? { beginImportingIntoFolder(nil) } : nil
        )
      case .corpusRole(let role):
        EmptyStateView(
          title: "还没有“\(role.localizedDisplayName)”资料",
          message: "在列表右键菜单或右侧详情栏即可调整资料的 AI 语料角色。",
          systemImage: role.systemImage,
          density: .inline,
          actionTitle: "查看全部资料",
          actionSystemImage: "books.vertical",
          action: { knowledge.setFolderScope(.all) }
        )
      case .folder(let folderID):
        EmptyStateView(
          title: "此文件夹还没有资料",
          message: "右键空白处可新建笔记、导入资料或创建子文件夹，也可直接拖拽资料到此文件夹。",
          systemImage: "folder",
          density: .inline,
          actionTitle: showsImportAction ? "导入资料" : nil,
          actionSystemImage: "plus",
          action: showsImportAction ? { beginImportingIntoFolder(folderID) } : nil
        )
      case .smartCollection, .savedCollection:
        EmptyStateView(
          title: "没有符合条件的资料",
          message: "智能集合会在资料元数据变化后自动更新。",
          systemImage: "line.3.horizontal.decrease.circle",
          density: .inline,
          actionTitle: "查看全部资料",
          actionSystemImage: "books.vertical",
          action: { knowledge.setFolderScope(.all) }
        )
      }
    }
  }

  var sortFieldBinding: Binding<KnowledgeDocumentSortField> {
    Binding(
      get: { knowledge.documentSort.field },
      set: { knowledge.setDocumentSortField($0) }
    )
  }

  var sortDirectionBinding: Binding<KnowledgeSortDirection> {
    Binding(
      get: { knowledge.documentSort.direction },
      set: { knowledge.setDocumentSortDirection($0) }
    )
  }

  var searchScopeBinding: Binding<KnowledgeSearchScope> {
    Binding(
      get: { knowledge.searchFilter.scope },
      set: { knowledge.setSearchScope($0) }
    )
  }

  var searchSignalBinding: Binding<KnowledgeSearchSignalFilter> {
    Binding(
      get: { knowledge.searchFilter.signal },
      set: { knowledge.setSearchSignalFilter($0) }
    )
  }

  var searchSortBinding: Binding<KnowledgeSearchResultSort> {
    Binding(
      get: { knowledge.searchFilter.sort },
      set: { knowledge.setSearchResultSort($0) }
    )
  }

  var folderEditorTitle: String {
    switch folderEditorMode {
    case .create(let parentID, let moveIDs):
      if !moveIDs.isEmpty {
        return String(localized: "新建文件夹并移入")
      }
      if let parentID, let parentName = knowledge.folder(id: parentID)?.name {
        return String(format: String(localized: "在“%@”下新建子文件夹"), parentName)
      }
      return String(localized: "新建资料文件夹")
    case .rename:
      return String(localized: "重命名资料文件夹")
    }
  }

  var folderEditorActionTitle: String {
    switch folderEditorMode {
    case .create(_, let moveIDs):
      moveIDs.isEmpty ? String(localized: "创建") : String(localized: "创建并移入")
    case .rename:
      String(localized: "保存")
    }
  }

  func beginCreatingFolder(
    parentID: UUID? = nil,
    moveDocumentIDsAfterCreate: Set<UUID> = []
  ) {
    folderEditorMode = .create(
      parentID: parentID,
      moveDocumentIDsAfterCreate: moveDocumentIDsAfterCreate
    )
    folderName = ""
    isFolderEditorPresented = true
  }

  func beginRenamingFolder(_ folder: KnowledgeFolder) {
    folderEditorMode = .rename(folder.id)
    folderName = folder.name
    isFolderEditorPresented = true
  }

  func requestFolderDeletion(_ folder: KnowledgeFolder) {
    folderPendingDeletion = folder
    isFolderDeleteConfirmationPresented = true
  }

  func commitFolderEditor() {
    let name = folderName
    switch folderEditorMode {
    case .create(let parentID, let moveIDs):
      Task {
        guard
          let created = await knowledge.createFolder(
            name: name,
            parentID: parentID,
            selectAfterCreate: moveIDs.isEmpty
          )
        else { return }
        if !moveIDs.isEmpty {
          await knowledge.moveDocuments(moveIDs, to: created.id)
          retainVisibleBatchSelection()
        }
      }
    case .rename(let folderID):
      Task { await knowledge.renameFolder(id: folderID, name: name) }
    }
  }

  func beginImportingIntoFolder(_ folderID: UUID?) {
    importDestinationOverride = folderID.map(KnowledgeImportDestination.folder) ?? .unfiled
    isImportPresented = true
  }

  func openDataManagement() {
    SettingsNavigation.present(
      destination: .data(.backup),
      workspaceAction: settingsWorkspaceCommandAction
    ) {
      openSettings()
    }
  }

  func beginQuickNote() {
    beginQuickNoteInFolder(activeFolderID)
  }

  func beginQuickNoteInFolder(_ folderID: UUID?) {
    Task {
      if let note = await knowledge.createQuickNote(inFolderID: folderID) {
        noteEditor = note
      }
    }
  }

  func beginEditingNote(_ document: KnowledgeDocument) {
    guard document.kind == .note else { return }
    Task {
      if let note = await knowledge.note(documentID: document.id) {
        noteEditor = note
      }
    }
  }

  var commandActions: KnowledgeLibraryCommandActions {
    KnowledgeLibraryCommandActions(
      focusSearch: {
        isSearchFocused = true
      },
      importSources: {
        isImportPresented = true
      },
      createNote: beginQuickNote,
      selectPreviousDocument: {
        selectRelativeDocument(offset: -1)
      },
      selectNextDocument: {
        selectRelativeDocument(offset: 1)
      }
    )
  }

  private func selectRelativeDocument(offset: Int) {
    if !searchText.trimmedForPublishing.isEmpty {
      selectRelativeSearchResult(offset: offset)
      return
    }
    let documents = listPresentation.documentRows.map(\.document)
    guard !documents.isEmpty else {
      EditorAccessibilityAnnouncementCenter.announce("资料列表为空。", priority: .low)
      return
    }
    let currentIndex = knowledge.selectedDocumentID.flatMap { selectedID in
      documents.firstIndex { $0.id == selectedID }
    }
    let baseIndex = currentIndex ?? (offset > 0 ? -1 : documents.count)
    let nextIndex = min(max(baseIndex + offset, 0), documents.count - 1)
    let document = documents[nextIndex]
    knowledge.selectDocument(document.id)
    EditorAccessibilityAnnouncementCenter.announce(
      "已选择资料：\(document.title)。第 \(nextIndex + 1) 条，共 \(documents.count) 条。",
      priority: .low
    )
  }

  private func selectRelativeSearchResult(offset: Int) {
    let results = listPresentation.searchResults
    guard !results.isEmpty else {
      EditorAccessibilityAnnouncementCenter.announce("没有搜索命中片段。", priority: .low)
      return
    }
    let currentIndex = knowledge.selectedSearchResult.flatMap { selected in
      results.firstIndex { $0.id == selected.id }
    }
    let baseIndex = currentIndex ?? (offset > 0 ? -1 : results.count)
    let nextIndex = min(max(baseIndex + offset, 0), results.count - 1)
    let result = results[nextIndex]
    knowledge.selectSearchResult(result)
    let hit = KnowledgeSearchPresentationService().presentation(
      for: result,
      query: knowledge.searchText
    )
    let reasons = hit.reasons.map { reason in
      switch reason {
      case .title: "标题命中"
      case .fullText: "全文命中"
      case .semantic: "语义命中"
      }
    }.joined(separator: "、")
    EditorAccessibilityAnnouncementCenter.announce(
      "\(result.document.title)，\(reasons)。第 \(nextIndex + 1) 个片段，共 \(results.count) 个。",
      priority: .low
    )
  }

  func refreshListPresentationSnapshot() {
    guard listPresentation.revision != knowledge.listPresentationRevision else { return }
    listPresentation = KnowledgeSourceListPresentationSnapshot.make(knowledge: knowledge)
  }
}
