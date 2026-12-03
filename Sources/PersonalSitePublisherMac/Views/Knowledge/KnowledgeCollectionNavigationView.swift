import PublishingKnowledgeCore
import SwiftUI

struct KnowledgeCollectionNavigationView: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @ObservedObject var knowledge: KnowledgeStore
  let onCreateFolder: () -> Void
  let onRenameFolder: (KnowledgeFolder) -> Void
  let onDeleteFolder: (KnowledgeFolder) -> Void

  @AppStorage("knowledgeSavedCollectionsV1") private var savedCollectionsJSON = "[]"
  @AppStorage("knowledgeFavoriteCollectionIDsV1") private var favoriteIDsJSON = "[]"
  @AppStorage("knowledgeFavoriteCollectionOrderV1") private var favoriteOrderJSON = "[]"
  @AppStorage("knowledgeCollectionNavigationExpandedV2") private var isNavigationExpanded = false
  @State private var isCollectionBuilderPresented = false
  @State private var expandedSmartKinds = Set<String>()
  @State private var hoveredCollectionItemID: String?

  var body: some View {
    let savedCollections = decodedSavedCollections
    let navigationSnapshot = knowledge.navigationSnapshot(savedCollections: savedCollections)
    let allItem = CollectionNavigationItem(
      id: "all",
      title: "全部资料",
      systemImage: "books.vertical",
      count: navigationSnapshot.documentCount,
      scope: .all
    )
    let unfiledItem = CollectionNavigationItem(
      id: "unfiled",
      title: "未分类",
      systemImage: "tray",
      count: navigationSnapshot.unfiledDocumentCount,
      scope: .unfiled
    )
    let allNavigationItems = makeNavigationItems(
      snapshot: navigationSnapshot,
      savedCollections: savedCollections,
      baseItems: [allItem, unfiledItem]
    )
    let folderItems = allNavigationItems.filter { $0.folder != nil }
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
              "资料整理",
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
        .help(isNavigationExpanded ? "收起资料整理" : "展开资料整理")
        .accessibilityLabel(isNavigationExpanded ? "收起资料整理" : "展开资料整理")
        .accessibilityValue(
          String(
            localized: "当前范围：\(selectedNavigationItem.title)，\(selectedNavigationItem.count) 条资料"
          )
        )
        Spacer()
        Button(action: onCreateFolder) {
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

            collectionSectionTitle("文件夹", systemImage: "folder")
            collectionRow(allItem, favoriteItems: favorites)
            collectionRow(unfiledItem, favoriteItems: favorites)
            ForEach(folderItems) { item in
              collectionRow(item, favoriteItems: favorites)
            }

            if !savedItems.isEmpty {
              collectionSectionTitle("已存集合", systemImage: "bookmark")
              ForEach(savedItems) { item in
                collectionRow(item, favoriteItems: favorites)
              }
            }

            if visibleSmartCollectionKinds.contains(where: { !(smartItemsByKind[$0] ?? []).isEmpty }
            ) {
              collectionSectionTitle("智能集合", systemImage: "line.3.horizontal.decrease.circle")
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
                      collectionRow(item, favoriteItems: favorites, isIndented: true)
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
            }
          }
          .padding(.vertical, WorkbenchSpacing.tight)
        }
      }
    }
    .frame(
      minHeight: isNavigationExpanded ? 110 : 38,
      idealHeight: isNavigationExpanded ? 160 : nil,
      maxHeight: isNavigationExpanded ? 190 : nil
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
    isIndented: Bool = false,
    hoverIdentity: String? = nil
  ) -> some View {
    let rowHoverID = hoverIdentity ?? item.id
    let isHovered = hoveredCollectionItemID == rowHoverID
    Button {
      knowledge.setFolderScope(item.scope)
    } label: {
      HStack(spacing: 7) {
        Image(systemName: item.systemImage)
          .font(.system(size: WorkbenchIconSize.inline, weight: .medium))
          .foregroundStyle(
            knowledge.folderScope == item.scope
              ? workbenchAccentColor : WorkbenchTheme.secondaryText
          )
          .frame(width: 18)
          .accessibilityHidden(true)
        Text(item.title)
          .font(.workbenchBody)
          .lineLimit(1)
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
      .padding(.leading, isIndented ? 14 : 0)
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, KnowledgeSidebarMetrics.collectionRowVerticalPadding)
      .frame(minHeight: KnowledgeSidebarMetrics.collectionRowMinimumHeight)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .fill(
            knowledge.folderScope == item.scope
              ? workbenchAccentColor.opacity(0.12)
              : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
          )
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .onHover { hovering in
      if hovering {
        hoveredCollectionItemID = rowHoverID
      } else if hoveredCollectionItemID == rowHoverID {
        hoveredCollectionItemID = nil
      }
    }
    .contextMenu {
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
    .accessibilityLabel("\(item.title)，\(item.count) 条资料")
    .accessibilityAddTraits(knowledge.folderScope == item.scope ? [.isSelected] : [])
  }

  private func makeNavigationItems(
    snapshot: KnowledgeNavigationSnapshot,
    savedCollections: [KnowledgeSavedCollection],
    baseItems: [CollectionNavigationItem]
  ) -> [CollectionNavigationItem] {
    let folderItems = knowledge.folders.map { folder in
      CollectionNavigationItem(
        id: "folder:\(folder.id.uuidString)",
        title: folder.name,
        systemImage: "folder",
        count: snapshot.documentCount(forFolderID: folder.id),
        scope: .folder(folder.id),
        folder: folder
      )
    }
    let savedItems = savedCollections.map { collection in
      CollectionNavigationItem(
        id: "saved:\(collection.id.uuidString)",
        title: collection.name,
        systemImage: "bookmark",
        count: snapshot.documentCount(for: collection),
        scope: .savedCollection(collection),
        savedCollection: collection
      )
    }
    return baseItems + folderItems
      + visibleSmartCollectionKinds.flatMap { smartItems(kind: $0, snapshot: snapshot) }
      + savedItems
  }

  private func smartItems(
    kind: KnowledgeSmartCollectionKind,
    snapshot: KnowledgeNavigationSnapshot
  ) -> [CollectionNavigationItem] {
    snapshot.smartCollections.filter { $0.rule.kind == kind }.map { collection in
      CollectionNavigationItem(
        id: "smart:\(collection.rule.id)",
        title: collection.rule.localizedDisplayName,
        systemImage: collection.rule.systemImage,
        count: collection.documentCount,
        scope: .smartCollection(collection.rule)
      )
    }
  }

  private var visibleSmartCollectionKinds: [KnowledgeSmartCollectionKind] {
    KnowledgeSmartCollectionKind.allCases
  }

  private func favoriteItems(
    in allItems: [CollectionNavigationItem]
  ) -> [CollectionNavigationItem] {
    let itemsByID = Dictionary(uniqueKeysWithValues: allItems.map { ($0.id, $0) })
    let ordered = favoriteOrder.compactMap { itemsByID[$0] }
    let orderedIDs = Set(ordered.map(\.id))
    let remainder = allItems.filter {
      favoriteIDs.contains($0.id) && !orderedIDs.contains($0.id)
    }
    .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    return ordered + remainder
  }

  private var decodedSavedCollections: [KnowledgeSavedCollection] {
    decode([KnowledgeSavedCollection].self, from: savedCollectionsJSON) ?? []
  }

  private var favoriteIDs: Set<String> {
    Set(decode([String].self, from: favoriteIDsJSON) ?? [])
  }

  private var favoriteOrder: [String] {
    decode([String].self, from: favoriteOrderJSON) ?? []
  }

  private func isFavorite(_ id: String) -> Bool {
    favoriteIDs.contains(id)
  }

  private func toggleFavorite(_ id: String) {
    var ids = favoriteIDs
    var order = favoriteOrder
    if ids.remove(id) != nil {
      order.removeAll { $0 == id }
    } else {
      ids.insert(id)
      order.append(id)
    }
    favoriteIDsJSON = encode(Array(ids).sorted())
    favoriteOrderJSON = encode(order)
  }

  private func moveFavorite(
    at index: Int,
    offset: Int,
    items: [CollectionNavigationItem]
  ) {
    var ids = items.map(\.id)
    let destination = index + offset
    guard ids.indices.contains(index), ids.indices.contains(destination) else { return }
    ids.swapAt(index, destination)
    favoriteOrderJSON = encode(ids)
  }

  private func saveCollection(
    name: String,
    rules: [KnowledgeSmartCollectionRule],
    matchMode: KnowledgeSmartCollectionMatchMode
  ) {
    let collection = KnowledgeSavedCollection(name: name, rules: rules, matchMode: matchMode)
    var collections = decodedSavedCollections
    collections.append(collection)
    savedCollectionsJSON = encode(collections)
    knowledge.setFolderScope(.savedCollection(collection))
  }

  private func deleteSavedCollection(_ collection: KnowledgeSavedCollection) {
    var collections = decodedSavedCollections
    collections.removeAll { $0.id == collection.id }
    savedCollectionsJSON = encode(collections)
    let itemID = "saved:\(collection.id.uuidString)"
    if isFavorite(itemID) { toggleFavorite(itemID) }
    if case .savedCollection(let selected) = knowledge.folderScope,
      selected.id == collection.id
    {
      knowledge.setFolderScope(.all)
    }
  }

  private func decode<Value: Decodable>(_ type: Value.Type, from value: String) -> Value? {
    try? JSONDecoder().decode(type, from: Data(value.utf8))
  }

  private func encode<Value: Encodable>(_ value: Value) -> String {
    guard let data = try? JSONEncoder().encode(value) else { return "[]" }
    return String(decoding: data, as: UTF8.self)
  }
}

private struct CollectionNavigationItem: Identifiable {
  let id: String
  let title: String
  let systemImage: String
  let count: Int
  let scope: KnowledgeFolderScope
  var folder: KnowledgeFolder? = nil
  var savedCollection: KnowledgeSavedCollection? = nil
}

private struct KnowledgeSavedCollectionBuilderView: View {
  @Environment(\.dismiss) private var dismiss
  let collections: [KnowledgeSmartCollection]
  let onSave: (String, [KnowledgeSmartCollectionRule], KnowledgeSmartCollectionMatchMode) -> Void
  @State private var name = ""
  @State private var matchMode = KnowledgeSmartCollectionMatchMode.all
  @State private var selectedRuleIDs = Set<String>()

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label("新建组合智能集合", systemImage: "line.3.horizontal.decrease.circle")
          .font(.workbenchHeadline)
        Spacer()
      }
      .padding(WorkbenchSpacing.content)
      Divider()

      VStack(alignment: .leading, spacing: 14) {
        TextField("集合名称", text: $name)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel("智能集合名称")

        Picker("规则关系", selection: $matchMode) {
          Text("同时满足全部规则").tag(KnowledgeSmartCollectionMatchMode.all)
          Text("满足任一规则").tag(KnowledgeSmartCollectionMatchMode.any)
        }
        .pickerStyle(.segmented)

        Text("选择规则")
          .font(.workbenchBody.weight(.semibold))

        List {
          ForEach(visibleSmartCollectionKinds) { kind in
            let kindCollections = collections.filter { $0.rule.kind == kind }
            if !kindCollections.isEmpty {
              Section(kind.localizedDisplayName) {
                ForEach(kindCollections) { collection in
                  Toggle(isOn: ruleSelection(collection.rule)) {
                    HStack {
                      Label(
                        collection.rule.localizedDisplayName,
                        systemImage: collection.rule.systemImage)
                      Spacer()
                      Text("\(collection.documentCount)")
                        .foregroundStyle(.workbenchSecondary)
                        .monospacedDigit()
                    }
                  }
                  .toggleStyle(.checkbox)
                }
              }
            }
          }
        }
        .listStyle(.inset)

        Text("组合集合会随作者、标签、来源和时间变化自动更新。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      .padding(WorkbenchSpacing.content)

      Divider()
      HStack {
        Button("取消") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Spacer()
        Button("保存集合") {
          let selectedRules = collections.map(\.rule).filter { selectedRuleIDs.contains($0.id) }
          onSave(name, selectedRules, matchMode)
          dismiss()
        }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .disabled(
          name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedRuleIDs.isEmpty)
      }
      .padding(WorkbenchSpacing.content)
    }
    .frame(minWidth: 560, idealWidth: 680, minHeight: 520, idealHeight: 650)
    .accessibilityIdentifier("knowledge-saved-collection-builder")
  }

  private func ruleSelection(_ rule: KnowledgeSmartCollectionRule) -> Binding<Bool> {
    Binding(
      get: { selectedRuleIDs.contains(rule.id) },
      set: { isSelected in
        if isSelected {
          selectedRuleIDs.insert(rule.id)
        } else {
          selectedRuleIDs.remove(rule.id)
        }
      }
    )
  }

  private var visibleSmartCollectionKinds: [KnowledgeSmartCollectionKind] {
    KnowledgeSmartCollectionKind.allCases
  }
}
