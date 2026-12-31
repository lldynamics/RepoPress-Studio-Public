import AppKit
import PublishingWorkbenchCore
import SwiftUI

struct MacMarkdownEditorToolbar: View {
  @Environment(\.writingTabAccessory) private var tabAccessory
  @Binding var isFocusModeActive: Bool
  @Environment(\.workspaceWritingFocus) private var windowFocus
  let store: WorkbenchStore
  let draftID: UUID
  @ObservedObject var commandTarget: MarkdownEditorCommandTarget
  @ObservedObject var liveEditingController: MacLiveEditingController
  let columnGeometry: MarkdownEditorColumnGeometry?
  let isSelectionAIActionRunning: Bool
  let actions: MarkdownEditorToolbarActions
  private let baseFormattingToolbar: MacMarkdownFormattingToolbar
  @AppStorage(MarkdownFormattingToolSelection.storageKey) private var formattingToolData = Data()
  @State private var isCustomizingFormatting = false

  private var formattingToolbar: MacMarkdownFormattingToolbar {
    var toolbar = baseFormattingToolbar
    toolbar.tools = MarkdownFormattingToolSelection(data: formattingToolData)
    return toolbar
  }
  @EnvironmentObject private var zenModeController: ZenModeController
  @Environment(\.workbenchAccentColor) private var editorAccentColor
  @Environment(\.openSettings) private var openSettings
  @Environment(\.settingsWorkspaceCommandAction) private var settingsWorkspaceCommandAction
  @AppStorage(MarkdownEditorComfortPreferences.bodyWidthKey)
  private var bodyWidth = MarkdownEditorComfortConfiguration.defaultBodyWidth
  @AppStorage(MarkdownEditorComfortPreferences.warmPaperBackgroundEnabledKey)
  private var usesWarmPaper = MarkdownEditorComfortConfiguration.defaultWarmPaperBackgroundEnabled
  @State private var selectedPublishAssets = AIPublishingAssetKind.defaultSelection
  @State var isPublishAssetPickerPresented = false
  @State private var isVersionHistoryPresented = false

  init(
    isFocusModeActive: Binding<Bool>,
    store: WorkbenchStore,
    draftID: UUID,
    commandTarget: MarkdownEditorCommandTarget,
    liveEditingController: MacLiveEditingController? = nil,
    columnGeometry: MarkdownEditorColumnGeometry? = nil,
    isSelectionAIActionRunning: Bool,
    actions: MarkdownEditorToolbarActions,
    formattingToolbar: MacMarkdownFormattingToolbar
  ) {
    _isFocusModeActive = isFocusModeActive
    self.store = store
    self.draftID = draftID
    self.commandTarget = commandTarget
    _liveEditingController = ObservedObject(
      wrappedValue: liveEditingController ?? MacLiveEditingController())
    self.columnGeometry = columnGeometry
    self.isSelectionAIActionRunning = isSelectionAIActionRunning
    self.actions = actions
    baseFormattingToolbar = formattingToolbar
  }

  @AppStorage("writing.compactFormatting") private var compactFormatting = false
  var body: some View {
    MarkdownEditorColumnLayout(preferredBodyWidth: CGFloat(bodyWidth), geometry: columnGeometry) {
      HStack(spacing: WorkbenchSpacing.tight) {
        editingTools
          .popover(isPresented: $isCustomizingFormatting) {
            MarkdownFormattingToolsPopover(data: $formattingToolData)
          }
        MarkdownEditorComfortControl()
        tabAccessory
      }
    }
    .padding(.vertical, WorkbenchSpacing.tight)
    .background(WorkbenchWritingSurface.color(usesWarmPaper: usesWarmPaper))
    .onAppear { liveEditingController.updateMarkerAccentColor(NSColor(editorAccentColor)) }
    .onChange(of: editorAccentColor) { _, color in
      liveEditingController.updateMarkerAccentColor(NSColor(color))
    }
    .popover(isPresented: $liveEditingController.isHistoryPresented) {
      MacLiveEditingHistoryView(
        rows: liveEditingController.historyRows,
        onUndo: liveEditingController.undoHistoryEntry,
        onUndoAuthor: liveEditingController.undoHistoryAuthor,
        onReveal: liveEditingController.revealHistoryEntry)
    }
    .sheet(isPresented: $liveEditingController.isSetupPresented) {
      MacLiveEditingSetupView(controller: liveEditingController)
    }
    .sheet(isPresented: $isVersionHistoryPresented) {
      DraftLifecycleCenterView(store: store, presentation: .articleHistory(draftID: draftID))
    }
    .focusedSceneValue(
      \.markdownEditorVersionHistoryCommandAction,
      versionHistoryCommandAction
    )
    .onChange(of: draftID) { _, _ in
      isVersionHistoryPresented = false
      isCustomizingFormatting = false
    }
    .popover(isPresented: $isPublishAssetPickerPresented) {
      MacMarkdownPublishAssetPickerPopover(
        selectedAssets: $selectedPublishAssets,
        isGenerationEnabled: aiConfigurationDestination == nil
          && actions.articleAIActionAvailability(.draftPublishAssetPack).isEnabled,
        onGenerate: {
          actions.onPerformConvergedArticleAIAction(
            .publishAssetPack(AIPublishingAssetPackConfiguration(assets: selectedPublishAssets))
          )
          isPublishAssetPickerPresented = false
        }
      )
    }

    .zenModeKeyboardNavigation(zenModeController)
  }

  private var editingTools: some View {
    ViewThatFits(in: .horizontal) {
      if !compactFormatting {
        editingToolsRow(formattingLayout: .compact, collapsesWritingTools: false)
          .fixedSize(horizontal: true, vertical: false)
        editingToolsRow(formattingLayout: .compact, collapsesWritingTools: true)
          .fixedSize(horizontal: true, vertical: false)
      }
      editingToolsRow(formattingLayout: .essential, collapsesWritingTools: true)
        .fixedSize(horizontal: true, vertical: false)
      editingToolsRow(formattingLayout: .scrollable, collapsesWritingTools: true)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("编辑器工具栏")
    .accessibilityIdentifier("markdown-editor-floating-toolbar")
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func editingToolsRow(
    formattingLayout: MarkdownFormattingToolbarLayout,
    collapsesWritingTools: Bool
  ) -> some View {
    HStack(spacing: WorkbenchSpacing.tight) {
      undoRedoTools
      Divider().frame(height: WorkbenchIconSize.prominent)
      if formattingLayout != .essential || !formattingToolbar.tools.pinned.isEmpty {
        formattingTools(layout: formattingLayout)
          .layoutPriority(1)
        Divider().frame(height: WorkbenchIconSize.prominent)
      }
      writingTools(isCollapsed: collapsesWritingTools, groupsInMenu: formattingLayout == .essential)
    }
  }

  private var undoRedoTools: some View {
    HStack(spacing: WorkbenchSpacing.tight) {
      Button {
        _ = commandTarget.undo(for: draftID)
      } label: {
        Image(systemName: "arrow.uturn.backward")
          .frame(width: 28, height: 28)
      }
      .help("撤销（⌘Z）")
      .accessibilityLabel("撤销")
      .accessibilityIdentifier("markdown-editor-undo")
      .disabled(!commandTarget.canUndo(for: draftID))

      Button {
        _ = commandTarget.redo(for: draftID)
      } label: {
        Image(systemName: "arrow.uturn.forward")
          .frame(width: 28, height: 28)
      }
      .help("重做（⇧⌘Z）")
      .accessibilityLabel("重做")
      .accessibilityIdentifier("markdown-editor-redo")
      .disabled(!commandTarget.canRedo(for: draftID))
    }
    .buttonStyle(MarkdownEditorCompactToolbarButtonStyle())
    .foregroundStyle(.workbenchSecondary)
    .fixedSize(horizontal: true, vertical: false)
  }

  private func versionHistoryButton(showsTitle: Bool) -> some View {
    Button {
      versionHistoryCommandAction.open()
    } label: {
      editorActionLabel("历史版本", systemName: "clock.arrow.circlepath", showsTitle: showsTitle)
    }
    .buttonStyle(MarkdownEditorToolbarButtonStyle(showsTitle: showsTitle))
    .help("查看当前文章的历史版本并比较差异（⌃⌥⌘H）")
    .accessibilityLabel("历史版本")
    .accessibilityIdentifier("markdown-version-history-button")
  }

  private var versionHistoryCommandAction: MarkdownEditorVersionHistoryCommandAction {
    MarkdownEditorVersionHistoryCommandAction(
      draftID: draftID,
      prepare: actions.onPrepareVersionHistory,
      present: { isVersionHistoryPresented = true }
    )
  }

  private var aiProviderConfig: AIProviderConfig {
    guard let draft = store.drafts.first(where: { $0.id == draftID }) else {
      return store.aiProviderConfig(for: store.activeProfile)
    }
    return store.aiProviderConfig(for: store.profile(for: draft))
  }

  var aiConfigurationDestination: SettingsDestination? {
    MarkdownEditorAIConfigurationPresentation.destination(
      for: aiProviderConfig,
      isAIEnabled: actions.isAIEnabled
    )
  }

  func openAIConfiguration(_ destination: SettingsDestination) {
    SettingsNavigation.present(
      destination: destination,
      workspaceAction: settingsWorkspaceCommandAction
    ) {
      openSettings()
    }
  }

  @ViewBuilder
  private func formattingTools(layout: MarkdownFormattingToolbarLayout) -> some View {
    switch layout {
    case .scrollable:
      formattingToolbar.withLayout(layout)
        .frame(maxWidth: .infinity, alignment: .leading)
    case .automatic, .compact, .essential:
      formattingToolbar.withLayout(layout)
    }
  }

  private func writingTools(isCollapsed: Bool, groupsInMenu: Bool) -> some View {
    HStack(spacing: WorkbenchSpacing.tight) {
      if isCollapsed {
        writingToolsMenu(groupsInMenu: groupsInMenu)
      } else {
        outlineButton(showsTitle: false)
        imageInfoButton(showsTitle: false)
        Divider().frame(height: WorkbenchIconSize.prominent)
        aiActionsMenuButton(showsTitle: false)
        if liveEditingController.isEnabled {
          liveEditingButton(showsTitle: false)
          liveEditingHistoryButton(showsTitle: false)
        }
        moreActionsMenuButton(showsTitle: false)
      }
      if isFocusModeActive && windowFocus == nil {
        Button {
          isFocusModeActive = false
        } label: {
          editorActionLabel(
            "退出专注",
            systemName: "arrow.down.right.and.arrow.up.left",
            showsTitle: true
          )
        }
        .buttonStyle(MarkdownEditorToolbarButtonStyle(showsTitle: true))
        .help(String(localized: "退出专注模式"))
        .accessibilityLabel(String(localized: "退出专注模式"))
        .accessibilityIdentifier("markdown-exit-focus-mode-button")
      }
    }
    .fixedSize(horizontal: true, vertical: false)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("写作工具栏")
    .accessibilityIdentifier("markdown-editor-toolbar")
  }

  private func writingToolsMenu(groupsInMenu: Bool) -> some View {
    Menu {
      if groupsInMenu {
        formattingToolbar.overflowMenus
        Divider()
      }
      outlineButton(showsTitle: true)
      imageInfoButton(showsTitle: true)
      Divider()
      aiActionsMenuButton(showsTitle: true)
      Divider()
      moreActions
    } label: {
      Label("更多操作", systemImage: "ellipsis.circle")
        .labelStyle(.iconOnly)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("更多操作")
        .font(.workbenchButtonLabel)
        .padding(.horizontal, WorkbenchSpacing.control)
        .frame(minHeight: 30)
        .fixedSize(horizontal: true, vertical: false)
        .modifier(MarkdownEditorToolbarSurface())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .help("查找、大纲、AI、专注模式、导出与快捷键")
    .accessibilityLabel("更多操作")
    .accessibilityIdentifier("markdown-writing-tools-menu")
  }

  @ViewBuilder
  private func imageInfoButton(showsTitle: Bool) -> some View {
    if let onShowImageInfo = actions.onShowImageInfo {
      Button(action: onShowImageInfo) {
        editorActionLabel("图片信息", systemName: "photo", showsTitle: showsTitle)
      }
      .buttonStyle(MarkdownEditorToolbarButtonStyle(showsTitle: showsTitle))
      .help("图片信息")
      .accessibilityLabel("图片信息")
      .accessibilityIdentifier("markdown-image-info-action")
    }
  }

  private func findReplaceButton(showsTitle: Bool) -> some View {
    Button {
      actions.onShowFindReplace()
    } label: {
      editorActionLabel("查找与替换", systemName: "magnifyingglass", showsTitle: showsTitle)
    }
    .buttonStyle(MarkdownEditorToolbarButtonStyle(showsTitle: showsTitle))
    .help(String(localized: "查找与替换（⌘F）"))
    .accessibilityLabel("查找与替换")
  }

  private func outlineButton(showsTitle: Bool) -> some View {
    Button {
      actions.onShowOutline()
    } label: {
      editorActionLabel("文章大纲", systemName: "list.bullet.indent", showsTitle: showsTitle)
    }
    .buttonStyle(MarkdownEditorToolbarButtonStyle(showsTitle: showsTitle))
    .keyboardShortcut("o", modifiers: [.command, .option])
    .help(String(localized: "文章大纲（⌥⌘O）"))
    .accessibilityLabel("文章大纲")
    .accessibilityIdentifier("markdown-outline-button")
  }

  private func shortcutHelpButton(showsTitle: Bool) -> some View {
    Button {
      actions.onShowShortcutHelp()
    } label: {
      editorActionLabel("快捷键说明", systemName: "keyboard", showsTitle: showsTitle)
    }
    .buttonStyle(MarkdownEditorToolbarButtonStyle(showsTitle: showsTitle))
    .help(String(localized: "快捷键说明（⌥⌘/）"))
    .accessibilityLabel("快捷键说明")
  }

  private func exportMenuButton(showsTitle: Bool) -> some View {
    Menu {
      exportActions
    } label: {
      editorActionLabel("导出文章", systemName: "square.and.arrow.up", showsTitle: showsTitle)
        .modifier(MarkdownEditorToolbarSurface())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .help(String(localized: "导出、打印或分享当前文章"))
    .accessibilityLabel("导出文章")
    .accessibilityIdentifier("markdown-document-export-menu")
  }

  private func moreActionsMenuButton(showsTitle: Bool) -> some View {
    Menu {
      moreActions
    } label: {
      editorActionLabel("更多…", systemName: "ellipsis.circle", showsTitle: showsTitle)
        .padding(.horizontal, showsTitle ? 8 : 6)
        .frame(minWidth: showsTitle ? nil : 30, minHeight: 30)
        .fixedSize(horizontal: showsTitle, vertical: false)
        .modifier(MarkdownEditorToolbarSurface())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .help(String(localized: "专注模式、历史版本、导出、打印、分享与快捷键说明"))
    .accessibilityLabel(String(localized: "更多操作"))
    .accessibilityIdentifier("markdown-editor-more-actions-menu")
  }

  @ViewBuilder
  private var moreActions: some View {
    findReplaceButton(showsTitle: true)
    splitPreviewButton(showsTitle: true)
    Button {
      isCustomizingFormatting = true
    } label: {
      Label("自定义写作工具", systemImage: "slider.horizontal.3")
    }
    .accessibilityIdentifier("markdown-customize-formatting-tools")
    MarkdownFocusModeToggles(isActive: $isFocusModeActive)
    liveEditingButton(showsTitle: true)
    liveEditingHistoryButton(showsTitle: true)
    Divider()
    versionHistoryButton(showsTitle: true)
    exportMenuButton(showsTitle: true)
    shortcutHelpButton(showsTitle: true)
  }

  @ViewBuilder
  private var exportActions: some View {
    Button {
      actions.onCopyForWeChatAndZhihu?()
    } label: {
      Label("复制到公众号/知乎富文本", systemImage: "doc.on.doc.fill")
    }

    Divider()

    exportButton("Markdown…", systemImage: "doc.plaintext", format: .markdown)
    exportButton("HTML…", systemImage: "chevron.left.forwardslash.chevron.right", format: .html)
    exportButton("PDF…", systemImage: "doc.richtext", format: .pdf)
    Divider()
    exportButton("打印…", systemImage: "printer", format: .print)
    exportButton("分享…", systemImage: "square.and.arrow.up", format: .share)
  }

}

extension MacMarkdownEditorToolbar {
  func aiActionsMenuButton(showsTitle: Bool) -> some View {
    Menu {
      aiActions
    } label: {
      editorActionLabel("AI 操作", systemName: "wand.and.sparkles", showsTitle: showsTitle)
        .padding(.horizontal, showsTitle ? 8 : 6)
        .frame(minWidth: showsTitle ? nil : 30, minHeight: 30)
        .fixedSize(horizontal: showsTitle, vertical: false)
        .modifier(MarkdownEditorToolbarSurface())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .help("AI 操作")
    .accessibilityLabel("AI 操作")
    .accessibilityValue(isSelectionAIActionRunning ? "AI 处理中" : "")
    .accessibilityIdentifier("markdown-editor-ai-actions-menu")

  }

  @ViewBuilder
  private var aiActions: some View {
    if let aiConfigurationDestination {
      Button {
        openAIConfiguration(aiConfigurationDestination)
      } label: {
        Label("去配置", systemImage: "gearshape")
      }
      .accessibilityIdentifier("markdown-ai-configure-action")
      Divider()
    }

    Section("选区") {
      convergedRewriteAction
      Menu {
        selectionAIActionButton(.translate, kind: .translateSelectionToChinese)
        selectionAIActionButton(.translate, kind: .translateSelectionToEnglish)
      } label: {
        Label(
          AIPublishingDefaultCapability.translate.localizedDisplayName,
          systemImage: AIPublishingDefaultCapability.translate.systemImage
        )
      }
      .disabled(!actions.isBodySelectionActive)
    }
    .disabled(aiConfigurationDestination != nil)

    Section("全文") {
      articleAIActionButton(.continueWriting, kind: .continueArticle)
      inlineAICompletionButton(showsTitle: true)
      convergedReviewAction
      articleAIActionButton(.citeKnowledge, kind: .draftReferencesSection)
    }
    .disabled(aiConfigurationDestination != nil)

    Section("发布") {
      Button {
        actions.onPerformArticleAIAction(.draftFrontMatterPack)
      } label: {
        Label("补全文章信息…", systemImage: "list.bullet.rectangle")
      }
      .disabled(!actions.articleAIActionAvailability(.draftFrontMatterPack).isEnabled)
      .accessibilityIdentifier("ai-article-info")
      articleAIActionButton(
        String(localized: "社交文案"), systemImage: "bubble.left.and.bubble.right",
        kind: .draftSocialShare
      )
      convergedPublishAssetPackAction
    }
    .disabled(aiConfigurationDestination != nil)

    Divider()

    Button {
      actions.onOpenAIContextInspector()
    } label: {
      Label(
        AIPublishingDefaultCapability.askAnything.localizedDisplayName,
        systemImage: AIPublishingDefaultCapability.askAnything.systemImage
      )
    }

    Divider()

    Button {
      actions.onOpenAITemplateLibrary()
    } label: {
      Label("搜索模板库…", systemImage: "magnifyingglass")
    }

    Button {
      actions.onPasteAIPromptToClipboard()
    } label: {
      Label("复制上下文 Prompt", systemImage: "doc.on.doc")
    }
  }

  private var convergedPublishAssetPackAction: some View {
    Button {
      isPublishAssetPickerPresented = true
    } label: {
      Label("发布资产包", systemImage: "shippingbox")
    }
    .help("勾选多个发布资产，一次生成完整发布包")
    .disabled(!actions.articleAIActionAvailability(.draftPublishAssetPack).isEnabled)
    .accessibilityIdentifier("ai-converged-publish-asset-pack")
  }

  private var convergedReviewAction: some View {
    Button {
      actions.onPerformConvergedArticleAIAction(
        .contentReview(AIPublishingReviewConfiguration())
      )
    } label: {
      Label("内容审查", systemImage: "checkmark.shield")
    }
    .disabled(!actions.articleAIActionAvailability(.publishingReadiness).isEnabled)
    .help("一次检查内容缺口、事实边界、隐私、链接、SEO、可读性和技术准确性")
    .accessibilityIdentifier("ai-converged-content-review")
  }

  private func articleAIActionButton(
    _ capability: AIPublishingDefaultCapability,
    kind: AIPublishingActionKind
  ) -> some View {
    articleAIActionButton(
      capability.localizedDisplayName,
      systemImage: capability.systemImage,
      kind: kind
    )
  }

  private func articleAIActionButton(
    _ title: String,
    systemImage: String,
    kind: AIPublishingActionKind
  ) -> some View {
    let availability = actions.articleAIActionAvailability(kind)
    return Button {
      actions.onPerformArticleAIAction(kind)
    } label: {
      Label(title, systemImage: systemImage)
    }
    .disabled(!availability.isEnabled)
    .help(availability.unavailableReason ?? kind.localizedDisplayName)
  }

}
