import PublishingWorkbenchCore
import SwiftUI

struct KnowledgeSourceListColumn: View {
  @Environment(\.workbenchAccentColor) var workbenchAccentColor
  @EnvironmentObject private var sceneCommandRouter: WorkspaceSceneCommandRouter
  @ObservedObject private var externalImport = ExternalKnowledgeImportCoordinator.shared
  @State private var sceneCommandOwnerID = UUID()
  let store: WorkbenchStore
  @ObservedObject var knowledge: KnowledgeStore
  @Environment(\.openSettings) var openSettings
  @Environment(\.openWindow) var openWindow
  @Environment(\.settingsWorkspaceCommandAction) var settingsWorkspaceCommandAction
  @State var searchText = ""
  @State var isImportPresented = false
  @State var isNoteTransferPresented = false
  @State var isArchivedNotesPresented = false
  @State var noteEditor: KnowledgeNote?
  @State var folderEditorMode: FolderEditorMode = .create(
    parentID: nil,
    moveDocumentIDsAfterCreate: []
  )
  @State var folderName = ""
  @State var isFolderEditorPresented = false
  @State var folderPendingDeletion: KnowledgeFolder?
  @State var isFolderDeleteConfirmationPresented = false
  @State var documentPendingDeletion: KnowledgeDocument?
  @State var isDocumentDeleteConfirmationPresented = false
  @State var selectedDocumentIDs = Set<UUID>()
  @State var isRecycleBinPresented = false
  @State var isHealthPresented = false
  @State var isBatchRecycleConfirmationPresented = false
  @State var isInboxCleanupConfirmationPresented = false
  @State var isBatchTagEditorPresented = false
  @State var isImageBatchExportPresented = false
  @State var batchTags = ""
  @State var tagEditorTargetIDs = Set<UUID>()
  @State var importDestinationOverride: KnowledgeImportDestination?
  @State var metadataEditorDocument: KnowledgeDocument?
  @State var isQuickCapturePresented = false
  @State var hoveredDocumentID: UUID?
  @State var listPresentation: KnowledgeSourceListPresentationSnapshot
  @FocusState var isSearchFocused: Bool

  init(store: WorkbenchStore, knowledge: KnowledgeStore) {
    self.store = store
    self.knowledge = knowledge
    _listPresentation = State(
      initialValue: KnowledgeSourceListPresentationSnapshot.make(knowledge: knowledge)
    )
  }

  var body: some View {
    columnWithSheets
      .alert(folderEditorTitle, isPresented: $isFolderEditorPresented) {
        TextField(String(localized: "文件夹名称"), text: $folderName)
          .accessibilityLabel("文件夹名称")
        Button(folderEditorActionTitle) {
          commitFolderEditor()
        }
        .disabled(folderName.trimmedForPublishing.isEmpty)
        Button("取消", role: .cancel) {}
      } message: {
        Text("文件夹仅用于整理本机资料，不会改变原始文件。")
      }
      .confirmationDialog(
        String(localized: "删除资料文件夹？"),
        isPresented: $isFolderDeleteConfirmationPresented,
        titleVisibility: .visible
      ) {
        if let folderPendingDeletion {
          Button(
            String(
              format: String(localized: "删除“%@”"),
              folderPendingDeletion.name
            ),
            role: .destructive
          ) {
            Task { await knowledge.deleteFolder(id: folderPendingDeletion.id) }
            self.folderPendingDeletion = nil
          }
        }
        Button("取消", role: .cancel) {
          folderPendingDeletion = nil
        }
      } message: {
        if let parentID = folderPendingDeletion?.parentID,
          let parentName = knowledge.folder(id: parentID)?.name
        {
          Text("文件夹中的资料和子文件夹不会被删除，而是上移到“\(parentName)”。")
        } else {
          Text("文件夹中的资料不会被删除，而是移到“未分类”。")
        }
      }
      .confirmationDialog(
        documentDeletionConfirmationTitle,
        isPresented: $isDocumentDeleteConfirmationPresented,
        titleVisibility: .visible
      ) {
        Button("移到回收站", role: .destructive) {
          confirmDocumentDeletion()
        }
        Button("取消", role: .cancel) {
          documentPendingDeletion = nil
        }
      } message: {
        Text("资料会移到回收站并停止参与搜索与 AI 检索；本地副本会保留，之后可以恢复。")
      }
      .alert(
        tagEditorTargetIDs.count > 1 ? "批量添加标签" : "添加标签",
        isPresented: $isBatchTagEditorPresented
      ) {
        TextField("标签，用逗号分隔", text: $batchTags)
          .accessibilityLabel("批量标签")
        Button("添加") { confirmBatchTags() }
          .disabled(parsedBatchTags.isEmpty)
        Button("取消", role: .cancel) {
          batchTags = ""
          tagEditorTargetIDs = []
        }
      } message: {
        Text("新标签会追加到所选资料，已有标签不会被删除。")
      }
      .confirmationDialog(
        "移除无法导入的系统共享项？",
        isPresented: $isInboxCleanupConfirmationPresented,
        titleVisibility: .visible
      ) {
        Button("移除异常项", role: .destructive) {
          externalImport.discardFailedInboxEntries()
        }
        Button("取消", role: .cancel) {}
      } message: {
        Text("这些暂存项在导入资料库时失败，移除后将不再重试。")
      }
      .confirmationDialog(
        "将所选资料移到回收站？",
        isPresented: $isBatchRecycleConfirmationPresented,
        titleVisibility: .visible
      ) {
        Button("移到回收站", role: .destructive) {
          confirmBatchRecycle()
        }
        Button("取消", role: .cancel) {}
      } message: {
        Text("共 \(selectedDocumentIDs.count) 条资料。移入后可以从回收站恢复。")
      }
      .onAppear {
        searchText = knowledge.searchText
        refreshListPresentationSnapshot()
        synchronizeListSelection()
      }
      .onChange(of: knowledge.searchText) { _, value in
        if searchText != value { searchText = value }
      }
      .onChange(of: knowledge.selectedDocumentID) { _, _ in
        synchronizeListSelection()
      }
      .onChange(of: knowledge.folderScope) { _, _ in
        retainVisibleBatchSelection()
      }
      .onChange(of: knowledge.listPresentationRevision) { _, _ in
        refreshListPresentationSnapshot()
        retainVisibleBatchSelection()
      }
      .onChange(of: knowledge.isSearching) { wasSearching, isSearching in
        guard wasSearching, !isSearching,
          !searchText.trimmedForPublishing.isEmpty
        else { return }
        refreshListPresentationSnapshot()
        let documentCount = Set(listPresentation.searchResults.map { $0.document.id }).count
        EditorAccessibilityAnnouncementCenter.announce(
          listPresentation.searchResults.isEmpty
            ? "搜索完成，没有匹配资料。"
            : "搜索完成，共 \(documentCount) 条资料、\(listPresentation.searchResults.count) 个命中片段。",
          priority: .medium
        )
      }
      .onExitCommand(perform: exitBatchSelection)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("knowledge-source-list")
      .onAppear {
        sceneCommandRouter.registerKnowledgeLibrary(
          commandActions,
          owner: sceneCommandOwnerID
        )
      }
      .onDisappear {
        sceneCommandRouter.unregisterKnowledgeLibrary(owner: sceneCommandOwnerID)
      }
  }

  private var columnWithSheets: some View {
    VStack(spacing: 0) {
      knowledgeHeader
        .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
        .padding(.vertical, WorkspaceSidebarMetrics.headerVerticalPadding)

      if let inboxError = externalImport.inboxError {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text(inboxError)
            .font(.workbenchMetadata)
            .foregroundStyle(WorkbenchTheme.warning)
          HStack(spacing: WorkbenchSpacing.control) {
            Button("重试系统共享导入") {
              externalImport.scheduleInboxDrain()
            }
            .font(.workbenchMetadata)
            if !externalImport.failedInboxEntryNames.isEmpty {
              Button("移除异常项", role: .destructive) {
                isInboxCleanupConfirmationPresented = true
              }
              .font(.workbenchMetadata)
              .accessibilityIdentifier("knowledge-inbox-discard-failed")
            }
          }
        }
        .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
        .padding(.bottom, WorkbenchSpacing.control)
      }

      KnowledgeCollectionNavigationView(
        knowledge: knowledge,
        onCreateFolder: { beginCreatingFolder(parentID: $0) },
        onRenameFolder: beginRenamingFolder,
        onDeleteFolder: requestFolderDeletion,
        onCreateNoteInFolder: beginQuickNoteInFolder,
        onImportIntoFolder: beginImportingIntoFolder
      )
      .padding(.top, WorkbenchSpacing.tight)
      .padding(.bottom, WorkbenchSpacing.icon)
      .background(WorkbenchBackgroundStyle.card)

      knowledgeListToolbar
        .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
        .padding(.top, WorkbenchSpacing.control)
        .padding(.bottom, WorkbenchSpacing.control)

      documentList
    }
    // An empty library renders no list; keep the header pinned to the top
    // instead of letting the sidebar center the remaining controls.
    .frame(maxHeight: .infinity, alignment: .top)
    .sheet(isPresented: $isImportPresented, onDismiss: { importDestinationOverride = nil }) {
      KnowledgeImportAssistantView(
        knowledge: knowledge,
        importDestination: resolvedImportDestination
      )
    }
    .sheet(item: $metadataEditorDocument) { document in
      KnowledgeMetadataEditorView(document: document) { metadata in
        await knowledge.updateMetadata(documentID: document.id, metadata: metadata)
      }
    }
    .sheet(isPresented: $isNoteTransferPresented) {
      KnowledgeNoteTransferSheet(
        knowledge: knowledge,
        selectedDocumentIDs: selectedDocumentIDs
      )
    }
    .sheet(isPresented: $isArchivedNotesPresented) {
      KnowledgeArchivedNotesSheet(knowledge: knowledge)
    }
    .sheet(item: $noteEditor) { note in
      KnowledgeNoteEditorView(
        note: note,
        expectedContentRevision: knowledge.noteEditRevision(note),
        onSave: { updated, expectedRevision in
          await knowledge.saveNoteEditorDraft(updated, expectedContentRevision: expectedRevision)
        },
        onCreateConflictCopy: { copy in
          guard let saved = await knowledge.createNote(copy) else { return nil }
          return (saved, knowledge.noteEditRevision(saved))
        }
      )
    }
    .sheet(isPresented: $isRecycleBinPresented) {
      KnowledgeRecycleBinView(knowledge: knowledge)
    }
    .sheet(isPresented: $isHealthPresented) {
      KnowledgeLibraryHealthView(knowledge: knowledge)
    }
    .sheet(isPresented: $isImageBatchExportPresented) {
      KnowledgeImageBatchExportSheet(
        knowledge: knowledge,
        documentIDs: selectedDocumentIDs,
        isPresented: $isImageBatchExportPresented
      )
    }
  }
}
