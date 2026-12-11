import PublishingKnowledgeCore
import SwiftUI

extension KnowledgeSmartCollectionKind {
  var localizedDisplayName: String {
    switch self {
    case .author: String(localized: "作者")
    case .tag: String(localized: "标签")
    case .sourceDomain: String(localized: "来源域名")
    case .time: String(localized: "添加时间")
    case .aiPermission: String(localized: "远程 AI 权限")
    }
  }

  var systemImage: String {
    switch self {
    case .author: "person.2"
    case .tag: "tag"
    case .sourceDomain: "globe"
    case .time: "calendar"
    case .aiPermission: "sparkles"
    }
  }
}

extension KnowledgeSmartCollectionRule {
  var localizedDisplayName: String {
    switch self {
    case .author(let value), .tag(let value), .sourceDomain(let value):
      value
    case .time(let bucket):
      bucket.localizedDisplayName
    case .aiPermission(true):
      String(localized: "允许发送给远程 AI")
    case .aiPermission(false):
      String(localized: "禁止发送给远程 AI")
    }
  }

  var systemImage: String {
    switch self {
    case .author: "person"
    case .tag: "tag"
    case .sourceDomain: "globe"
    case .time: "calendar"
    case .aiPermission(true): "sparkles"
    case .aiPermission(false): "sparkles.slash"
    }
  }
}

extension KnowledgeSmartTimeBucket {
  var localizedDisplayName: String {
    switch self {
    case .today: String(localized: "今天添加")
    case .thisWeek: String(localized: "本周添加")
    case .thisMonth: String(localized: "本月添加")
    case .earlier: String(localized: "更早添加")
    }
  }
}

extension KnowledgeSmartCollectionMatchMode {
  var localizedDisplayName: String {
    switch self {
    case .all: String(localized: "同时满足全部规则")
    case .any: String(localized: "满足任一规则")
    }
  }
}

extension KnowledgeSearchScope {
  var localizedDisplayName: String {
    switch self {
    case .currentCollection: String(localized: "当前集合")
    case .allLibrary: String(localized: "全部资料库")
    }
  }
}

extension KnowledgeSearchSignalFilter {
  var localizedDisplayName: String {
    switch self {
    case .all: String(localized: "全部命中")
    case .title: String(localized: "标题命中")
    case .fullText: String(localized: "全文命中")
    case .semantic: String(localized: "语义命中")
    }
  }
}

extension KnowledgeSearchResultSort {
  var localizedDisplayName: String {
    switch self {
    case .relevance: String(localized: "按相关度")
    case .addedNewest: String(localized: "按添加时间")
    }
  }
}

extension KnowledgeRelatedChapterReason {
  var localizedDisplayName: String {
    switch self {
    case .sameDocument: String(localized: "同书章节")
    case .author(let value): String(format: String(localized: "同作者·%@"), value)
    case .tag(let value): String(format: String(localized: "共同标签·%@"), value)
    case .sourceDomain(let value): String(format: String(localized: "同来源·%@"), value)
    case .nearbyTime: String(localized: "同期添加")
    case .semantic: String(localized: "语义相关")
    }
  }
}

extension KnowledgeCorpusRole {
  var localizedDisplayName: String {
    switch self {
    case .personal: String(localized: "仅个人收藏")
    case .aiSearchable: String(localized: "AI 可检索")
    case .core: String(localized: "核心语料")
    }
  }

  var localizedShortDisplayName: String {
    switch self {
    case .personal: String(localized: "仅个人")
    case .aiSearchable: String(localized: "AI 可搜")
    case .core: String(localized: "核心语料")
    }
  }

  var localizedDetail: String {
    switch self {
    case .personal: String(localized: "仅在本机阅读和搜索，不发送给远程 AI。")
    case .aiSearchable: String(localized: "建立本地索引并允许 AI 在检索时引用。")
    case .core: String(localized: "固定为核心参考语料，AI 对话与推荐优先使用。")
    }
  }

  var badgeColor: Color {
    switch self {
    case .personal: WorkbenchTheme.secondaryText
    case .aiSearchable: WorkbenchTheme.info
    case .core: WorkbenchTheme.star
    }
  }
}

extension KnowledgeDocumentKindFilter {
  var localizedDisplayName: String {
    switch self {
    case .all: String(localized: "全部")
    case .webpage: String(localized: "网页")
    case .note: String(localized: "笔记")
    case .pdf: String(localized: "PDF")
    case .image: String(localized: "图片")
    case .document: String(localized: "文档")
    }
  }
}

enum KnowledgeDocumentDragPayload {
  private static let prefix = "rp-knowledge-docs:"

  static func encode(_ ids: Set<UUID>) -> String {
    prefix + ids.map(\.uuidString).sorted().joined(separator: ",")
  }

  static func decode(_ items: [String]) -> Set<UUID> {
    var result = Set<UUID>()
    for item in items where item.hasPrefix(prefix) {
      let body = item.dropFirst(prefix.count)
      for raw in body.split(separator: ",") {
        if let id = UUID(uuidString: String(raw)) {
          result.insert(id)
        }
      }
    }
    return result
  }
}

struct KnowledgeSavedCollectionBuilderView: View {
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
          ForEach(KnowledgeSmartCollectionKind.allCases) { kind in
            let kindCollections = collections.filter { $0.rule.kind == kind }
            if !kindCollections.isEmpty {
              Section(kind.localizedDisplayName) {
                ForEach(kindCollections) { collection in
                  Toggle(isOn: ruleSelection(collection.rule)) {
                    HStack {
                      Label(
                        collection.rule.localizedDisplayName,
                        systemImage: collection.rule.systemImage
                      )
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
          name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedRuleIDs.isEmpty
        )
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
}

struct CollectionNavigationItem: Identifiable {
  let id: String
  let title: String
  let systemImage: String
  let count: Int
  let scope: KnowledgeFolderScope
  var folder: KnowledgeFolder? = nil
  var savedCollection: KnowledgeSavedCollection? = nil
  var accentIconColor: Color? = nil
  var acceptsDocumentDrop = false
}

extension KnowledgeCollectionNavigationView {
  func folderDefaultRoleMenu(_ folder: KnowledgeFolder) -> some View {
    Menu("默认 AI 语料角色") {
      Button {
        Task { await knowledge.setFolderDefaultCorpusRole(nil, folderID: folder.id) }
      } label: {
        Label(
          "不设默认",
          systemImage: folder.defaultCorpusRole == nil ? "checkmark" : "circle.dashed"
        )
      }
      Divider()
      ForEach(KnowledgeCorpusRole.allCases) { role in
        Button {
          Task { await knowledge.setFolderDefaultCorpusRole(role, folderID: folder.id) }
        } label: {
          Label(
            role.localizedDisplayName,
            systemImage: folder.defaultCorpusRole == role ? "checkmark" : role.systemImage
          )
        }
      }
      if let activeRole = folder.defaultCorpusRole {
        Divider()
        Button {
          Task {
            await knowledge.setFolderDefaultCorpusRole(
              activeRole,
              folderID: folder.id,
              applyToExisting: true
            )
          }
        } label: {
          Label("将“\(activeRole.localizedDisplayName)”应用到现有资料", systemImage: "wand.and.stars")
        }
      }
    }
  }

  func folderReparentMenu(_ folder: KnowledgeFolder) -> some View {
    let excludedIDs = KnowledgeFolder.descendantFolderIDs(of: folder.id, in: knowledge.folders)
    let parentCandidates = KnowledgeFolder.flattenedTree(from: knowledge.folders)
      .filter { !excludedIDs.contains($0.folder.id) }
    return Menu("移动到上级文件夹") {
      Button {
        Task { await knowledge.moveFolder(id: folder.id, toParentID: nil) }
      } label: {
        Label("设为顶层文件夹", systemImage: folder.parentID == nil ? "checkmark" : "folder")
      }
      if !parentCandidates.isEmpty {
        Divider()
        ForEach(parentCandidates) { candidate in
          Button {
            Task { await knowledge.moveFolder(id: folder.id, toParentID: candidate.folder.id) }
          } label: {
            Label(
              String(repeating: "　", count: candidate.depth) + candidate.folder.name,
              systemImage: folder.parentID == candidate.folder.id ? "checkmark" : "folder"
            )
          }
        }
      }
    }
  }

  func makeNavigationItems(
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
        folder: folder,
        acceptsDocumentDrop: true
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

  func smartItems(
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

  var visibleSmartCollectionKinds: [KnowledgeSmartCollectionKind] {
    KnowledgeSmartCollectionKind.allCases
  }

  func favoriteItems(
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

  var decodedSavedCollections: [KnowledgeSavedCollection] {
    decode([KnowledgeSavedCollection].self, from: savedCollectionsJSON) ?? []
  }

  var favoriteIDs: Set<String> {
    Set(decode([String].self, from: favoriteIDsJSON) ?? [])
  }

  var favoriteOrder: [String] {
    decode([String].self, from: favoriteOrderJSON) ?? []
  }

  func isFavorite(_ id: String) -> Bool {
    favoriteIDs.contains(id)
  }

  func toggleFavorite(_ id: String) {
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

  func moveFavorite(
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

  func saveCollection(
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

  func deleteSavedCollection(_ collection: KnowledgeSavedCollection) {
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

  func decode<Value: Decodable>(_ type: Value.Type, from value: String) -> Value? {
    do {
      return try JSONDecoder().decode(type, from: Data(value.utf8))
    } catch {
      return nil
    }
  }

  func encode<Value: Encodable>(_ value: Value) -> String {
    do {
      let data = try JSONEncoder().encode(value)
      return String(decoding: data, as: UTF8.self)
    } catch {
      return "[]"
    }
  }
}
