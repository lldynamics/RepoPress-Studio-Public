import Combine
import Foundation
import PublishingDomainContracts
import PublishingKnowledgeCore

struct WorkspaceSidebarCommandAction {
  let isPresented: Bool
  let canToggle: Bool
  let toggle: () -> Void

  var title: String {
    isPresented ? String(localized: "隐藏侧栏") : String(localized: "显示侧栏")
  }
}

@MainActor
final class WorkspaceSceneCommandRouter: @preconcurrency ObservableObject {
  weak var windowSession: WorkspaceWindowSession?

  struct RootUpdateKey: Equatable {
    let selectedSection: WorkspaceSection
    let isFocusModeActive: Bool
    let canToggleFocusMode: Bool
    let isSidebarPresented: Bool
    let isInspectorPresented: Bool
    let canToggleInspector: Bool
    var publishableArticleID: UUID? = nil
    var isPublishBusy = false
    /// Root actions capture the window's key state when they are built; a
    /// sheet closing must rebuild them, or they keep refusing to run.
    var isWindowKey = false
  }

  struct MarkdownPresentation: Equatable {
    let draftID: UUID
    let canRewriteSelection: Bool
    let canUseFindReplace: Bool
    var canSaveDocument: Bool = false
    var canExportDocument: Bool = false
    var canCopyForWeChatAndZhihu: Bool = false
    var isSplitPreviewPresented: Bool = false
  }

  struct RSSPresentation: Equatable {
    let canNavigatePrevious: Bool
    let canNavigateNext: Bool
    let canActOnArticle: Bool
  }

  let objectWillChange = ObservableObjectPublisher()
  /// Kept separate from this router's presentation publisher so typing only
  /// invalidates the small toolbar statistic observer.

  private(set) var publishCommandAction: PublishCommandAction?
  private(set) var localSitePreviewCommandAction: LocalSitePreviewCommandAction?
  private(set) var workspaceCommandPaletteAction: WorkspaceCommandPaletteAction?
  private(set) var workspaceFirstRunSetupCommandAction: WorkspaceFirstRunSetupCommandAction?
  private(set) var settingsWorkspaceCommandAction: SettingsWorkspaceCommandAction?
  private(set) var draftFullTextSearchAction: DraftFullTextSearchAction?
  private(set) var workspaceFocusModeCommandAction: WorkspaceFocusModeCommandAction?
  private(set) var workspaceSidebarCommandAction: WorkspaceSidebarCommandAction?
  private(set) var workspaceInspectorCommandAction: WorkspaceInspectorCommandAction?
  private(set) var showShortcutHelp: (() -> Void)?
  private(set) var showTaskCenter: (() -> Void)?

  private(set) var markdownEditorCommandActions: MarkdownEditorCommandActions?
  private(set) var writingDraftCommandActions: WritingDraftCommandActions?
  private(set) var knowledgeLibraryCommandActions: KnowledgeLibraryCommandActions?
  private(set) var rssReaderCommandActions: RSSReaderCommandActions?

  private var markdownOwner: UUID?
  private var writingOwner: UUID?
  private var knowledgeOwner: UUID?
  private var rssOwner: UUID?
  private var isChangeNotificationScheduled = false

  func updateRoot(
    publishCommandAction: PublishCommandAction,
    localSitePreviewCommandAction: LocalSitePreviewCommandAction,
    workspaceCommandPaletteAction: WorkspaceCommandPaletteAction,
    workspaceFirstRunSetupCommandAction: WorkspaceFirstRunSetupCommandAction,
    settingsWorkspaceCommandAction: SettingsWorkspaceCommandAction,
    draftFullTextSearchAction: DraftFullTextSearchAction,
    workspaceFocusModeCommandAction: WorkspaceFocusModeCommandAction,
    workspaceSidebarCommandAction: WorkspaceSidebarCommandAction? = nil,
    workspaceInspectorCommandAction: WorkspaceInspectorCommandAction,
    showShortcutHelp: (() -> Void)? = nil,
    showTaskCenter: (() -> Void)? = nil,
  ) {
    mutatePresentation {
      self.publishCommandAction = publishCommandAction
      self.localSitePreviewCommandAction = localSitePreviewCommandAction
      self.workspaceCommandPaletteAction = workspaceCommandPaletteAction
      self.workspaceFirstRunSetupCommandAction = workspaceFirstRunSetupCommandAction
      self.settingsWorkspaceCommandAction = settingsWorkspaceCommandAction
      self.draftFullTextSearchAction = draftFullTextSearchAction
      self.workspaceFocusModeCommandAction = workspaceFocusModeCommandAction
      self.workspaceSidebarCommandAction = workspaceSidebarCommandAction
      self.workspaceInspectorCommandAction = workspaceInspectorCommandAction
      self.showShortcutHelp = showShortcutHelp
      self.showTaskCenter = showTaskCenter
    }
  }

  func clearAll() {
    mutatePresentation {
      publishCommandAction = nil
      localSitePreviewCommandAction = nil
      workspaceCommandPaletteAction = nil
      workspaceFirstRunSetupCommandAction = nil
      settingsWorkspaceCommandAction = nil
      draftFullTextSearchAction = nil
      workspaceFocusModeCommandAction = nil
      workspaceSidebarCommandAction = nil
      workspaceInspectorCommandAction = nil
      showShortcutHelp = nil
      showTaskCenter = nil

      markdownOwner = nil
      writingOwner = nil
      knowledgeOwner = nil
      rssOwner = nil
      markdownEditorCommandActions = nil
      writingDraftCommandActions = nil
      knowledgeLibraryCommandActions = nil
      rssReaderCommandActions = nil
    }
  }

  func registerMarkdownEditor(_ actions: MarkdownEditorCommandActions, owner: UUID) {
    mutatePresentation {
      markdownOwner = owner
      markdownEditorCommandActions = actions
    }
  }

  func unregisterMarkdownEditor(owner: UUID) {
    guard markdownOwner == owner else { return }
    mutatePresentation {
      markdownOwner = nil
      markdownEditorCommandActions = nil
    }
  }

  func registerWritingDrafts(_ actions: WritingDraftCommandActions, owner: UUID) {
    mutatePresentation {
      writingOwner = owner
      writingDraftCommandActions = actions
    }
  }

  func unregisterWritingDrafts(owner: UUID) {
    guard writingOwner == owner else { return }
    mutatePresentation {
      writingOwner = nil
      writingDraftCommandActions = nil
    }
  }

  func registerKnowledgeLibrary(_ actions: KnowledgeLibraryCommandActions, owner: UUID) {
    mutatePresentation {
      knowledgeOwner = owner
      knowledgeLibraryCommandActions = actions
    }
  }

  func unregisterKnowledgeLibrary(owner: UUID) {
    guard knowledgeOwner == owner else { return }
    mutatePresentation {
      knowledgeOwner = nil
      knowledgeLibraryCommandActions = nil
    }
  }

  func registerRSSReader(_ actions: RSSReaderCommandActions?, owner: UUID) {
    mutatePresentation {
      rssOwner = owner
      rssReaderCommandActions = actions
    }
  }

  func unregisterRSSReader(owner: UUID) {
    guard rssOwner == owner else { return }
    mutatePresentation {
      rssOwner = nil
      rssReaderCommandActions = nil
    }
  }

  private func mutatePresentation(_ mutation: () -> Void) {
    let previous = presentationSnapshot
    mutation()
    guard presentationSnapshot != previous else { return }
    scheduleChangeNotification()
  }

  private var presentationSnapshot: PresentationSnapshot {
    PresentationSnapshot(
      hasRootActions: publishCommandAction != nil,
      publishableArticleID: publishCommandAction?.currentArticleID,
      canPublishCurrentArticle: publishCommandAction?.canPublishCurrentArticle == true,
      isPublishBusy: publishCommandAction?.isBusy == true,
      focusModeIsActive: workspaceFocusModeCommandAction?.isActive,
      focusModeCanToggle: workspaceFocusModeCommandAction?.canToggle,
      sidebarIsPresented: workspaceSidebarCommandAction?.isPresented,
      sidebarCanToggle: workspaceSidebarCommandAction?.canToggle,
      inspectorIsPresented: workspaceInspectorCommandAction?.isPresented,
      inspectorCanToggle: workspaceInspectorCommandAction?.canToggle,
      markdownOwner: markdownOwner,
      markdown: markdownEditorCommandActions.map {
        MarkdownPresentation(
          draftID: $0.draftID,
          canRewriteSelection: $0.canRewriteSelection,
          canUseFindReplace: $0.canUseFindReplace,
          canSaveDocument: $0.saveDocument != nil,
          canExportDocument: $0.exportDocument != nil,
          canCopyForWeChatAndZhihu: $0.copyForWeChatAndZhihu != nil,
          isSplitPreviewPresented: $0.isSplitPreviewPresented
        )
      },
      writingOwner: writingOwner,
      hasWritingDraftActions: writingDraftCommandActions != nil,
      hasShortcutHelp: showShortcutHelp != nil,
      hasTaskCenter: showTaskCenter != nil,
      knowledgeOwner: knowledgeOwner,
      hasKnowledgeLibraryActions: knowledgeLibraryCommandActions != nil,
      rssOwner: rssOwner,
      rss: rssReaderCommandActions.map {
        RSSPresentation(
          canNavigatePrevious: $0.canNavigatePrevious,
          canNavigateNext: $0.canNavigateNext,
          canActOnArticle: $0.canActOnArticle
        )
      }
    )
  }

  private func scheduleChangeNotification() {
    guard !isChangeNotificationScheduled else { return }
    isChangeNotificationScheduled = true
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.isChangeNotificationScheduled = false
      self.objectWillChange.send()
    }
  }

  private struct PresentationSnapshot: Equatable {
    let hasRootActions: Bool
    let publishableArticleID: UUID?
    let canPublishCurrentArticle: Bool
    let isPublishBusy: Bool
    let focusModeIsActive: Bool?
    let focusModeCanToggle: Bool?
    let sidebarIsPresented: Bool?
    let sidebarCanToggle: Bool?
    let inspectorIsPresented: Bool?
    let inspectorCanToggle: Bool?
    let markdownOwner: UUID?
    let markdown: MarkdownPresentation?
    let writingOwner: UUID?
    let hasWritingDraftActions: Bool
    let hasShortcutHelp: Bool
    let hasTaskCenter: Bool
    let knowledgeOwner: UUID?
    let hasKnowledgeLibraryActions: Bool
    let rssOwner: UUID?
    let rss: RSSPresentation?
  }
}

extension MarkdownEditorCommandActions {
  var sceneCommandPresentation: WorkspaceSceneCommandRouter.MarkdownPresentation {
    WorkspaceSceneCommandRouter.MarkdownPresentation(
      draftID: draftID,
      canRewriteSelection: canRewriteSelection,
      canUseFindReplace: canUseFindReplace,
      canSaveDocument: saveDocument != nil,
      canCopyForWeChatAndZhihu: copyForWeChatAndZhihu != nil
    )
  }
}

extension RSSReaderCommandActions {
  var sceneCommandPresentation: WorkspaceSceneCommandRouter.RSSPresentation {
    WorkspaceSceneCommandRouter.RSSPresentation(
      canNavigatePrevious: canNavigatePrevious,
      canNavigateNext: canNavigateNext,
      canActOnArticle: canActOnArticle
    )
  }
}
