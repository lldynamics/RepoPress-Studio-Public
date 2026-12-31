import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

/// Article filters share the palette's query; replacement remains a separate
/// preview-and-apply workflow rather than a mode of the search field.
struct WorkspaceCommandPaletteArticleControls: View {
  @Binding var query: String
  @Binding var scope: DraftFullTextSearchScope
  let onBatchReplace: () -> Void
  var onRefocusSearch: (() -> Void)? = nil
  @AppStorage("draftFullTextSavedQueriesV1") private var savedQueriesStorage = ""

  private static let syntaxTokens: [(label: String, token: String)] = [
    ("title:", "title:"),
    ("tag:", "tag:"),
    ("status:draft", "status:draft "),
    ("status:published", "status:published "),
    ("is:private", "is:private "),
    ("after:", "after:"),
  ]

  private var parsedQuery: DraftFullTextSearchQuery { DraftFullTextSearchQuery(query) }
  private var savedQueries: [DraftFullTextSavedQuery] {
    DraftFullTextSavedQueryService.decode(savedQueriesStorage)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        Picker("文章范围", selection: $scope) {
          ForEach(DraftFullTextSearchScope.allCases) { candidate in
            Text(candidate.localizedDisplayName).tag(candidate)
          }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .accessibilityLabel("文章范围")
        .accessibilityIdentifier("workspace-command-palette-article-scope")

        fieldFiltersMenu
        savedQueriesMenu
        Spacer(minLength: 8)
        Button(action: onBatchReplace) {
          Label("批量替换", systemImage: "arrow.triangle.2.circlepath")
        }
        .disabled(scope == .generalDrafts)
        .help(
          scope == .generalDrafts
            ? String(localized: "批量替换暂不支持仅本地草稿范围，以免扩大到全部站点。")
            : String(localized: "在独立面板预览并替换站点文章正文；不包含仅本地草稿。")
        )
        .accessibilityLabel("跨文章批量查找替换")
        .accessibilityIdentifier("workspace-command-palette-batch-replace")
      }

      if parsedQuery.invalidFilters.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: WorkbenchSpacing.tight) {
            Text("快捷语法：")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
            ForEach(Self.syntaxTokens, id: \.label) { item in
              Button {
                appendSyntaxToken(item.token)
              } label: {
                Text(verbatim: item.label)
                  .font(.workbenchMetadata.monospaced())
                  .foregroundStyle(.workbenchSecondary)
                  .padding(.horizontal, WorkbenchSpacing.icon)
                  .padding(.vertical, 2)
                  .background(WorkbenchBackgroundStyle.control, in: Capsule())
              }
              .buttonStyle(
                WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.bubble)
              )
              .help(String(localized: "点击插入过滤条件 \(item.label)"))
              .accessibilityLabel(String(localized: "插入过滤条件 \(item.label)"))
              .accessibilityIdentifier("command-palette-syntax-chip-\(item.label)")
            }
          }
        }
      } else {
        Label(
          "无法识别的搜索条件：\(parsedQuery.invalidFilters.joined(separator: "、"))",
          systemImage: "exclamationmark.triangle"
        )
        .font(.workbenchMetadata)
        .foregroundStyle(WorkbenchTheme.warning)
      }
    }
  }

  static func appendingSyntaxToken(_ token: String, to query: String) -> String {
    if query.isEmpty || query.last?.isWhitespace == true {
      return query + token
    }
    return query + " " + token
  }

  private func appendSyntaxToken(_ token: String) {
    query = Self.appendingSyntaxToken(token, to: query)
    onRefocusSearch?()
  }

  private var fieldFiltersMenu: some View {
    Menu {
      fieldButtons(excluding: false)
      Divider()
      Button {
        appendSyntaxToken("-")
      } label: {
        Label("排除关键词", systemImage: "minus.circle")
      }
      Menu("按字段排除") {
        fieldButtons(excluding: true)
      }
    } label: {
      Label("筛选条件", systemImage: "line.3.horizontal.decrease.circle")
    }
    .menuStyle(.borderlessButton)
    .fixedSize()
    .help("用双引号搜索完整短语，在条件前加减号可排除匹配。")
    .accessibilityLabel("筛选条件")
    .accessibilityIdentifier("workspace-command-palette-article-filters")
  }

  private func fieldButtons(excluding: Bool) -> some View {
    ForEach(DraftFullTextSearchField.allCases, id: \.self) { field in
      let token = (excluding ? "-" : "") + field.queryPrefix
      Button {
        appendSyntaxToken(token)
      } label: {
        Label {
          Text(verbatim: field.localizedDisplayName + "  " + token)
        } icon: {
          Image(systemName: field.systemImage)
        }
      }
      .accessibilityIdentifier("command-palette-filter-\(token)")
    }
  }

  private var savedQueriesMenu: some View {
    Menu {
      if savedQueries.isEmpty {
        Text("尚未保存查询")
      } else {
        ForEach(savedQueries) { savedQuery in
          Button {
            query = savedQuery.query
            scope = savedQuery.scope
          } label: {
            Text(verbatim: savedQuery.query + " · " + savedQuery.scope.localizedDisplayName)
          }
        }
      }
      Divider()
      Button {
        savedQueriesStorage = DraftFullTextSavedQueryService.encode(
          DraftFullTextSavedQueryService.saving(query: query, scope: scope, in: savedQueries)
        )
      } label: {
        Label("保存当前查询", systemImage: "bookmark")
      }
      .disabled(!parsedQuery.hasCriteria)

      if !savedQueries.isEmpty {
        Menu("删除保存的查询") {
          ForEach(savedQueries) { savedQuery in
            Button(role: .destructive) {
              savedQueriesStorage = DraftFullTextSavedQueryService.encode(
                DraftFullTextSavedQueryService.removing(id: savedQuery.id, from: savedQueries)
              )
            } label: {
              Text(verbatim: savedQuery.query + " · " + savedQuery.scope.localizedDisplayName)
            }
          }
        }
      }
    } label: {
      Label("保存的查询", systemImage: "bookmark")
    }
    .menuStyle(.borderlessButton)
    .fixedSize()
    .help("保存、载入或删除全文搜索查询")
    .accessibilityLabel("保存的全文搜索查询")
  }
}

struct WorkspaceCommandPaletteFooterBar: View {
  let resultCount: Int

  var body: some View {
    HStack(spacing: WorkbenchSpacing.card) {
      if resultCount > 0 {
        let countText = resultCount.formatted()
        Text("共 \(countText) 项可打开")
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
      }
      Spacer(minLength: WorkbenchSpacing.control)
      HStack(spacing: WorkbenchSpacing.control) {
        shortcutHint(key: "↑↓", label: "选择")
        shortcutHint(key: "↩", label: "打开")
        shortcutHint(key: "⌃⇥", label: "切换范围")
        shortcutHint(key: "⎋", label: "关闭")
      }
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.icon)
    .background(WorkbenchSurface.sidebar.opacity(0.45))
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("workspace-command-palette-footer")
  }

  private func shortcutHint(key: String, label: LocalizedStringKey) -> some View {
    HStack(spacing: WorkbenchSpacing.tight) {
      Text(verbatim: key).workbenchShortcutKeycap()
      Text(label)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
  }
}

enum WorkspaceCommandPalettePromptRanking {
  static func stablyRanked(
    _ prompts: [AIPublishingQuickPrompt],
    recentIDList: [String]
  ) -> [AIPublishingQuickPrompt] {
    let unique = Dictionary(grouping: prompts, by: \.id)
      .compactMap(\.value.first)
    let recentOrder = Dictionary(
      uniqueKeysWithValues: recentIDList.enumerated().map {
        ($0.element, $0.offset)
      }
    )
    return unique.sorted { lhs, rhs in
      let lhsRecent = recentOrder[lhs.rawValue] ?? Int.max
      let rhsRecent = recentOrder[rhs.rawValue] ?? Int.max
      if lhsRecent != rhsRecent {
        return lhsRecent < rhsRecent
      }
      let lhsPrimary = AIPublishingQuickPrompt.primaryPrompts.contains(lhs)
      let rhsPrimary = AIPublishingQuickPrompt.primaryPrompts.contains(rhs)
      if lhsPrimary != rhsPrimary {
        return lhsPrimary
      }
      return
        lhs.localizedDisplayName.localizedStandardCompare(rhs.localizedDisplayName)
        == .orderedAscending
    }
  }
}

struct PaletteCommand: Identifiable {
  let id: String
  let title: String
  let detail: String
  let systemImage: String
  var shortcut: String? = nil
  let action: () -> Void

  static func ranked(_ items: [Self], by favorites: [String]) -> [Self] {
    guard !favorites.isEmpty else { return items }
    let pinned = favorites.compactMap { id in items.first { $0.id == id } }
    return pinned + items.filter { !favorites.contains($0.id) }
  }
}

extension WorkspaceCommandPalette {
  func registeredAutomationCommand(
    _ command: WorkbenchAutomationCommandID,
    shortcut: String? = nil,
    action: @escaping () -> Void
  ) -> PaletteCommand {
    guard let descriptor = WorkbenchAutomationRegistry.descriptor(for: command) else {
      return PaletteCommand(
        id: "automation:\(command.rawValue)",
        title: command.rawValue,
        detail: "",
        systemImage: "questionmark.circle",
        shortcut: shortcut,
        action: action
      )
    }
    return PaletteCommand(
      id: "automation:\(command.rawValue)",
      title: descriptor.title,
      detail: descriptor.detail,
      systemImage: descriptor.systemImage,
      shortcut: shortcut,
      action: action
    )
  }
}

struct PaletteFavoriteButton: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let store: WorkbenchStore
  let command: PaletteCommand
  @State private var failure: String?

  var body: some View {
    let siteID = store.activeProfileID
    let current = store.writingPreferences[siteID]
    let pinned = current.commands.contains(command.id)
    let label = pinned ? String(localized: "取消命令收藏") : String(localized: "收藏命令")
    Button {
      guard pinned || current.commands.count < 24 else {
        failure = String(localized: "最多收藏 24 条命令，请先取消一条收藏。")
        return
      }
      var updated = current
      updated.toggleCommand(command.id)
      if !store.saveWritingPreferences(updated, for: siteID) {
        failure = String(localized: "未能保存写作偏好，请检查工作区状态。")
      }
    } label: {
      Image(systemName: pinned ? "star.fill" : "star")
        .foregroundStyle(pinned ? workbenchAccentColor : WorkbenchTheme.secondaryText)
        .frame(width: 26, height: 26)
        .contentShape(Rectangle())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle())
    .help(label)
    .accessibilityLabel(Text(verbatim: label + " · " + command.title))
    .accessibilityIdentifier("workspace-command-favorite-" + command.id)
    .popover(isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Text(failure ?? "").frame(maxWidth: 240).padding()
    }
  }
}

struct PaletteSnapshot {
  let commands: [PaletteCommand]
  let aiPrompts: [AIPublishingQuickPrompt]
  let drafts: [ArticleDraft]
  let articleHits: [DraftFullTextSearchHit]
  let articleMatchCount: Int
  let knowledgeResults: [KnowledgeSearchResult]
  let rssResults: [RSSWorkspacePaletteSearchResult]
  let resourceSections: [WorkspaceSection]
  let rssSections: [WorkspaceSection]
  let workspaceSections: [WorkspaceSection]
  let settings: [SettingsSearchItem]
  let results: [PaletteResult]
}

struct PaletteResult {
  let id: String
  let action: () -> Void
}

struct WorkspaceCommandPaletteRowView: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let selectionState: WorkspaceCommandPaletteSelectionModel
  let id: String
  let title: String
  let detail: String
  let systemImage: String
  let shortcut: String?
  let detailLineLimit: Int
  let identifierOverride: String?
  let action: () -> Void

  var body: some View {
    let isSelected = selectionState.selectedID == id
    Button {
      selectionState.select(id)
      action()
    } label: {
      HStack(spacing: 11) {
        Image(systemName: systemImage)
          .frame(width: 22)
          .foregroundStyle(isSelected ? workbenchAccentColor : WorkbenchTheme.secondaryText)
        VStack(alignment: .leading, spacing: 2) {
          Text(title).foregroundStyle(.primary).workbenchTruncatedTitle(title)
          if !detail.isEmpty {
            Text(detail)
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(detailLineLimit)
              .multilineTextAlignment(.leading)
          }
        }
        Spacer()
        if let shortcut { Text(shortcut).workbenchShortcutKeycap() }
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.control)
      .contentShape(Rectangle())
      .background(
        isSelected
          ? workbenchAccentColor.opacity(WorkbenchOpacity.selectionBackground) : Color.clear,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle())
    .id(id)
    .onHover(perform: handleHover)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier(identifierOverride ?? "workspace-command-palette-result-\(id)")
  }

  func handleHover(_ isHovering: Bool) {
    if isHovering { selectionState.select(id) }
  }
}

struct WorkspaceCommandPaletteScrollObserver: View {
  let selectionState: WorkspaceCommandPaletteSelectionModel
  let proxy: ScrollViewProxy

  var body: some View {
    Color.clear
      .frame(width: 0, height: 0)
      .onChange(of: selectionState.scrollRevision) { _, _ in
        guard let selectedID = selectionState.selectedID else { return }
        proxy.scrollTo(selectedID, anchor: .center)
      }
  }
}
