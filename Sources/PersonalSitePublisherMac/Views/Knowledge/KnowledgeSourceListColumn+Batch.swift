import PublishingKnowledgeCore
import SwiftUI

extension KnowledgeSourceListColumn {
  var batchActionBar: some View {
    WorkbenchFlowLayout(spacing: WorkbenchSpacing.icon, lineSpacing: WorkbenchSpacing.tight) {
      Text("已选 \(selectedDocumentIDs.count) 条")
        .font(.workbenchMetadata.weight(.semibold))
        .monospacedDigit()
        .fixedSize()

      Button("完成") {
        exitBatchSelection()
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
      .font(.workbenchMetadata)
      .help("退出批量选择（Esc）")
      .accessibilityLabel("完成批量选择")

      Menu {
        Button("未分类") {
          Task {
            await knowledge.moveDocuments(selectedDocumentIDs, to: nil)
            retainVisibleBatchSelection()
          }
        }
        let entries = KnowledgeFolder.flattenedTree(from: knowledge.folders)
        if !entries.isEmpty { Divider() }
        ForEach(entries) { entry in
          Button(String(repeating: "　", count: entry.depth) + entry.folder.name) {
            Task {
              await knowledge.moveDocuments(selectedDocumentIDs, to: entry.folder.id)
              retainVisibleBatchSelection()
            }
          }
        }
        Divider()
        Button("新建文件夹并移入…") {
          beginCreatingFolder(
            parentID: activeFolderID,
            moveDocumentIDsAfterCreate: selectedDocumentIDs
          )
        }
      } label: {
        Image(systemName: "folder")
          .frame(width: 24, height: 24)
          .contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help("批量移动")
      .accessibilityLabel("批量移动所选资料")

      Menu {
        Button {
          beginAddingTags(to: selectedDocumentIDs)
        } label: {
          Label("添加标签…", systemImage: "plus")
        }
        let removableTags = batchRemovableTags
        if !removableTags.isEmpty {
          Menu {
            ForEach(removableTags, id: \.self) { tag in
              Button {
                let ids = selectedDocumentIDs
                Task { await knowledge.removeTags([tag], from: ids) }
              } label: {
                Label(tag, systemImage: "minus.circle")
              }
            }
          } label: {
            Label("移除标签", systemImage: "tag.slash")
          }
        }
      } label: {
        Image(systemName: "tag")
          .frame(width: 24, height: 24)
          .contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help("批量管理标签")
      .accessibilityLabel("批量管理标签")

      Menu {
        ForEach(KnowledgeCorpusRole.allCases) { role in
          Button {
            Task { await knowledge.setCorpusRole(role, documentIDs: selectedDocumentIDs) }
          } label: {
            Label(role.localizedDisplayName, systemImage: role.systemImage)
          }
        }
        Divider()
        Button("建立本地语义索引") {
          Task {
            await knowledge.setAllowsLocalSemanticIndex(true, documentIDs: selectedDocumentIDs)
          }
        }
        Button("关闭本地语义索引") {
          Task {
            await knowledge.setAllowsLocalSemanticIndex(false, documentIDs: selectedDocumentIDs)
          }
        }
      } label: {
        Image(systemName: "slider.horizontal.3")
          .frame(width: 24, height: 24)
          .contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help("批量设置资料权限")
      .accessibilityLabel("批量设置资料权限")

      Menu {
        Button {
          exportBatchSelection()
        } label: {
          Label("导出为 Markdown…", systemImage: "square.and.arrow.up")
        }
        Button {
          isImageBatchExportPresented = true
        } label: {
          Label("导出图片…", systemImage: "photo.badge.arrow.down")
        }
        .disabled(!selectedDocumentIDs.contains(where: isSelectedImageDocument))
        Button {
          let ids = selectedDocumentIDs
          Task { await knowledge.rebuildSemanticIndex(for: ids) }
        } label: {
          Label("重建语义索引", systemImage: "arrow.triangle.2.circlepath")
        }
      } label: {
        Image(systemName: "ellipsis.circle")
          .frame(width: 24, height: 24)
          .contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help("更多批量操作")
      .accessibilityLabel("更多批量操作")

      Button(role: .destructive) {
        isBatchRecycleConfirmationPresented = true
      } label: {
        Image(systemName: "trash")
          .foregroundStyle(WorkbenchTheme.risk)
          .frame(width: 24, height: 24)
          .contentShape(Rectangle())
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .help("移到回收站")
      .accessibilityLabel("将所选资料移到回收站")
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.control)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(workbenchAccentColor.opacity(0.06))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("批量操作，已选择 \(selectedDocumentIDs.count) 条资料")
  }

  var parsedBatchTags: [String] {
    batchTags
      .components(separatedBy: CharacterSet(charactersIn: ",，;；\n"))
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  func beginAddingTags(to documentIDs: Set<UUID>) {
    guard !documentIDs.isEmpty else { return }
    tagEditorTargetIDs = documentIDs
    batchTags = ""
    isBatchTagEditorPresented = true
  }

  func confirmBatchTags() {
    let tags = parsedBatchTags
    let targets = tagEditorTargetIDs.isEmpty ? selectedDocumentIDs : tagEditorTargetIDs
    batchTags = ""
    tagEditorTargetIDs = []
    Task { await knowledge.addTags(tags, to: targets) }
  }

  func confirmBatchRecycle() {
    let count = selectedDocumentIDs.count
    Task {
      guard await knowledge.moveToRecycleBin(selectedDocumentIDs) else { return }
      selectedDocumentIDs = []
      EditorAccessibilityAnnouncementCenter.announce(
        "已将 \(count) 条资料移到回收站。",
        priority: .medium
      )
    }
  }

  func exitBatchSelection() {
    guard selectedDocumentIDs.count > 1 else { return }
    if let selectedDocumentID = knowledge.selectedDocumentID {
      selectedDocumentIDs = [selectedDocumentID]
    } else {
      selectedDocumentIDs = []
    }
    EditorAccessibilityAnnouncementCenter.announce(
      "已退出批量选择。",
      priority: .low
    )
  }

  private func exportBatchSelection() {
    let ids = selectedDocumentIDs
    Task { @MainActor in
      guard
        let destinationURL = await KnowledgeBatchExportSelectionPanel.chooseDestinationDirectory()
      else { return }
      _ = await knowledge.exportDocuments(ids, to: destinationURL)
    }
  }

  private var batchRemovableTags: [String] {
    var seen = Set<String>()
    var tags: [String] = []
    for document in knowledge.documents where selectedDocumentIDs.contains(document.id) {
      for tag in document.tags {
        let key = tag.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        if seen.insert(key).inserted { tags.append(tag) }
      }
    }
    return tags.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
  }

  private func isSelectedImageDocument(_ documentID: UUID) -> Bool {
    knowledge.documents.contains { $0.id == documentID && $0.kind == .image }
  }

  func handleListSelectionChange(previous: Set<UUID>, current: Set<UUID>) {
    guard !current.isEmpty else {
      knowledge.selectDocument(nil)
      return
    }
    if let selectedID = knowledge.selectedDocumentID, current.contains(selectedID) {
      return
    }
    let newlySelected = current.subtracting(previous).first ?? current.first
    knowledge.selectDocument(newlySelected)
  }

  func synchronizeListSelection() {
    guard searchText.trimmedForPublishing.isEmpty else { return }
    guard let selectedID = knowledge.selectedDocumentID,
      listPresentation.documentRows.contains(where: { $0.id == selectedID })
    else {
      selectedDocumentIDs = []
      return
    }
    if selectedDocumentIDs.count <= 1 || !selectedDocumentIDs.contains(selectedID) {
      selectedDocumentIDs = [selectedID]
    }
  }

  func retainVisibleBatchSelection() {
    let visibleIDs = Set(listPresentation.documentRows.map(\.id))
    selectedDocumentIDs.formIntersection(visibleIDs)
    synchronizeListSelection()
  }
}
