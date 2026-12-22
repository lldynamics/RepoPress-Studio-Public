import AppKit
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

struct PublishingConsoleCommands: Commands {
  @WorkspaceModuleVisibilityStorage private var moduleVisibility
  let store: WorkbenchStore
  var repositoryPicker: @MainActor () async -> URL? = RepositorySelectionPanel.chooseDirectory
  @ObservedObject private var presentation: WorkbenchCommandPresentationFeatureFacade
  @FocusedObject private var commandRouter: WorkspaceSceneCommandRouter?
  @FocusedValue(\.contentSaveCommandAction) private var contentSaveCommandAction
  @FocusedValue(\.aiChatWorkspaceCommandAction) private var aiChatWorkspaceCommandAction

  init(store: WorkbenchStore) {
    self.store = store
    _presentation = ObservedObject(wrappedValue: store.commandPresentation)
  }

  var body: some Commands {
    PublishingConsoleCreationCommands()

    // WindowGroup does not install the document scene's save-item group.
    // Anchor our explicit save action to the always-present new-item group.
    CommandGroup(after: .newItem) {
      Button(saveCommandTitle) {
        saveCurrentContent()
      }
      .keyboardShortcut("s")
      .disabled(!canSaveCurrentContent)
    }

    CommandGroup(replacing: .printItem) {
      Button(String(localized: "打印…")) {
        markdownEditorCommands?.printDocument()
      }
      .keyboardShortcut("p")
      .disabled(markdownEditorCommands == nil)
    }

    CommandGroup(after: .importExport) {
      Button(String(localized: "复制到公众号/知乎富文本")) {
        markdownEditorCommands?.copyForWeChatAndZhihu?()
      }
      .disabled(markdownEditorCommands?.copyForWeChatAndZhihu == nil)

      Menu(String(localized: "导出文章")) {
        Button(String(localized: "Markdown…")) {
          markdownEditorCommands?.exportDocument?(.markdown)
        }
        Button(String(localized: "HTML…")) {
          markdownEditorCommands?.exportDocument?(.html)
        }
        Button(String(localized: "PDF…")) {
          markdownEditorCommands?.exportDocument?(.pdf)
        }
        Divider()
        Button(String(localized: "分享…")) {
          markdownEditorCommands?.exportDocument?(.share)
        }
      }
      .disabled(markdownEditorCommands?.exportDocument == nil)

      Divider()

      if knowledgeLibraryCommands != nil {
        Button(String(localized: "导入资料…")) {
          commandRouter?.knowledgeLibraryCommandActions?.importSources()
        }
        .keyboardShortcut("i", modifiers: [.command, .shift])
      }

      Menu(String(localized: "站点仓库")) {
        Button(String(localized: "选择站点仓库…")) {
          chooseSiteRepository()
        }
        .keyboardShortcut("o", modifiers: [.command, .shift])

        Button(String(localized: "从站点仓库导入文章…")) {
          importArticlesFromSiteRepository()
        }

      }
    }

    CommandGroup(after: .pasteboard) {
      Menu(String(localized: "查找与搜索")) {
        findAndSearchCommands
      }
    }

    PublishingConsoleMarkdownCommands(
      installSoftwareGuides: { installSoftwareGuidesFromHelp() },
      exportRedactedDiagnostics: { exportRedactedDiagnostics() }
    )

    CommandGroup(replacing: .sidebar) {
      Button(
        commandRouter?.workspaceSidebarCommandAction?.title
          ?? String(localized: "显示侧栏")
      ) {
        commandRouter?.workspaceSidebarCommandAction?.toggle()
      }
      .keyboardShortcut("s", modifiers: [.command, .control])
      .disabled(
        commandRouter?.workspaceSidebarCommandAction?.canToggle != true
      )

      Divider()

      Button(
        workspaceFocusModeCommandAction?.isActive == true
          ? String(localized: "退出专注模式")
          : String(localized: "专注模式")
      ) {
        workspaceFocusModeCommandAction?.toggle()
      }
      .keyboardShortcut("f", modifiers: [.command, .shift])
      .disabled(workspaceFocusModeCommandAction?.canToggle != true)

      if let workspaceInspectorCommandAction {
        Button(workspaceInspectorCommandAction.title) {
          workspaceInspectorCommandAction.toggle()
        }
        .keyboardShortcut("i", modifiers: [.command, .option])
        .disabled(!workspaceInspectorCommandAction.canToggle)
      } else if supportsInspector {
        Button(
          presentation.isInspectorPresented
            ? String(localized: "隐藏详情栏")
            : String(localized: "显示详情栏")
        ) {
          store.setInspectorPresented(!presentation.isInspectorPresented)
        }
        .keyboardShortcut("i", modifiers: [.command, .option])
      }
    }

    CommandMenu(String(localized: "前往")) {
      Button(String(localized: "命令面板与快速打开")) {
        workspaceCommandPaletteAction?.open()
      }
      .keyboardShortcut("k", modifiers: [.command, .shift])
      .disabled(workspaceCommandPaletteAction == nil)

      Divider()

      ForEach(
        WorkspaceNavigationPresentation.commandMenuItems.filter {
          moduleVisibility.allows($0.section)
        }
      ) { item in
        Button(workspaceNavigationLocalizedKey(item.displayNameLocalizationKey)) {
          store.selectSection(item.section)
        }
        .keyboardShortcut(KeyEquivalent(item.keyboardShortcutKey), modifiers: [.command])
        .disabled(workspaceCommandPaletteAction == nil)
      }

      Button(workspaceNavigationLocalizedKey("workspace.maintenance")) {
        workspaceCommandPaletteAction?.openMaintenance()
      }
      .keyboardShortcut("7")
      .disabled(workspaceCommandPaletteAction == nil)

      Divider()

      Menu(String(localized: "文章导航")) {
        articleNavigationCommands
      }

      Button(String(localized: "任务中心…")) {
        commandRouter?.showTaskCenter?()
      }
      .keyboardShortcut("l", modifiers: [.command, .option])
      .disabled(commandRouter?.showTaskCenter == nil)
    }

    CommandMenu(String(localized: "发布")) {
      // The everyday single-article publish owns ⌥⌘P; the repository-wide
      // action stays menu-only so a slip of the modifier cannot widen scope.
      Button(String(localized: "发布这篇…")) {
        publishCommandAction?.publishCurrentArticle()
      }
      .keyboardShortcut("p", modifiers: [.command, .option])
      .disabled(publishCommandAction?.canPublishCurrentArticle != true)

      Button(String(localized: "发布全部仓库改动…")) {
        publishCommandAction?.publishAll()
      }
      .disabled(publishCommandAction?.canPublishAll != true)

      Button(String(localized: "运行发布检查")) {
        runPreflightForCommandDraft()
      }
      .keyboardShortcut("r", modifiers: [.command, .shift])

      Divider()

      Menu(String(localized: "本地预览")) {
        Button(
          markdownEditorCommands == nil
            ? String(localized: "打开本地预览")
            : String(localized: "在浏览器打开当前文章")
        ) {
          openLocalPreview()
        }
        .keyboardShortcut("p", modifiers: [.command, .shift])

        Button(String(localized: "停止本地预览")) {
          store.stopLocalSitePreview()
        }
        .disabled(!presentation.isLocalSitePreviewRunning)
      }

      Button(workspaceNavigationLocalizedKey("workspace.releaseHistory")) {
        workspaceCommandPaletteAction?.openReleaseHistory()
      }
      .keyboardShortcut("8")
      .disabled(workspaceCommandPaletteAction == nil)
    }

    CommandMenu(String(localized: "AI")) {
      Button(String(localized: "打开 AI 助手")) {
        guard let aiChatWorkspaceCommandAction, aiChatWorkspaceCommandAction.isAvailable else {
          return
        }
        aiChatWorkspaceCommandAction.open(nil, nil)
      }
      .keyboardShortcut("a", modifiers: [.command, .option])
      .disabled(aiChatWorkspaceCommandAction?.isAvailable != true)

      Divider()

      Button(String(localized: "改写选中文本")) {
        markdownEditorCommands?.rewriteSelection()
      }
      .keyboardShortcut("r", modifiers: [.command, .option])
      .disabled(markdownEditorCommands?.canRewriteSelection != true)

      Button(String(localized: "复制上下文 Prompt")) {
        markdownEditorCommands?.copyAIPrompt()
      }
      .disabled(markdownEditorCommands == nil)
    }

  }

  private var markdownEditorCommands: MarkdownEditorCommandActions? {
    commandRouter?.markdownEditorCommandActions
  }

  private var publishCommandAction: PublishCommandAction? {
    commandRouter?.publishCommandAction
  }

  private var localSitePreviewCommandAction: LocalSitePreviewCommandAction? {
    commandRouter?.localSitePreviewCommandAction
  }

  private var writingDraftCommands: WritingDraftCommandActions? {
    commandRouter?.writingDraftCommandActions
  }

  private var workspaceCommandPaletteAction: WorkspaceCommandPaletteAction? {
    commandRouter?.workspaceCommandPaletteAction
  }

  private var draftFullTextSearchAction: DraftFullTextSearchAction? {
    commandRouter?.draftFullTextSearchAction
  }

  private var knowledgeLibraryCommands: KnowledgeLibraryCommandActions? {
    moduleVisibility.libraryEnabled ? commandRouter?.knowledgeLibraryCommandActions : nil
  }

  private var workspaceFocusModeCommandAction: WorkspaceFocusModeCommandAction? {
    commandRouter?.workspaceFocusModeCommandAction
  }

  private var workspaceInspectorCommandAction: WorkspaceInspectorCommandAction? {
    commandRouter?.workspaceInspectorCommandAction
  }

  private var rssReaderCommands: RSSReaderCommandActions? {
    moduleVisibility.rssEnabled ? commandRouter?.rssReaderCommandActions : nil
  }

  private var saveCommandTitle: String {
    contentSaveCommandAction?.title ?? String(localized: "保存当前文章")
  }

  private var canSaveCurrentContent: Bool {
    contentSaveCommandAction?.isEnabled ?? (markdownEditorCommands?.saveDocument != nil)
  }

  @ViewBuilder
  private var findAndSearchCommands: some View {
    Button(searchCommandTitle) {
      if let rssReaderCommands {
        rssReaderCommands.focusSearch()
      } else if let knowledgeLibraryCommands {
        knowledgeLibraryCommands.focusSearch()
      } else if let markdownEditorCommands {
        markdownEditorCommands.showFindReplace()
      } else {
        writingDraftCommands?.focusSearch()
      }
    }
    .keyboardShortcut("f")
    .disabled(
      knowledgeLibraryCommands == nil
        && markdownEditorCommands == nil
        && writingDraftCommands == nil
        && rssReaderCommands == nil
    )

    Button(String(localized: "搜索文章")) {
      draftFullTextSearchAction?.open()
    }
    .keyboardShortcut("f", modifiers: [.command, .option])
    .disabled(draftFullTextSearchAction == nil)

    Button(String(localized: "搜索草稿列表")) {
      writingDraftCommands?.focusSearch()
    }
    .disabled(writingDraftCommands == nil)

    Divider()

    Button(String(localized: "查找下一个")) {
      markdownEditorCommands?.findNext()
    }
    .keyboardShortcut("g")
    .disabled(
      markdownEditorCommands?.canUseFindReplace != true
    )

    Button(String(localized: "查找上一个")) {
      markdownEditorCommands?.findPrevious()
    }
    .keyboardShortcut("g", modifiers: [.command, .shift])
    .disabled(
      markdownEditorCommands?.canUseFindReplace != true
    )

    Button(String(localized: "替换当前匹配")) {
      markdownEditorCommands?.replaceCurrentOrNext()
    }
    .disabled(markdownEditorCommands?.canUseFindReplace != true)

    Button(String(localized: "全部替换")) {
      markdownEditorCommands?.replaceAll()
    }
    .keyboardShortcut("e", modifiers: [.command, .option])
    .disabled(markdownEditorCommands?.canUseFindReplace != true)
  }

  @ViewBuilder
  private var articleNavigationCommands: some View {
    if let rssReaderCommands {
      Button(String(localized: "上一条 RSS 文章")) {
        commandRouter?.rssReaderCommandActions?.navigatePrevious()
      }
      .keyboardShortcut(.leftArrow, modifiers: [.command, .control])
      .disabled(!rssReaderCommands.canNavigatePrevious)

      Button(String(localized: "下一条 RSS 文章")) {
        commandRouter?.rssReaderCommandActions?.navigateNext()
      }
      .keyboardShortcut(.rightArrow, modifiers: [.command, .control])
      .disabled(!rssReaderCommands.canNavigateNext)

      Divider()

      Button(String(localized: "收藏/取消收藏 RSS 文章")) {
        commandRouter?.rssReaderCommandActions?.toggleStarred()
      }
      .keyboardShortcut("b", modifiers: [.command, .control])
      .disabled(!rssReaderCommands.canActOnArticle)

      Button(String(localized: "标记 RSS 文章已读/未读")) {
        commandRouter?.rssReaderCommandActions?.toggleRead()
      }
      .keyboardShortcut("u", modifiers: [.command, .control])
      .disabled(!rssReaderCommands.canActOnArticle)

      Button(String(localized: "打开 RSS 原文")) {
        commandRouter?.rssReaderCommandActions?.openOriginal()
      }
      .keyboardShortcut("o", modifiers: [.command, .control])
      .disabled(!rssReaderCommands.canActOnArticle)

      Button(String(localized: "高亮所选 RSS 文本")) {
        commandRouter?.rssReaderCommandActions?.createHighlight()
      }
      .keyboardShortcut("h", modifiers: [.command, .control])
      .disabled(!rssReaderCommands.canActOnArticle)

      Button(String(localized: "为 RSS 高亮添加批注")) {
        commandRouter?.rssReaderCommandActions?.addNote()
      }
      .keyboardShortcut("n", modifiers: [.command, .control])
      .disabled(!rssReaderCommands.canActOnArticle)

      Button(String(localized: "编辑 RSS 文章标签")) {
        commandRouter?.rssReaderCommandActions?.editTags()
      }
      .keyboardShortcut("t", modifiers: [.command, .control])
      .disabled(!rssReaderCommands.canActOnArticle)

      Divider()
    }

    MarkdownEditorVersionHistoryMenuCommand(
      writingDraftActions: writingDraftCommands,
      draftID: commandDraftID
    )

    Divider()

    Button(String(localized: "文章后退")) {
      navigateDraftHistoryBackward()
    }
    .keyboardShortcut("[", modifiers: [.command])
    .disabled(!presentation.canNavigateBackwardInDraftHistory)

    Button(String(localized: "文章前进")) {
      navigateDraftHistoryForward()
    }
    .keyboardShortcut("]", modifiers: [.command])
    .disabled(!presentation.canNavigateForwardInDraftHistory)

    if knowledgeLibraryCommands != nil || writingDraftCommands != nil {
      Divider()

      Button(
        knowledgeLibraryCommands == nil
          ? String(localized: "上一个草稿")
          : String(localized: "上一条资料")
      ) {
        if let knowledgeLibraryCommands {
          knowledgeLibraryCommands.selectPreviousDocument()
        } else {
          writingDraftCommands?.selectPreviousDraft()
        }
      }
      .keyboardShortcut(.upArrow, modifiers: [.command, .option])

      Button(
        knowledgeLibraryCommands == nil
          ? String(localized: "下一个草稿")
          : String(localized: "下一条资料")
      ) {
        if let knowledgeLibraryCommands {
          knowledgeLibraryCommands.selectNextDocument()
        } else {
          writingDraftCommands?.selectNextDraft()
        }
      }
      .keyboardShortcut(.downArrow, modifiers: [.command, .option])
    }
  }

  private var searchCommandTitle: String {
    if rssReaderCommands != nil { return String(localized: "搜索 RSS 文章") }
    if knowledgeLibraryCommands != nil { return String(localized: "搜索资料库") }
    return markdownEditorCommands == nil
      ? String(localized: "搜索草稿")
      : String(localized: "查找/替换当前文章")
  }

  private var commandDraftID: UUID? {
    return markdownEditorCommands?.draftID ?? presentation.selectedDraftID
  }

  private var supportsInspector: Bool {
    WorkspaceInspectorPresentation.supportsInspector(for: presentation.selectedSection)
  }

  private func saveCurrentContent() {
    if let contentSaveCommandAction {
      guard contentSaveCommandAction.isEnabled else { return }
      contentSaveCommandAction.save()
    } else {
      markdownEditorCommands?.saveDocument?()
    }
  }

  @discardableResult
  func chooseSiteRepository(in session: WorkspaceWindowSession? = nil) -> Task<Void, Never> {
    // The sheet can take key status before SwiftUI delivers the shared
    // section change. Record the destination on the presenting window first.
    if let window = session ?? commandRouter?.windowSession {
      window.selectSection(.sync, activateSharedSection: store.selectSection)
    } else {
      store.selectSection(.sync)
    }
    return Task {
      guard let url = await repositoryPicker() else { return }
      await store.repository.rememberRootAsync(url)
    }
  }

  private func importArticlesFromSiteRepository() {
    store.selectSection(.sync)
    Task {
      await store.importDraftsFromLocalRepositoryAsync()
    }
  }

  private func openLocalPreview() {
    if let markdownEditorCommands {
      markdownEditorCommands.openExternalBrowserPreview()
      return
    }
    if let localSitePreviewCommandAction {
      localSitePreviewCommandAction.open()
      return
    }
    store.selectSection(.sync)
    store.startLocalSitePreview()
  }

  private func installSoftwareGuidesFromHelp() {
    let addedCount = store.installSoftwareGuides()
    let message =
      addedCount == 0
      ? String(localized: "使用指南已经全部存在。")
      : String(localized: "已添加缺少的使用指南，工作台正在保存。")
    EditorAccessibilityAnnouncementCenter.announce(message, priority: .high)

    let alert = NSAlert()
    alert.alertStyle = .informational
    alert.messageText = message
    alert.addButton(withTitle: String(localized: "关闭"))
    Task { _ = await WindowSheetPresenter.response(to: alert) }
  }

  private func exportRedactedDiagnostics() {
    Task {
      guard let directoryURL = await WorkbenchDiagnosticsSelectionPanel.chooseExportDirectory()
      else { return }
      do {
        let archiveURL = try store.exportRedactedDiagnostics(
          to: directoryURL,
          appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String
            ?? "unknown",
          buildVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            ?? "unknown"
        )
        NSWorkspace.shared.activateFileViewerSelecting([archiveURL])
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "脱敏诊断包已导出")
        alert.informativeText = archiveURL.lastPathComponent
        alert.addButton(withTitle: String(localized: "关闭"))
        _ = await WindowSheetPresenter.response(to: alert)
      } catch {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "导出脱敏诊断包失败")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: String(localized: "关闭"))
        _ = await WindowSheetPresenter.response(to: alert)
      }
    }
  }

  private func navigateDraftHistoryBackward() {
    guard store.navigateBackwardInDraftHistory(), let draft = store.selectedDraft else { return }
    EditorAccessibilityAnnouncementCenter.announce(
      String(localized: "已返回文章：\(draft.title)"),
      priority: .high
    )
  }

  private func navigateDraftHistoryForward() {
    guard store.navigateForwardInDraftHistory(), let draft = store.selectedDraft else { return }
    EditorAccessibilityAnnouncementCenter.announce(
      String(localized: "已前进到文章：\(draft.title)"),
      priority: .high
    )
  }

  private func runPreflightForCommandDraft() {
    if let markdownEditorCommands {
      markdownEditorCommands.runPreflight()
      return
    }

    store.runPreflight()
    store.selectSection(.contentHealth)
  }
}
