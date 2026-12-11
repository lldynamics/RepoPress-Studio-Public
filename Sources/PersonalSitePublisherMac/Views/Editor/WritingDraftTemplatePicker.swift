import AppKit
import PublishingWorkbenchCore
import SwiftUI

/// Chooses a complete article body before inserting a draft. Creation is
/// performed only from the explicit Create action, so dismissing the sheet is
/// a safe no-op.
struct WritingDraftTemplatePicker: View {
  let store: WorkbenchStore
  let onCreate: (MarkdownSnippet, Bool, String) -> Bool
  @Environment(\.dismiss) private var dismiss
  @State private var destination: DraftListContentScope = .currentSite
  @State private var selectedTemplateID: String?
  @State private var templateSearchText = ""
  @State private var articleTitle = ""
  @State private var didCopyTemplate = false
  @State private var creationError: String?
  @State private var initialProfileID: UUID
  @State private var initialSiteName: String

  init(store: WorkbenchStore, onCreate: @escaping (MarkdownSnippet, Bool, String) -> Bool) {
    self.store = store
    self.onCreate = onCreate
    _initialProfileID = State(initialValue: store.activeProfileID)
    _initialSiteName = State(initialValue: store.activeProfile.name)
  }

  private var templates: [MarkdownSnippet] {
    MarkdownSnippetLibraryService.availableSnippets(
      for: initialProfileID,
      customSnippets: store.customMarkdownSnippets
    )
    .filter { $0.kind == .articleTemplate }
  }

  private var filteredTemplates: [MarkdownSnippet] {
    let query = templateSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return templates }
    return templates.filter {
      $0.title.localizedCaseInsensitiveContains(query)
        || $0.detail.localizedCaseInsensitiveContains(query)
    }
  }

  private var selectedTemplate: MarkdownSnippet? {
    templates.first { $0.id == selectedTemplateID }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("从模板新建文章")
        .font(.workbenchTitle2.weight(.semibold))

      Picker("草稿归属", selection: $destination) {
        Text("当前站点：\(initialSiteName)").tag(DraftListContentScope.currentSite)
        Text("仅本地草稿").tag(DraftListContentScope.general)
      }
      .pickerStyle(.segmented)

      TextField("文章标题（可稍后修改）", text: $articleTitle)
        .textFieldStyle(.roundedBorder)
        .onSubmit(submitCreate)
        .accessibilityLabel("新文章标题")
        .accessibilityIdentifier("writing-template-title")

      if templates.count > 2 {
        HStack(spacing: WorkbenchSpacing.icon) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(.workbenchSecondary)
            .accessibilityHidden(true)
          TextField("搜索模板名称或说明", text: $templateSearchText)
            .textFieldStyle(.plain)
            .accessibilityLabel("搜索模板名称或说明")
            .accessibilityIdentifier("writing-template-search")
          if !templateSearchText.isEmpty {
            Button {
              templateSearchText = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.workbenchSecondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("清空搜索词")
          }
        }
        .padding(.horizontal, WorkbenchSpacing.control)
        .padding(.vertical, WorkbenchSpacing.icon)
        .background(
          WorkbenchBackgroundStyle.control,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )
      }

      if filteredTemplates.isEmpty {
        EmptyStateView(
          title: "没有匹配的模板",
          systemImage: "doc.badge.gearshape",
          density: .compactPane
        )
        .frame(maxWidth: .infinity, minHeight: 140)
      } else {
        List(filteredTemplates, selection: $selectedTemplateID) { template in
          VStack(alignment: .leading, spacing: 4) {
            Label(template.title, systemImage: template.systemImage)
              .font(.workbenchHeadline)
            Text(template.detail)
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
          .padding(.vertical, WorkbenchSpacing.tight)
          .tag(Optional(template.id))
        }
        .listStyle(.inset)
        .accessibilityIdentifier("writing-template-picker-list")
      }

      if let selectedTemplate {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          HStack {
            Text("模板正文预览")
              .font(.workbenchMetadata.weight(.semibold))
              .foregroundStyle(.workbenchSecondary)
            Spacer()
            Button {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(selectedTemplate.markdown, forType: .string)
              didCopyTemplate = true
            } label: {
              if didCopyTemplate {
                Label("已复制", systemImage: "checkmark")
                  .foregroundStyle(WorkbenchTheme.success)
              } else {
                Label("复制模板正文", systemImage: "doc.on.doc")
              }
            }
            .buttonStyle(.borderless)
            .font(.workbenchMetadata)
            .accessibilityIdentifier("writing-template-copy-preview")
          }
          ScrollView {
            Text(selectedTemplate.markdown)
              .font(.workbenchMetadata.monospaced())
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(WorkbenchSpacing.control)
          }
          .frame(height: 110)
          .background(
            WorkbenchBackgroundStyle.control,
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          )
          .accessibilityLabel("模板正文预览")
        }
      }
      if let creationError {
        Text(creationError).font(.workbenchMetadata).foregroundStyle(WorkbenchTheme.warning)
      }

      HStack {
        Spacer()
        Button("取消", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button("新建", action: submitCreate)
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
          .disabled(selectedTemplate == nil)
          .accessibilityIdentifier("writing-template-create")
      }
    }
    .padding(WorkbenchSpacing.page)
    .frame(minWidth: 500, minHeight: 460)
    .onExitCommand { dismiss() }
    .onAppear {
      selectedTemplateID = templates.first?.id
    }
    .onChange(of: selectedTemplateID) { _, _ in
      didCopyTemplate = false
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("writing-template-picker")
  }

  private func submitCreate() {
    guard let selectedTemplate else { return }
    guard store.activeProfileID == initialProfileID else {
      creationError = String(localized: "站点已切换，请重新打开模板选择。")
      return
    }
    if onCreate(selectedTemplate, destination == .general, articleTitle) {
      dismiss()
    } else {
      creationError = String(localized: "模板无法创建文章，请检查模板正文后重试。")
    }
  }
}
