import PublishingKnowledgeCore
import SwiftUI

struct KnowledgeCollectionNavigationView: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @ObservedObject var knowledge: KnowledgeStore
  let onCreateFolder: (_ parentID: UUID?) -> Void
  let onRenameFolder: (KnowledgeFolder) -> Void
  let onDeleteFolder: (KnowledgeFolder) -> Void
  let onCreateNoteInFolder: (UUID?) -> Void
  let onImportIntoFolder: (UUID?) -> Void

  @AppStorage("knowledgeSavedCollectionsV1") var savedCollectionsJSON = "[]"
  @AppStorage("knowledgeFavoriteCollectionIDsV1") var favoriteIDsJSON = "[]"
  @AppStorage("knowledgeFavoriteCollectionOrderV1") var favoriteOrderJSON = "[]"
  @AppStorage("knowledgeCollectionNavigationExpandedV3") private var isNavigationExpanded = true
  @State private var isCollectionBuilderPresented = false
  @State private var isSmartCollectionsExpanded = false
  @State private var expandedSmartKinds = Set<String>()
  @State private var collapsedFolderIDs = Set<UUID>()
  @State private var hoveredCollectionItemID: String?
  @State private var dropTargetedItemID: String?

  var body: some View {
    let savedCollections = decodedSavedCollections
    let navigationSnapshot = knowledge.navigationSnapshot(savedCollections: savedCollections)
    let allItem = CollectionNavigationItem(
      id: "all",
      title: String(localized: "全部资料"),
      systemImage: "books.vertical",
      count: navigationSnapshot.documentCount,
      scope: .all
    )
    let unfiledItem = CollectionNavigationItem(
      id: "unfiled",
      title: String(localized: "未分类"),
      systemImage: "tray",
      count: navigationSnapshot.unfiledDocumentCount,
      scope: .unfiled,
      acceptsDocumentDrop: true
    )
    let coreCorpusItem = CollectionNavigationItem(
      id: "corpus:core",
      title: String(localized: "核心语料"),
      systemImage: "star.fill",
      count: navigationSnapshot.documentCount(for: .core),
      scope: .corpusRole(.core),
      accentIconColor: WorkbenchTheme.star
    )
    let aiSearchableItem = CollectionNavigationItem(
      id: "corpus:ai",
      title: String(localized: "AI 可检索"),
      systemImage: "sparkles",
      count: navigationSnapshot.documentCount(for: .aiSearchable),
      scope: .corpusRole(.aiSearchable),
      accentIconColor: WorkbenchTheme.info
    )
    let baseItems = [allItem, unfiledItem, coreCorpusItem, aiSearchableItem]
    let folderTreeEntries = KnowledgeFolder.flattenedTree(
      from: knowledge.folders,
      collapsedFolderIDs: collapsedFolderIDs
    )
    let allNavigationItems = makeNavigationItems(
      snapshot: navigationSnapshot,
      savedCollections: savedCollections,
      baseItems: baseItems
    )
    let folderItemsByID = Dictionary(
      uniqueKeysWithValues: allNavigationItems.compactMap { item in
        item.folder.map { ($0.id, item) }
      }
    )
    let savedItems = allNavigationItems.filter { $0.savedCollection != nil }
    let smartItemsByKind = Dictionary(
      uniqueKeysWithValues: visibleSmartCollectionKinds.map {
        ($0, smartItems(kind: $0, snapshot: navigationSnapshot))
      }
    )
    let selectedNavigationItem =
      allNavigationItems.first(where: { $0.scope == knowledge.folderScope }) ?? allItem
    let favorites = favoriteItems(in: allNavigationItems)

    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Button {
          isNavigationExpanded.toggle()
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            Label(
              "资料文件夹",
              systemImage: isNavigationExpanded ? "chevron.down" : "chevron.right"
            )
            .font(.workbenchBody.weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
            if !isNavigationExpanded {
              Text("当前：\(selectedNavigationItem.title) · \(selectedNavigationItem.count) 条")
                .font(.workbenchBody)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .help(isNavigationExpanded ? "收起资料文件夹" : "展开资料文件夹")
        .accessibilityLabel(isNavigationExpanded ? "收起资料文件夹" : "展开资料文件夹")
        .accessibilityValue(
          String(
            localized: "当前范围：\(selectedNavigationItem.title)，\(selectedNavigationItem.count) 条资料"
          )
        )
        Spacer()
        Button {
          onCreateFolder(nil)
        } label: {
          Image(systemName: "folder.badge.plus")
            .font(.system(size: WorkbenchIconSize.toolbar, weight: .medium))
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .help("新建资料文件夹")
        .accessibilityLabel("新建资料文件夹")
        Button {
          isCollectionBuilderPresented = true
        } label: {
          Image(systemName: "line.3.horizontal.decrease.circle")
            .font(.system(size: WorkbenchIconSize.toolbar, weight: .medium))
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .help("保存组合智能集合")
        .accessibilityLabel("新建组合智能集合")
      }
      .padding(.horizontal, WorkbenchSpacing.control)

      if isNavigationExpanded {
        ScrollView(.vertical, showsIndicators: true) {
          LazyVStack(alignment: .leading, spacing: 2) {
            if !favorites.isEmpty {
              collectionSectionTitle("收藏", systemImage: "star.fill")
              ForEach(Array(favorites.enumerated()), id: \.element.id) { index, item in
                collectionRow(
                  item,
                  favoriteItems: favorites,
                  favoriteIndex: index,
                  hoverIdentity: "favorite:\(item.id)"
                )
              }
            }

            collectionRow(allItem, favoriteItems: favorites)
            collectionRow(unfiledItem, favoriteItems: favorites)
            collectionRow(coreCorpusItem, favoriteItems: favorites)
            collectionRow(aiSearchableItem, favoriteItems: favorites)

            HStack(spacing: 4) {
              collectionSectionTitle("文件夹", systemImage: "folder")
              Spacer(minLength: 4)
              Button {
                onCreateFolder(nil)
              } label: {
                Image(systemName: "plus")
                  .font(.workbenchMetadata.weight(.semibold))
                  .foregroundStyle(.workbenchSecondary)
                  .frame(width: 20, height: 20)
                  .contentShape(Rectangle())
              }
              .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
              .padding(.trailing, WorkbenchSpacing.control)
              .help("新建顶层文件夹")
              .accessibilityLabel("新建顶层文件夹")
            }

            if folderTreeEntries.isEmpty {
              Button {
                onCreateFolder(nil)
              } label: {
                Label("创建第一个文件夹…", systemImage: "folder.badge.plus")
                  .font(.workbenchSupporting)
                  .foregroundStyle(.workbenchSecondary)
                  .padding(.horizontal, WorkbenchSpacing.control)
                  .padding(.vertical, WorkbenchSpacing.tight)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .buttonStyle(
                WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
            } else {
              ForEach(folderTreeEntries) { entry in
                if let item = folderItemsByID[entry.folder.id] {
                  collectionRow(
                    item,
                    favoriteItems: favorites,
                    treeDepth: entry.depth,
                    hasChildFolders: entry.hasChildren
                  )
                }
              }
            }

            if !savedItems.isEmpty {
              collectionSectionTitle("已存集合", systemImage: "bookmark")
              ForEach(savedItems) { item in
                collectionRow(item, favoriteItems: favorites)
              }
            }

            if visibleSmartCollectionKinds.contains(where: { !(smartItemsByKind[$0] ?? []).isEmpty }
            ) {
              DisclosureGroup(isExpanded: $isSmartCollectionsExpanded) {
                ForEach(visibleSmartCollectionKinds) { kind in
                  let items = smartItemsByKind[kind] ?? []
                  if !items.isEmpty {
                    DisclosureGroup(
                      isExpanded: Binding(
                        get: { expandedSmartKinds.contains(kind.id) },
                        set: { isExpanded in
                          if isExpanded {
                            expandedSmartKinds.insert(kind.id)
                          } else {
                            expandedSmartKinds.remove(kind.id)
                          }
                        }
                      )
                    ) {
                      ForEach(items) { item in
                        collectionRow(item, favoriteItems: favorites, treeDepth: 1)
                      }
                    } label: {
                      Label(kind.localizedDisplayName, systemImage: kind.systemImage)
                        .font(.workbenchBody)
                        .foregroundStyle(.workbenchSecondary)
                    }
                    .padding(.horizontal, WorkbenchSpacing.control)
                    .padding(.vertical, 2)
                  }
                }
              } label: {
                Label("智能集合", systemImage: "line.3.horizontal.decrease.circle")
                  .font(.workbenchMetadata.weight(.semibold))
                  .foregroundStyle(.workbenchSecondary)
              }
              .padding(.horizontal, WorkbenchSpacing.control)
              .padding(.top, WorkbenchSpacing.tight)
            }
          }
          .padding(.vertical, WorkbenchSpacing.tight)
        }
      }
    }
    .frame(
      minHeight: isNavigationExpanded ? 150 : 38,
      idealHeight: isNavigationExpanded ? 240 : nil,
      maxHeight: isNavigationExpanded ? 310 : nil
    )
    .sheet(isPresented: $isCollectionBuilderPresented) {
      KnowledgeSavedCollectionBuilderView(
        collections: knowledge.smartCollections,
        onSave: saveCollection
      )
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("资料文件夹与智能集合")
  }

  private func collectionSectionTitle(_ title: String, systemImage: String) -> some View {
    Label(title, systemImage: systemImage)
      .font(.workbenchMetadata.weight(.semibold))
      .foregroundStyle(.workbenchSecondary)
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.top, WorkbenchSpacing.tight)
      .accessibilityAddTraits(.isHeader)
  }

  @ViewBuilder
  private func collectionRow(
    _ item: CollectionNavigationItem,
    favoriteItems: [CollectionNavigationItem],
    favoriteIndex: Int? = nil,
    treeDepth: Int = 0,
    hasChildFolders: Bool = false,
    hoverIdentity: String? = nil
  ) -> some View {
    let rowHoverID = hoverIdentity ?? item.id
    let isHovered = hoveredCollectionItemID == rowHoverID
    let isSelected = knowledge.folderScope == item.scope
    let isDropTarget = dropTargetedItemID == rowHoverID
    let rowContent = HStack(spacing: 4) {
      if let folder = item.folder {
        if hasChildFolders {
          Button {
            toggleFolderExpansion(folder.id)
          } label: {
            Image(
              systemName: collapsedFolderIDs.contains(folder.id) ? "chevron.right" : "chevron.down"
            )
            .font(.system(size: WorkbenchIconSize.indicator, weight: .semibold))
            .foregroundStyle(.workbenchSecondary)
            .frame(width: 14, height: 18)
            .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .accessibilityLabel(
            collapsedFolderIDs.contains(folder.id)
              ? "展开文件夹 \(folder.name)"
              : "收起文件夹 \(folder.name)"
          )
        } else {
          Spacer().frame(width: 14)
        }
      }

      Button {
        knowledge.setFolderScope(item.scope)
      } label: {
        HStack(spacing: 6) {
          Image(systemName: item.systemImage)
            .font(.system(size: WorkbenchIconSize.inline, weight: .medium))
            .foregroundStyle(
              isSelected
                ? workbenchAccentColor
                : (item.accentIconColor ?? WorkbenchTheme.secondaryText)
            )
            .frame(width: 16)
            .accessibilityHidden(true)
          Text(item.title)
            .font(.workbenchBody)
            .lineLimit(1)
          if let role = item.folder?.defaultCorpusRole {
            Image(systemName: role.systemImage)
              .font(.system(size: WorkbenchIconSize.indicator))
              .foregroundStyle(role.badgeColor)
              .help("文件夹默认语料角色：\(role.localizedDisplayName)")
              .accessibilityLabel("默认\(role.localizedDisplayName)")
          }
          Spacer(minLength: 2)
          Text(item.count.formatted())
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
          if isFavorite(item.id) {
            Image(systemName: "star.fill")
              .font(.workbenchMetadata)
              .foregroundStyle(WorkbenchTheme.star)
              .accessibilityHidden(true)
          }
        }
        .padding(.vertical, KnowledgeSidebarMetrics.collectionRowVerticalPadding)
        .frame(minHeight: KnowledgeSidebarMetrics.collectionRowMinimumHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .accessibilityLabel("\(item.title)，\(item.count) 条资料")
      .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
    .padding(.leading, CGFloat(treeDepth) * 14)
    .padding(.horizontal, WorkbenchSpacing.control)
    .background {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .fill(
          isDropTarget
            ? workbenchAccentColor.opacity(0.2)
            : (isSelected
              ? workbenchAccentColor.opacity(0.12)
              : (isHovered ? Color.primary.opacity(0.05) : Color.clear))
        )
        .overlay {
          if isDropTarget {
            RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
              .stroke(workbenchAccentColor, lineWidth: 1.5)
          }
        }
    }
    .onHover { hovering in
      if hovering {
        hoveredCollectionItemID = rowHoverID
      } else if hoveredCollectionItemID == rowHoverID {
        hoveredCollectionItemID = nil
      }
    }
    .contextMenu {
      collectionContextMenu(item, favoriteItems: favoriteItems, favoriteIndex: favoriteIndex)
    }

    if item.acceptsDocumentDrop {
      rowContent.dropDestination(for: String.self) { droppedItems, _ in
        let documentIDs = KnowledgeDocumentDragPayload.decode(droppedItems)
        guard !documentIDs.isEmpty else { return false }
        let targetFolderID = item.folder?.id
        Task {
          await knowledge.moveDocuments(documentIDs, to: targetFolderID)
          EditorAccessibilityAnnouncementCenter.announce(
            "已将 \(documentIDs.count) 条资料移动到“\(item.title)”。",
            priority: .medium
          )
        }
        return true
      } isTargeted: { targeted in
        if targeted {
          dropTargetedItemID = rowHoverID
        } else if dropTargetedItemID == rowHoverID {
          dropTargetedItemID = nil
        }
      }
    } else {
      rowContent
    }
  }

  @ViewBuilder
  private func collectionContextMenu(
    _ item: CollectionNavigationItem,
    favoriteItems: [CollectionNavigationItem],
    favoriteIndex: Int?
  ) -> some View {
    if let folder = item.folder {
      Button {
        onCreateFolder(folder.id)
      } label: {
        Label("新建子文件夹…", systemImage: "folder.badge.plus")
      }
      Button {
        onCreateNoteInFolder(folder.id)
      } label: {
        Label("在此新建笔记", systemImage: "note.text.badge.plus")
      }
      Button {
        onImportIntoFolder(folder.id)
      } label: {
        Label("导入资料到此文件夹…", systemImage: "square.and.arrow.down")
      }
      Divider()
      folderDefaultRoleMenu(folder)
      folderReparentMenu(folder)
      Divider()
    } else if item.scope == .unfiled {
      Button {
        onCreateNoteInFolder(nil)
      } label: {
        Label("新建未分类笔记", systemImage: "note.text.badge.plus")
      }
      Button {
        onImportIntoFolder(nil)
      } label: {
        Label("导入资料到未分类…", systemImage: "square.and.arrow.down")
      }
      Divider()
    }

    Button(isFavorite(item.id) ? "取消收藏" : "加入收藏") {
      toggleFavorite(item.id)
    }
    if let favoriteIndex {
      Button("上移") {
        moveFavorite(at: favoriteIndex, offset: -1, items: favoriteItems)
      }
      .disabled(favoriteIndex == 0)
      Button("下移") {
        moveFavorite(at: favoriteIndex, offset: 1, items: favoriteItems)
      }
      .disabled(favoriteIndex == favoriteItems.count - 1)
    }
    if let folder = item.folder {
      Divider()
      Button("重命名文件夹…") { onRenameFolder(folder) }
      Button("删除文件夹…", role: .destructive) { onDeleteFolder(folder) }
    }
    if let savedCollection = item.savedCollection {
      Divider()
      Button("删除已存集合", role: .destructive) {
        deleteSavedCollection(savedCollection)
      }
    }
  }

  private func toggleFolderExpansion(_ folderID: UUID) {
    if collapsedFolderIDs.contains(folderID) {
      collapsedFolderIDs.remove(folderID)
    } else {
      collapsedFolderIDs.insert(folderID)
    }
  }
}
