import AppKit
import PublishingWorkbenchCore
import SwiftUI

extension WritingDraftColumn {
  var deleteConfirmationPresented: Binding<Bool> {
    Binding(
      get: { draftPendingDeletion != nil },
      set: { isPresented in
        if !isPresented {
          draftPendingDeletion = nil
        }
      }
    )
  }

  var skeletonPlaceholderCount: Int {
    8
  }

  var selectedDraftForDeletion: ArticleDraft? {
    guard let selectedDraftID else {
      return nil
    }
    return draftListCache.renderedDraft(for: selectedDraftID)
  }

  var writingDraftCommandActions: WritingDraftCommandActions {
    WritingDraftCommandActions(
      createDraft: {
        store.createDraft()
      },
      createGeneralDraft: {
        store.createGeneralDraft()
      },
      presentTemplatePicker: {
        isTemplatePickerPresented = true
      },
      focusSearch: {
        isSearchFieldFocused = true
      },
      openVersionHistory: {
        store.flushDraftBodyEditorBuffers()
        openDataManagement(.drafts)
      },
      selectPreviousDraft: {
        selectDraft(byOffset: -1)
      },
      selectNextDraft: {
        selectDraft(byOffset: 1)
      }
    )
  }

  var draftListEmptyState: some View {
    VStack(spacing: 10) {
      Image(
        systemName: draftListCache.sourceDraftIDs.isEmpty
          ? "doc.badge.plus" : "doc.text.magnifyingglass"
      )
      .font(.system(size: WorkbenchIconSize.section))
      .foregroundStyle(.workbenchSecondary)

      Text(draftListEmptyTitle)
        .font(.workbenchHeadline)

      Text(draftListEmptyMessage)
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .multilineTextAlignment(.center)

      if draftListCache.sourceDraftIDs.isEmpty {
        Button(emptyStateActionTitle) {
          if store.draftListContentScope == .general {
            store.createGeneralDraft()
          } else {
            store.createDraft()
          }
        }
        .workbenchProminentActionStyle()
      } else {
        Button("清除搜索与筛选") {
          searchText = ""
          filter = .all
        }
        .buttonStyle(.bordered)
      }
    }
    .frame(maxWidth: .infinity, minHeight: 220)
    .listRowInsets(
      EdgeInsets(
        top: WorkbenchSpacing.page, leading: WorkbenchSpacing.content,
        bottom: WorkbenchSpacing.page, trailing: WorkbenchSpacing.content)
    )
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
    .accessibilityElement(children: .contain)
  }

  private var draftListEmptyTitle: LocalizedStringKey {
    guard draftListCache.sourceDraftIDs.isEmpty else { return "没有匹配的文章" }
    return store.draftListContentScope == .general ? "还没有仅本地草稿" : "还没有文章"
  }

  private var draftListEmptyMessage: LocalizedStringKey {
    guard draftListCache.sourceDraftIDs.isEmpty else {
      return "尝试清除搜索词或切换筛选条件。"
    }
    return store.draftListContentScope == .general
      ? "新建后可跨站点复用，复制到目标站点后再发布。"
      : "新建文章后即可开始写作。"
  }

  private var emptyStateActionTitle: LocalizedStringKey {
    store.draftListContentScope == .general ? "新建仅本地草稿" : "新建站点文章"
  }

  func requestDelete(_ draft: ArticleDraft) {
    draftPendingDeletion = draft
  }

  func requestUnpublish(_ draft: ArticleDraft) {
    draftPendingUnpublish = draft
  }

  func requestDeleteSelectedDraft() {
    guard let draft = selectedDraftForDeletion else {
      return
    }
    requestDelete(draft)
  }

  func updateDraftSelection(_ newSelection: Set<UUID>) {
    let previousSelection = selectedDraftIDs
    selectedDraftIDs = newSelection

    let newlySelectedID = newSelection.subtracting(previousSelection).first
    let primaryID =
      newlySelectedID
      ?? selectedDraftID.flatMap { newSelection.contains($0) ? $0 : nil }
      ?? newSelection.first
    if selectedDraftID != primaryID {
      onSelectDraft(primaryID)
    }
  }

  func synchronizeDraftSelectionFromWindow() {
    guard let selectedDraftID else {
      selectedDraftIDs = []
      return
    }
    if !selectedDraftIDs.contains(selectedDraftID) {
      selectedDraftIDs = [selectedDraftID]
    }
  }

  func synchronizeDraftSelection(with drafts: [ArticleDraft]) {
    synchronizeDraftSelection(withDraftIDs: drafts.map(\.id))
  }

  func synchronizeDraftSelection(withDraftIDs draftIDs: [UUID]) {
    let availableIDs = Set(draftIDs)
    selectedDraftIDs.formIntersection(availableIDs)
    synchronizeDraftSelectionFromWindow()
  }

  func transferDraftIDs(for draft: ArticleDraft) -> [UUID] {
    if selectedDraftIDs.count > 1 && selectedDraftIDs.contains(draft.id) {
      return Array(selectedDraftIDs)
    }
    return [draft.id]
  }

  /// Drafts only move between the local-only library and the active site.
  var currentSiteTransferTarget: SiteProfile? {
    let profile = store.activeProfile
    return profile.purpose == .generalDraftBackup ? nil : profile
  }

  func presentDraftOwnershipTransfer(
    draftIDs: [UUID],
    operation: DraftOwnershipTransferOperation,
    targetProfileID: UUID? = nil
  ) {
    guard !draftIDs.isEmpty else { return }
    draftOwnershipTransferPlan = store.draftOwnershipTransferPlan(
      draftIDs: draftIDs,
      operation: operation,
      targetProfileID: targetProfileID
    )
  }

  func openDataManagement(_ section: DataManagementSection) {
    SettingsNavigation.present(
      destination: .data(SettingsDataDestination(rawValue: section.rawValue) ?? .drafts),
      workspaceAction: settingsWorkspaceCommandAction
    ) {
      openSettings()
    }
  }

  func applyDraftOwnershipTransfer(_ plan: DraftOwnershipTransferPlan) -> Bool {
    guard let result = store.applyDraftOwnershipTransfer(plan) else {
      return false
    }
    selectedDraftIDs = Set(result.affectedDraftIDs)
    registerDraftOwnershipUndo(result)
    return true
  }

  private func registerDraftOwnershipUndo(_ result: DraftOwnershipTransferResult) {
    let undoID = result.undoID
    undoManager?.registerUndo(withTarget: store) { target in
      // NSUndoManager invokes handlers synchronously on AppKit's main run loop.
      // This handler is registered from the MainActor UI path, so preserve that
      // synchronous contract while adapting the old SDK's nonisolated callback.
      MainActor.assumeIsolated {
        _ = target.undoLatestDraftOwnershipTransfer(expectedUndoID: undoID)
      }
    }
    undoManager?.setActionName(draftOwnershipUndoActionName(for: result.operation))
  }

  private func draftOwnershipUndoActionName(
    for operation: DraftOwnershipTransferOperation
  ) -> String {
    switch operation {
    case .moveToSite:
      return String(localized: "移动草稿归属")
    case .copyToSite:
      return String(localized: "复制草稿到站点")
    case .moveToGeneral:
      return String(localized: "转为仅本地草稿")
    }
  }

  private func selectDraft(byOffset offset: Int) {
    let filteredDraftIDs = draftListCache.filteredDraftIDs
    guard !filteredDraftIDs.isEmpty else {
      return
    }

    guard let selectedDraftID,
      let currentIndex = filteredDraftIDs.firstIndex(of: selectedDraftID)
    else {
      let targetIndex = offset >= 0 ? 0 : (filteredDraftIDs.count - 1)
      onSelectDraft(filteredDraftIDs[targetIndex])
      return
    }

    let targetIndex = currentIndex + offset
    if targetIndex < 0 {
      if let lastDraftID = filteredDraftIDs.last {
        onSelectDraft(lastDraftID)
      }
    } else if targetIndex >= filteredDraftIDs.count {
      if let firstDraftID = filteredDraftIDs.first {
        onSelectDraft(firstDraftID)
      }
    } else {
      onSelectDraft(filteredDraftIDs[targetIndex])
    }
  }

  @ViewBuilder
  func draftContextMenu(for draft: ArticleDraft) -> some View {
    let actionDraft = liveDraft(for: draft) ?? draft
    let profile = store.profile(for: actionDraft)
    let markdownPath = profile.markdownPath(for: actionDraft)
    let trimmedSlug = actionDraft.slug.trimmingCharacters(in: .whitespacesAndNewlines)

    Button {
      onFocusDraft(draft.id, .writing)
    } label: {
      Label("编辑文章", systemImage: "square.and.pencil")
    }

    if let session = workspaceWindowSession {
      Button {
        session.openDraftInTab(draft.id, pinned: false) { section, activeID in
          store.selectSection(section)
          _ = store.activateDraftSelectionContext(activeID)
        }
      } label: {
        Label("在新标签页打开", systemImage: "plus.square.on.square")
      }

      Button {
        let isCurrentlyPinned = session.writingTabsState.isPinned(draft.id)
        if isCurrentlyPinned {
          session.writingTabsState.togglePin(draft.id)
        } else {
          session.openDraftInTab(draft.id, pinned: true) { section, activeID in
            store.selectSection(section)
            _ = store.activateDraftSelectionContext(activeID)
          }
        }
      } label: {
        let isPinned = session.writingTabsState.isPinned(draft.id)
        Label(
          isPinned ? "取消固定标签页" : "固定到标签栏",
          systemImage: isPinned ? "pin.slash" : "pin"
        )
      }

      if session.writingTabsState.primaryDraftID != draft.id {
        Button {
          session.openDraftInSplitComparison(draft.id) { section, activeID in
            store.selectSection(section)
            _ = store.activateDraftSelectionContext(activeID)
          }
        } label: {
          Label("在右侧并排对照", systemImage: "rectangle.split.2x1")
        }
      }
    }

    Button {
      openWindow(id: "content-popout", value: PopOutWindowTarget.draft(draft.id))
    } label: {
      Label("弹出为独立窗口", systemImage: "arrow.up.forward.app")
    }

    if !actionDraft.isGeneralDraft {
      Button {
        if let showPublishChecks {
          onFocusDraft(draft.id, .writing)
          showPublishChecks()
        } else {
          onFocusDraft(draft.id, .contentHealth)
        }
      } label: {
        Label("查看发布检查", systemImage: "checklist")
      }
    } else {
      Button {
        exportGeneralDraft(actionDraft)
      } label: {
        Label("导出 Markdown…", systemImage: "square.and.arrow.up")
      }
    }

    if !actionDraft.isGeneralDraft {
      Divider()

      if let fileURL = resolvedRepositoryFileURL(
        for: actionDraft,
        profile: profile,
        fallbackMarkdownPath: markdownPath
      ) {
        Button {
          NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        } label: {
          Label("在访达中显示", systemImage: "folder")
        }
      }

      if !markdownPath.isEmpty {
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(markdownPath, forType: .string)
        } label: {
          Label("复制相对路径", systemImage: "doc.on.doc")
        }
      }

      if !trimmedSlug.isEmpty {
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(trimmedSlug, forType: .string)
        } label: {
          Label("复制固定链接（Slug）", systemImage: "link")
        }
      }
    }

    Divider()

    draftOwnershipActions(for: actionDraft)

    if actionDraft.isGeneralDraft {
      generalDraftFolderActions(for: actionDraft)
    }

    Button {
      onFocusDraft(draft.id, .images)
    } label: {
      Label("在图片工作台检查此文", systemImage: "photo.on.rectangle")
    }

    Divider()

    if !actionDraft.isGeneralDraft,
      actionDraft.repositoryPath?.trimmedForPublishing.nilIfEmpty != nil
    {
      Button(role: .destructive) {
        guard let currentDraft = liveDraft(for: actionDraft) else { return }
        requestUnpublish(currentDraft)
      } label: {
        Label("从网站下线…", systemImage: "globe.badge.chevron.backward")
      }

      Button {
        guard let currentDraft = liveDraft(for: actionDraft) else { return }
        requestDelete(currentDraft)
      } label: {
        Label("仅移到回收站…", systemImage: "trash")
      }
    } else {
      Button(role: .destructive) {
        guard let currentDraft = liveDraft(for: actionDraft) else { return }
        requestDelete(currentDraft)
      } label: {
        Label("删除文章", systemImage: "trash")
      }
    }
  }

  private func resolvedRepositoryFileURL(
    for draft: ArticleDraft,
    profile: SiteProfile,
    fallbackMarkdownPath: String
  ) -> URL? {
    let repoRoot = profile.localRepositoryRootPath
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !repoRoot.isEmpty else { return nil }
    let relativePath =
      draft.repositoryPath?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
      ?? fallbackMarkdownPath
    guard !relativePath.isEmpty else { return nil }
    let candidateURL = URL(fileURLWithPath: repoRoot).appendingPathComponent(relativePath)
    return FileManager.default.fileExists(atPath: candidateURL.path) ? candidateURL : nil
  }
}
