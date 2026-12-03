import AppKit
import PublishingWorkbenchCore
import SwiftUI

enum JinfangSitePageFilenameHelper {
  static func suggestedFilename(from title: String) -> String? {
    let ascii =
      title
      .lowercased()
      .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
      .filter { !$0.isEmpty }
      .joined(separator: "-")
    guard !ascii.isEmpty else { return nil }
    return "\(ascii).md"
  }
}

struct JinfangSitePagesView: View {
  @Environment(\.dismiss) private var dismiss
  @StateObject private var model: JinfangSitePagesEditorModel
  @State private var showingCloseConfirmation = false
  @State private var showingReloadConfirmation = false
  @State private var showingCreatePage = false
  @State private var newPageTitle = ""
  @State private var newPageFilename = ""
  @State private var pageSearchText = ""
  @State private var statusRowGeneration = 0
  let onPreview: (JinfangSitePagesEditorModel.Page) -> Void

  init(
    repositoryRoot: URL,
    configuration: SitePageServiceConfiguration = .jinfangDefault,
    onPreview: @escaping (JinfangSitePagesEditorModel.Page) -> Void
  ) {
    _model = StateObject(
      wrappedValue: JinfangSitePagesEditorModel(
        repositoryRoot: repositoryRoot,
        configuration: configuration
      )
    )
    self.onPreview = onPreview
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      if let error = model.errorMessage {
        HStack(alignment: .top) {
          Label(error, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(WorkbenchTheme.risk)
            .textSelection(.enabled)
          Spacer()
          Button("关闭提示") { model.errorMessage = nil }
        }
        .font(.workbenchSupporting)
        .padding()
        .accessibilityIdentifier("jinfang-site-pages-error")
        Divider()
      }
      HSplitView {
        pageList.frame(minWidth: 215, idealWidth: 250, maxWidth: 340)
        if let document = model.selectedDocument {
          editor(document).frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        } else {
          EmptyStateView(
            title: "没有可编辑的站点页面",
            message: "刷新后会列出首页、独立页面、栏目页和年份页。",
            systemImage: "doc.text"
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    }
    .frame(minWidth: 760, idealWidth: 1050, minHeight: 560, idealHeight: 740)
    .accessibilityIdentifier("jinfang-site-pages")
    .interactiveDismissDisabled(model.hasUnsavedChanges)
    .onAppear { model.start() }
    .onDisappear { model.stop() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    {
      _ in model.refresh()
    }
    .sheet(isPresented: $showingCreatePage) { createPageForm }
    .alert("保留站点页面修改？", isPresented: $showingCloseConfirmation) {
      Button("全部保存并关闭") { if model.saveAll() { dismiss() } }
      Button("放弃修改并关闭", role: .destructive) { dismiss() }
      Button("继续编辑", role: .cancel) {}
    } message: {
      Text("还有未保存的页面。保存失败时会保留编辑内容并继续显示此窗口。")
    }
    .alert("放弃当前页面的修改？", isPresented: $showingReloadConfirmation) {
      Button("放弃修改并重新载入", role: .destructive) { model.reloadSelected() }
      Button("继续编辑", role: .cancel) {}
    } message: {
      Text("将读取磁盘上的最新原文件，替换当前页面的未保存内容。")
    }
  }

  private var header: some View {
    HStack {
      VStack(alignment: .leading, spacing: 4) {
        Text("站点页面").font(.workbenchSectionTitle)
        Text(model.repositoryRoot.lastPathComponent)
          .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
          .help(model.repositoryRoot.path)
      }
      Spacer()
      if model.hasUnsavedChanges {
        Text("有未保存的修改").font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
          .accessibilityIdentifier("jinfang-site-pages-unsaved")
      }
      Button("新建独立页面", systemImage: "plus") {
        newPageTitle = ""
        newPageFilename = ""
        model.errorMessage = nil
        showingCreatePage = true
      }
      .accessibilityIdentifier("jinfang-site-page-create")
      Button("刷新") { model.refresh() }
        .accessibilityIdentifier("jinfang-site-pages-refresh")
      Button("完成") {
        if model.hasUnsavedChanges { showingCloseConfirmation = true } else { dismiss() }
      }
      .keyboardShortcut(.cancelAction)
      .accessibilityIdentifier("jinfang-site-pages-done")
    }.padding()
  }

  private var createPageForm: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      Text("新建独立页面").font(.workbenchSectionTitle)
      TextField("页面标题", text: $newPageTitle)
        .accessibilityLabel("页面标题")
        .accessibilityIdentifier("jinfang-site-page-create-title")
      HStack(spacing: WorkbenchSpacing.icon) {
        TextField("文件名（例如 about.md）", text: $newPageFilename)
          .accessibilityLabel("文件名")
          .accessibilityIdentifier("jinfang-site-page-create-filename")
        if newPageFilename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          let suggested = JinfangSitePageFilenameHelper.suggestedFilename(from: newPageTitle)
        {
          Button("用标题生成") {
            newPageFilename = suggested
          }
          .buttonStyle(.borderless)
          .controlSize(.small)
          .accessibilityIdentifier("jinfang-site-page-suggest-filename")
        }
      }
      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        Text("站点路径").font(.workbenchBody.weight(.semibold))
        Text(model.newPageRoute(filename: newPageFilename) ?? String(localized: "输入有效文件名后显示路径"))
          .font(.workbenchBody.monospaced()).textSelection(.enabled)
          .accessibilityIdentifier("jinfang-site-page-create-route")
      }
      Text("新页面将以草稿保存。准备公开时，把源文件中的 draft 改为 false。")
        .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
      if let error = model.errorMessage {
        Text(error).font(.workbenchSupporting).foregroundStyle(WorkbenchTheme.risk)
          .textSelection(.enabled).accessibilityIdentifier("jinfang-site-page-create-error")
      }
      HStack {
        Spacer()
        Button("取消") { showingCreatePage = false }
          .keyboardShortcut(.cancelAction)
        Button("创建草稿") {
          if model.createPage(title: newPageTitle, filename: newPageFilename) {
            showingCreatePage = false
          }
        }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .disabled(
          newPageTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || model.newPageRoute(filename: newPageFilename) == nil
        )
        .accessibilityIdentifier("jinfang-site-page-create-confirm")
      }
    }
    .textFieldStyle(.roundedBorder)
    .padding(WorkbenchSpacing.spacious)
    .frame(minWidth: 440, idealWidth: 480)
    .onExitCommand { showingCreatePage = false }
    .accessibilityIdentifier("jinfang-site-page-create-form")
  }

  private func matchesPageSearch(_ page: JinfangSitePagesEditorModel.Page) -> Bool {
    let query = pageSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return true }
    return page.title.localizedCaseInsensitiveContains(query)
      || page.route.localizedCaseInsensitiveContains(query)
      || page.relativePath.localizedCaseInsensitiveContains(query)
  }

  private var pageList: some View {
    VStack(spacing: 0) {
      if model.pages.count > 5 {
        HStack(spacing: WorkbenchSpacing.icon) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(.workbenchSecondary)
          TextField("筛选页面或路径", text: $pageSearchText)
            .textFieldStyle(.plain)
            .font(.workbenchMetadata)
            .accessibilityLabel("筛选站点页面")
            .accessibilityIdentifier("jinfang-site-pages-search")
          if !pageSearchText.isEmpty {
            Button {
              pageSearchText = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.workbenchSecondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("清空站点页面筛选")
            .accessibilityIdentifier("jinfang-site-pages-search-clear")
          }
        }
        .padding(WorkbenchSpacing.control)
        Divider()
      }

      List {
        Section("首页与独立页面") {
          ForEach(
            model.pages.filter {
              ($0.kind == .home || $0.kind == .standalone) && matchesPageSearch($0)
            }
          ) { page in
            pageButton(page)
          }
        }
        Section("栏目与年份") {
          ForEach(model.pages.filter { $0.kind == .section }) { section in
            let sectionYears = years(in: section).filter(matchesPageSearch)
            if matchesPageSearch(section) || !sectionYears.isEmpty {
              DisclosureGroup {
                if matchesPageSearch(section) {
                  pageButton(section)
                }
                ForEach(sectionYears) { page in pageButton(page) }
              } label: {
                Text(section.title)
              }
              .accessibilityIdentifier("jinfang-site-pages-section-\(section.relativePath)")
            }
          }
          ForEach(unsectionedYears.filter(matchesPageSearch)) { page in pageButton(page) }
        }
      }
      .listStyle(.sidebar)
      .accessibilityLabel("站点页面列表")
      .accessibilityIdentifier("jinfang-site-pages-list")
    }
  }

  private func pageButton(_ page: JinfangSitePagesEditorModel.Page) -> some View {
    Button {
      model.open(page)
    } label: {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: page.kind == .home ? "house" : "doc.text")
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(page.title).lineLimit(2)
          Text(page.route).font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        }
        Spacer(minLength: 0)
        if model.documents[page.id]?.isDirty == true {
          Image(systemName: "circle.fill")
            .font(.system(size: WorkbenchIconSize.bullet))
            .foregroundStyle(WorkbenchTheme.warning)
            .accessibilityLabel("未保存")
        }
      }
      .padding(.vertical, WorkbenchSpacing.tight)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .listRowBackground(model.selection == page.id ? Color.accentColor.opacity(0.15) : Color.clear)
    .accessibilityLabel(page.title + " " + page.route)
    .accessibilityAddTraits(model.selection == page.id ? .isSelected : [])
    .accessibilityIdentifier("jinfang-site-page-\(page.relativePath)")
  }

  private func editor(_ document: JinfangSitePagesEditorModel.Document) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text(document.page.title).font(.workbenchSectionTitle).textSelection(.enabled)
          HStack(spacing: WorkbenchSpacing.icon) {
            Text(document.page.relativePath).font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary).textSelection(.enabled)
            let fileURL = model.repositoryRoot.appendingPathComponent(document.page.relativePath)
            if FileManager.default.fileExists(atPath: fileURL.path) {
              Button {
                NSWorkspace.shared.activateFileViewerSelecting([fileURL])
              } label: {
                Image(systemName: "folder")
                  .font(.workbenchMetadata)
              }
              .buttonStyle(.borderless)
              .help("在访达中显示")
              .accessibilityLabel("在访达中显示原文件")
              .accessibilityIdentifier("jinfang-site-page-reveal")
            }
          }
        }
        Spacer()
        Button("重新载入原文件") {
          if document.isDirty { showingReloadConfirmation = true } else { model.reloadSelected() }
        }
        .accessibilityIdentifier("jinfang-site-page-reload")
        Button("保存原文件") { model.saveSelected() }
          .keyboardShortcut("s", modifiers: .command)
          .disabled(!document.isDirty)
          .accessibilityIdentifier("jinfang-site-page-save")
        Button("保存并预览") {
          if let page = model.saveForPreview() { onPreview(page) }
        }
        .accessibilityIdentifier("jinfang-site-page-preview")
      }
      if document.externalChange {
        Label(
          "原文件已在外部更改。你的修改仍保留；请先核对原文件，保存时不会覆盖外部修改。",
          systemImage: "exclamationmark.triangle"
        )
        .font(.workbenchSupporting).foregroundStyle(WorkbenchTheme.warning)
        .accessibilityIdentifier("jinfang-site-page-external-change")
      } else if let notice = model.notice {
        Text(notice).font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
          .accessibilityIdentifier("jinfang-site-page-notice")
      }
      if document.page.route == "/now/" {
        statusEditor
      }
      Text("页面源文件（元数据与正文）")
        .font(.workbenchBody.weight(.semibold))
      TextEditor(
        text: Binding(
          get: { model.selectedDocument?.source ?? "" },
          set: { model.updateSource($0) }
        )
      )
      .font(.workbenchBody.monospaced())
      .scrollContentBackground(.hidden)
      .padding(WorkbenchSpacing.control)
      .background(.background, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
      .overlay(
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .strokeBorder(WorkbenchBorderStyle.stroke)
      )
      .accessibilityLabel("站点页面源文件")
      .accessibilityIdentifier("jinfang-site-page-source")
      Text("切换页面或刷新会保留未保存内容；保存直接写回此处列出的原文件。")
        .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
    }
    .padding(WorkbenchSpacing.content)
  }

  @ViewBuilder
  private var statusEditor: some View {
    if let rows = model.statusRows {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        HStack {
          Text("近况卡片").font(.workbenchBody.weight(.semibold))
          Spacer()
          Button("添加近况行") {
            model.addStatusRow()
            statusRowGeneration += 1
          }
          .accessibilityIdentifier("jinfang-status-row-add")
        }
        ForEach(Array(rows.indices), id: \.self) { index in
          HStack {
            TextField("标签", text: statusBinding(index: index, isLabel: true))
              .frame(maxWidth: 150)
              .accessibilityLabel("近况标签")
              .accessibilityIdentifier("jinfang-status-label-\(index)")
            TextField("内容", text: statusBinding(index: index, isLabel: false))
              .accessibilityLabel("近况内容")
              .accessibilityIdentifier("jinfang-status-value-\(index)")
            Button {
              model.removeStatusRow(at: index)
              statusRowGeneration += 1
            } label: {
              Image(systemName: "minus.circle")
            }
            .accessibilityLabel("移除此近况行")
            .accessibilityIdentifier("jinfang-status-remove-\(index)")
          }
          .id("\(statusRowGeneration)-\(index)")
        }
      }
      .textFieldStyle(.roundedBorder)
      .padding(WorkbenchSpacing.card)
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
      )
      .accessibilityIdentifier("jinfang-status-editor")
    } else {
      Text("近况卡片结构无法读取；可在源文件中修正后继续逐行编辑。")
        .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
    }
  }

  private func statusBinding(index: Int, isLabel: Bool) -> Binding<String> {
    Binding {
      isLabel ? model.statusLabel(at: index) : model.statusValue(at: index)
    } set: { value in
      if isLabel {
        model.setStatusLabel(value, at: index)
      } else {
        model.setStatusValue(value, at: index)
      }
    }
  }

  private func years(in section: JinfangSitePagesEditorModel.Page) -> [JinfangSitePagesEditorModel
    .Page]
  {
    model.pages.filter { $0.kind == .year && owningSection(for: $0)?.id == section.id }
  }

  private var unsectionedYears: [JinfangSitePagesEditorModel.Page] {
    model.pages.filter { $0.kind == .year && owningSection(for: $0) == nil }
  }

  private func owningSection(for year: JinfangSitePagesEditorModel.Page)
    -> JinfangSitePagesEditorModel.Page?
  {
    model.pages.filter { page in
      guard page.kind == .section else { return false }
      let directory = (page.relativePath as NSString).deletingLastPathComponent + "/"
      return year.relativePath.hasPrefix(directory)
    }.max { $0.relativePath.count < $1.relativePath.count }
  }
}
