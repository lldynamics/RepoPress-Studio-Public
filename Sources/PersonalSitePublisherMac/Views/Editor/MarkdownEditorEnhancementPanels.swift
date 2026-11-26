import PublishingWorkbenchCore
import SwiftUI

struct MarkdownInternalLinkPicker: View {
  @Environment(\.dismiss) private var dismiss
  let draft: ArticleDraft
  let drafts: [ArticleDraft]
  let profile: SiteProfile
  let selectedText: String
  let onInsert: (MarkdownInternalLinkSuggestion) -> Void
  let onOpenBacklink: (ArticleDraft.ID) -> Void
  let onInsertExternalLink: () -> Void
  @State private var query = ""
  @FocusState private var isQueryFocused: Bool

  var body: some View {
    VStack(spacing: 0) {
      panelHeader(title: "插入站内链接", systemImage: "link.badge.plus")
      Divider()
      HStack {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.workbenchSecondary)
        TextField("搜索标题、Slug、标签或摘要", text: $query)
          .textFieldStyle(.plain)
          .focused($isQueryFocused)
          .accessibilityLabel("搜索标题、Slug、标签或摘要")
      }
      .padding(WorkbenchSpacing.card)
      Divider()

      HSplitView {
        VStack(alignment: .leading, spacing: 8) {
          Text("可链接文章")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
          if suggestions.isEmpty {
            ContentUnavailableView("没有匹配文章", systemImage: "link.badge.plus")
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else {
            List(suggestions) { suggestion in
              Button {
                onInsert(suggestion)
                dismiss()
              } label: {
                VStack(alignment: .leading, spacing: 3) {
                  Text(suggestion.title)
                    .foregroundStyle(.primary)
                  Text(suggestion.destination)
                    .font(.workbenchMetadata.monospaced())
                    .foregroundStyle(.workbenchSecondary)
                  if !suggestion.summary.isEmpty {
                    Text(suggestion.summary)
                      .font(.workbenchMetadata)
                      .foregroundStyle(.workbenchSecondary)
                      .lineLimit(2)
                  }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
              }
              .buttonStyle(WorkbenchFocusRingButtonStyle())
            }
            .listStyle(.inset)
          }
        }
        .padding(WorkbenchSpacing.card)
        .frame(minWidth: 360)

        VStack(alignment: .leading, spacing: 10) {
          Text("反向链接")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
          if backlinks.isEmpty {
            Text("还没有其他文章链接到当前文章。")
              .font(.workbenchBody)
              .foregroundStyle(.workbenchSecondary)
          } else {
            ForEach(backlinks) { backlink in
              Button {
                onOpenBacklink(backlink.sourceDraftID)
                dismiss()
              } label: {
                Label(backlink.sourceTitle, systemImage: "arrow.turn.down.left")
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .buttonStyle(WorkbenchFocusRingButtonStyle())
            }
          }
          Spacer()
          Button {
            onInsertExternalLink()
            dismiss()
          } label: {
            Label("插入外部链接模板", systemImage: "globe")
          }
        }
        .padding(WorkbenchSpacing.content)
        .frame(minWidth: 220, maxWidth: 280, maxHeight: .infinity, alignment: .topLeading)
      }
    }
    .workbenchSheetSize(.detail)
    .onAppear { isQueryFocused = true }
    .accessibilityLabel("站内链接选择器")
  }

  private var suggestions: [MarkdownInternalLinkSuggestion] {
    MarkdownInternalLinkService.suggestions(
      for: draft,
      among: drafts,
      profile: profile,
      query: query
    )
  }

  private var backlinks: [MarkdownBacklink] {
    MarkdownInternalLinkService.backlinks(to: draft, among: drafts, profile: profile)
  }

  private func panelHeader(title: String, systemImage: String) -> some View {
    HStack {
      Label(title, systemImage: systemImage)
        .font(.workbenchHeadline)
      Spacer()
      Button("完成") { dismiss() }
    }
    .padding(WorkbenchSpacing.content)
  }
}

struct MarkdownDiagnosticsPanel: View {
  @Environment(\.dismiss) private var dismiss
  let diagnostics: [MarkdownInlineDiagnostic]
  let onSelect: (MarkdownInlineDiagnostic) -> Void
  let onQuickFix: (MarkdownInlineDiagnostic) -> Void

  var body: some View {
    let symbol = diagnostics.isEmpty ? "checkmark.circle.fill" : "waveform.badge.exclamationmark"
    VStack(spacing: 0) {
      HStack {
        Label("正文诊断", systemImage: symbol).font(.workbenchHeadline)
          .foregroundStyle(diagnostics.isEmpty ? WorkbenchTheme.success : .primary)
        Spacer()
        Text(diagnostics.isEmpty ? "没有发现问题" : "\(diagnostics.count) 项")
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
        Button("完成") { dismiss() }
      }
      .padding(WorkbenchSpacing.content)
      Divider()

      if diagnostics.isEmpty {
        ContentUnavailableView(
          "正文检查通过",
          systemImage: "checkmark.seal.fill",
          description: Text("标题层级、图片 alt 和脚注引用没有发现问题。")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List(diagnostics) { diagnostic in
          VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
              Label(
                diagnostic.title,
                systemImage: diagnostic.severity == .error ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill"
              )
              .foregroundStyle(diagnostic.severity == .error ? WorkbenchTheme.risk : WorkbenchTheme.warning)
              Spacer()
              Text("位置 \(diagnostic.range.location)")
                .font(.workbenchMetadata.monospacedDigit())
                .foregroundStyle(.workbenchSecondary)
            }
            Text(diagnostic.message)
              .font(.workbenchBody)
              .foregroundStyle(.workbenchSecondary)
            HStack {
              Button("定位") {
                onSelect(diagnostic)
                dismiss()
              }
              if diagnostic.quickFixTitle != nil {
                Button("快速修复") {
                  onQuickFix(diagnostic)
                }
                .workbenchProminentActionStyle()
              }
            }
            .controlSize(.small)
          }
          .padding(.vertical, WorkbenchSpacing.tight)
        }
      }
    }
    .workbenchSheetSize(.compact)
    .accessibilityLabel("Markdown 正文诊断")
  }
}

private enum MarkdownSnippetLibraryFilter: String, CaseIterable, Identifiable {
  case all
  case components
  case templates
  case snippets

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all:
      return "全部"
    case .components:
      return "SSG 组件"
    case .templates:
      return "文章模板"
    case .snippets:
      return "正文片段"
    }
  }
}

struct MarkdownSnippetLibraryPanel: View {
  @Environment(\.dismiss) private var dismiss
  let draft: ArticleDraft
  let siteProfile: SiteProfile
  let siteName: String
  let storedCustomSnippets: [MarkdownSnippet]
  let onInsert: (MarkdownSnippet) -> Void
  let onSaveCustomSnippet: (MarkdownSnippet) -> Void
  let onDeleteCustomSnippet: (MarkdownSnippet) -> Void
  @State private var query = ""
  @State private var selectedFilter: MarkdownSnippetLibraryFilter = .all
  @State private var selectedKind: MarkdownSnippetKind?
  @State private var customSnippets: [MarkdownSnippet] = []
  @State private var snippetBeingEdited: MarkdownSnippet?
  @State private var snippetPendingDeletion: MarkdownSnippet?
  @State private var isCustomSnippetEditorPresented = false
  @State private var themeShortcodes: [ThemeShortcodeDefinition] = []
  @FocusState private var isQueryFocused: Bool

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label("SSG 组件、模板与正文片段", systemImage: "rectangle.3.group")
          .font(.workbenchHeadline)
        Spacer()
        if !themeShortcodes.isEmpty {
          Menu {
            ForEach(themeShortcodes) { definition in
              Button(definition.name) { insertThemeShortcode(definition) }
                .help(shortcodeParameterHint(definition))
            }
          } label: {
            Label("插入短代码或组件", systemImage: "curlybraces.square")
          }
          .accessibilityIdentifier("insert-theme-shortcode-menu")
        }
        Button {
          snippetBeingEdited = nil
          isCustomSnippetEditorPresented = true
        } label: {
          Label("新建站点片段", systemImage: "plus")
        }
        .help("为“\(siteName)”创建可复用的片段")
        .accessibilityLabel("新建当前站点片段")
        Button("完成") { dismiss() }
      }
      .padding(WorkbenchSpacing.content)
      Divider()
      HStack(spacing: 10) {
        TextField("搜索模板或片段", text: $query)
          .textFieldStyle(.roundedBorder)
          .focused($isQueryFocused)
          .accessibilityLabel("搜索模板或片段")
        Picker("类型", selection: $selectedKind) {
          Text("全部").tag(MarkdownSnippetKind?.none)
          Text("文章模板").tag(MarkdownSnippetKind?.some(.articleTemplate))
          Text("正文片段").tag(MarkdownSnippetKind?.some(.snippet))
        }
        .frame(width: 140)
        Picker("显示", selection: $selectedFilter) {
          ForEach(MarkdownSnippetLibraryFilter.allCases) { filter in
            Text(filter.title).tag(filter)
          }
        }
        .frame(width: 120)
      }
      .padding(WorkbenchSpacing.card)
      Divider()

      List {
        if selectedFilter == .all || selectedFilter == .components {
          let visibleDefinitions = themeShortcodes.filter { definition in
            (selectedKind == nil || selectedKind == .snippet)
              && (query.trimmedForPublishing.isEmpty
                || definition.name.localizedStandardContains(query)
                || shortcodeParameterHint(definition).localizedStandardContains(query))
          }
          if !visibleDefinitions.isEmpty {
            Section("可用短代码与组件") {
              ForEach(visibleDefinitions) { definition in
                HStack(spacing: 12) {
                  Image(systemName: "curlybraces.square")
                    .foregroundStyle(.workbenchSecondary)
                  VStack(alignment: .leading, spacing: 3) {
                    Text(definition.name).font(.workbenchBody.weight(.medium))
                    Text(shortcodeParameterHint(definition))
                      .font(.workbenchMetadata)
                      .foregroundStyle(.workbenchSecondary)
                    Text(definition.insertionTemplate)
                      .font(.workbenchMetadata.monospaced())
                      .foregroundStyle(.workbenchSecondary)
                      .lineLimit(2)
                  }
                  Spacer()
                  Button("插入") { insertThemeShortcode(definition) }
                    .workbenchProminentActionStyle()
                }
              }
            }
          }
        }
        ForEach(filteredSnippets) { snippet in
          HStack(spacing: 12) {
            if let previewKind = snippet.previewKind {
              MarkdownSSGComponentThumbnail(
                kind: previewKind,
                title: snippet.title,
                previewText: MarkdownSnippetLibraryService.expandedMarkdown(
                  for: snippet, draft: draft
                )
              )
              .scaleEffect(0.74)
              .frame(width: 126, height: 60)
            } else {
              Image(systemName: snippet.systemImage)
                .font(.workbenchTitle3)
                .frame(width: 28)
                .foregroundStyle(.workbenchSecondary)
            }
            VStack(alignment: .leading, spacing: 3) {
              Text(snippet.title)
                .font(.workbenchBody.weight(.medium))
              Text(snippet.detail.isEmpty ? "站点自定义片段" : snippet.detail)
                .font(.workbenchSupporting)
                .foregroundStyle(.workbenchSecondary)
              if snippet.isSiteScoped {
                Label(siteName, systemImage: "building.2")
                  .font(.workbenchMetadata)
                  .foregroundStyle(.workbenchSecondary)
              }
              Text(MarkdownSnippetLibraryService.expandedMarkdown(for: snippet, draft: draft))
                .font(.workbenchMetadata.monospaced())
                .foregroundStyle(.workbenchSecondary)
                .lineLimit(2)
              if let shortcut = snippet.shortcut {
                Label("/\(shortcut)", systemImage: "keyboard")
                  .font(.workbenchMetadata)
                  .foregroundStyle(.workbenchSecondary)
              }
            }
            Spacer()
            Button("插入") {
              onInsert(snippet)
              dismiss()
            }
            .workbenchProminentActionStyle()
            if snippet.isSiteScoped {
              Menu {
                Button("编辑") {
                  snippetBeingEdited = snippet
                  isCustomSnippetEditorPresented = true
                }
                Button("删除", role: .destructive) {
                  snippetPendingDeletion = snippet
                }
              } label: {
                Image(systemName: "ellipsis.circle")
              }
              .menuStyle(.borderlessButton)
              .fixedSize()
              .help("管理站点片段")
              .accessibilityLabel("管理片段：\(snippet.title)")
            }
          }
          .padding(.vertical, WorkbenchSpacing.tight)
        }
      }
    }
    .workbenchSheetSize(.detail)
    .onAppear {
      customSnippets = storedCustomSnippets
      isQueryFocused = true
    }
    .sheet(isPresented: $isCustomSnippetEditorPresented) {
      MarkdownCustomSnippetEditorPanel(
        siteProfileID: draft.siteProfileID,
        siteName: siteName,
        snippet: snippetBeingEdited,
        onSave: saveCustomSnippet
      )
    }
    .confirmationDialog(
      "删除站点片段？",
      isPresented: deleteConfirmationPresented,
      titleVisibility: .visible
    ) {
      if let snippetPendingDeletion {
        Button("删除“\(snippetPendingDeletion.title)”", role: .destructive) {
          deleteCustomSnippet(snippetPendingDeletion)
        }
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("删除后不会影响已经插入文章的内容。")
    }
    .accessibilityLabel("SSG 组件、文章模板与正文片段")
    .task(id: siteProfile) {
      let profile = siteProfile
      let catalog = await Task.detached(priority: .utility) {
        ThemeShortcodeCatalogService().catalog(profile: profile)
      }.value
      guard !Task.isCancelled else { return }
      themeShortcodes = catalog.definitions
    }
  }

  private func shortcodeParameterHint(_ definition: ThemeShortcodeDefinition) -> String {
    let names = definition.parameters.map { parameter in
      parameter.defaultValue.map { "\(parameter.name)=\($0)" } ?? parameter.name
    }
    return names.isEmpty ? String(localized: "无需参数") : names.joined(separator: " · ")
  }

  private func insertThemeShortcode(_ definition: ThemeShortcodeDefinition) {
    let snippet = MarkdownSnippet(
      id: "theme-shortcode-\(definition.name)",
      title: definition.name,
      detail: shortcodeParameterHint(definition),
      systemImage: "curlybraces.square",
      kind: .snippet,
      markdown: definition.insertionTemplate,
      previewKind: .custom
    )
    onInsert(snippet)
    dismiss()
  }

  private var filteredSnippets: [MarkdownSnippet] {
    MarkdownSnippetLibraryService.availableSnippets(
      for: draft.siteProfileID,
      customSnippets: customSnippets
    ).filter { snippet in
      (selectedKind == nil || snippet.kind == selectedKind)
        && filterMatches(snippet)
        && (query.trimmedForPublishing.isEmpty
          || snippet.title.localizedStandardContains(query)
          || snippet.detail.localizedStandardContains(query)
          || snippet.markdown.localizedStandardContains(query))
    }
  }

  private func filterMatches(_ snippet: MarkdownSnippet) -> Bool {
    switch selectedFilter {
    case .all:
      return true
    case .components:
      return snippet.isSSGComponent
    case .templates:
      return snippet.kind == .articleTemplate
    case .snippets:
      return snippet.kind == .snippet && !snippet.isSSGComponent
    }
  }

  private var deleteConfirmationPresented: Binding<Bool> {
    Binding(
      get: { snippetPendingDeletion != nil },
      set: { isPresented in
        if !isPresented {
          snippetPendingDeletion = nil
        }
      }
    )
  }

  private func saveCustomSnippet(_ snippet: MarkdownSnippet) {
    customSnippets = MarkdownSnippetLibraryService.savingCustomSnippet(
      id: snippet.id,
      title: snippet.title,
      detail: snippet.detail,
      kind: snippet.kind,
      markdown: snippet.markdown,
      siteProfileID: draft.siteProfileID,
      shortcut: snippet.shortcut,
      previewKind: snippet.previewKind,
      selectionToken: snippet.selectionToken,
      in: customSnippets
    )
    if let saved = customSnippets.first(where: { $0.id == snippet.id }) {
      onSaveCustomSnippet(saved)
    }
  }

  private func deleteCustomSnippet(_ snippet: MarkdownSnippet) {
    customSnippets = MarkdownSnippetLibraryService.removingCustomSnippet(
      id: snippet.id,
      from: customSnippets
    )
    snippetPendingDeletion = nil
    onDeleteCustomSnippet(snippet)
  }
}

private struct MarkdownCustomSnippetEditorPanel: View {
  @Environment(\.dismiss) private var dismiss
  let siteProfileID: UUID
  let siteName: String
  let snippet: MarkdownSnippet?
  let onSave: (MarkdownSnippet) -> Void
  @State private var title: String
  @State private var detail: String
  @State private var kind: MarkdownSnippetKind
  @State private var markdown: String
  @State private var shortcut: String
  @FocusState private var isTitleFocused: Bool

  init(
    siteProfileID: UUID,
    siteName: String,
    snippet: MarkdownSnippet?,
    onSave: @escaping (MarkdownSnippet) -> Void
  ) {
    self.siteProfileID = siteProfileID
    self.siteName = siteName
    self.snippet = snippet
    self.onSave = onSave
    _title = State(initialValue: snippet?.title ?? "")
    _detail = State(initialValue: snippet?.detail ?? "")
    _kind = State(initialValue: snippet?.kind ?? .snippet)
    _markdown = State(initialValue: snippet?.markdown ?? "")
    _shortcut = State(initialValue: snippet?.shortcut.map { "/\($0)" } ?? "")
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label(snippet == nil ? "新建站点片段" : "编辑站点片段", systemImage: "text.badge.plus")
          .font(.workbenchHeadline)
        Spacer()
      }
      .padding(WorkbenchSpacing.content)
      Divider()

      Form {
        Section("所属站点") {
          Label(siteName, systemImage: "building.2")
        }
        Section("片段信息") {
          TextField("名称", text: $title)
            .focused($isTitleFocused)
            .accessibilityLabel("站点片段名称")
          TextField("说明（可选）", text: $detail)
            .accessibilityLabel("说明（可选）")
          Picker("类型", selection: $kind) {
            Text("文章模板").tag(MarkdownSnippetKind.articleTemplate)
            Text("正文片段").tag(MarkdownSnippetKind.snippet)
          }
          TextField("快捷键（可选，如 /callout）", text: $shortcut)
            .accessibilityLabel("站点片段快捷键")
        }
        Section("Markdown 内容") {
          TextEditor(text: $markdown)
            .font(.workbenchBody.monospaced())
            .frame(minHeight: 210)
            .accessibilityLabel("站点片段 Markdown 内容")
          Text("可使用 {{title}}、{{slug}} 和 {{date}} 占位符。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
      }
      .formStyle(.grouped)

      Divider()

      HStack {
        Button("取消") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Spacer()
        Button("保存") { save() }
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
          .disabled(!canSave)
      }
      .padding(WorkbenchSpacing.content)
    }
    .workbenchSheetSize(.compact)
    .onAppear { isTitleFocused = true }
    .accessibilityLabel(snippet == nil ? "新建站点片段" : "编辑站点片段")
  }

  private var canSave: Bool {
    !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func save() {
    guard let saved = MarkdownSnippetLibraryService.savingCustomSnippet(
        id: snippet?.id,
        title: title,
        detail: detail,
        kind: kind,
        markdown: markdown,
        siteProfileID: siteProfileID,
        shortcut: shortcut,
        previewKind: snippet?.previewKind,
        selectionToken: snippet?.selectionToken,
        in: []
    ).first else {
      return
    }
    onSave(saved)
    dismiss()
  }
}
