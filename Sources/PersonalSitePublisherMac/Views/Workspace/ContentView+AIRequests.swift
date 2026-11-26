import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

enum WorkbenchSectionShortcutResolver {
  static func section(for identifier: String, rssEnabled: Bool) -> WorkspaceSection? {
    switch identifier {
    case "writing": return .writing
    case "library": return .library
    case "rss": return rssEnabled ? .rss : nil
    case "sync": return .sync
    case "images": return .images
    case "contentHealth", "content-health": return .contentHealth
    default: return nil
    }
  }
}

extension ContentView {
  func handleExtendedShortcut(_ request: WorkbenchShortcutRequest) {
    let rssEnabled = WorkspaceModuleVisibility.load(defaults: .standard).rssEnabled
    switch request {
    case .subscribeRSSFeed, .openRSSArticle:
      handleRSSShortcut(request)
    case .quickNote(let text, let title, let isPrivate):
      let resolvedTitle =
        title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        ?? text.components(separatedBy: .newlines)
        .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48)) }
        ?? String(localized: "快捷笔记")
      let tags = isPrivate ? ["private"] : []
      let note = KnowledgeNote(title: resolvedTitle, tags: tags, markdown: text)
      selectWorkspaceSection(.library)
      Task { @MainActor in
        if let saved = await store.knowledge.createNote(note) {
          store.knowledge.selectDocument(saved.id)
        }
      }
    case .search(let query):
      commandPaletteArticleRequest = DraftFullTextSearchRequest(query: query, scope: .allDrafts)
      commandPaletteDraftID = windowSession.selectedDraftID
      commandPaletteEditorCommands = sceneCommandRouter.markdownEditorCommandActions
      modalPresentation.present(.commandPalette)
    case .openNote(let noteID):
      selectWorkspaceSection(.library)
      store.knowledge.selectDocument(noteID)
    case .saveWeb(let url, let title):
      selectWorkspaceSection(.library)
      Task { @MainActor in
        do {
          _ = try await ExternalKnowledgeImportCoordinator.shared.importWebURL(
            url, preferredTitle: title)
        } catch {
          // Import coordinator records or surfaces user-visible import errors.
        }
      }
    case .openSection(let identifier):
      guard
        let target = WorkbenchSectionShortcutResolver.section(
          for: identifier, rssEnabled: rssEnabled)
      else { return }
      selectWorkspaceSection(target)
    default:
      break
    }
  }

  var aiChatWorkspaceCommandAction: AIChatWorkspaceCommandAction {
    AIChatWorkspaceCommandAction(
      isAvailable: canRequestInspectorInCurrentLayout,
      unavailableReason: canRequestInspectorInCurrentLayout
        ? nil
        : String(localized: "扩大窗口后可使用详情栏"),
      open: { draftID, quickPrompt in
        openAIAssistantWorkspace(for: draftID, quickPrompt: quickPrompt)
      },
      openGeneralPrompt: { prompt in
        openGeneralAssistantWorkspace(withPrompt: prompt)
      },
      openAfterSheetDismissal: { draftID, quickPrompt in
        deferredPaletteAIRequest.enqueue(draftID: draftID, quickPrompt: quickPrompt)
      },
      sheetDidDismiss: {
        deferredPaletteAIRequest.sheetDidDismiss()
        performDeferredPaletteAIRequestIfReady()
      }
    )
  }

  @discardableResult
  func openAIAssistantWorkspace(
    for draftID: UUID?,
    quickPrompt: AIPublishingQuickPrompt? = nil
  ) -> Bool {
    guard prepareInspectorForUserRequest()
    else { return false }
    guard activateCurrentWindowSharedContext() else { return false }
    if effectiveFocusMode {
      isFocusMode = false
    }
    windowSession.inspectorTab = .assistant
    store.setInspectorPresented(true)
    return store.ai.openChatWorkspace(
      for: draftID, quickPrompt: quickPrompt, ownerWindowID: windowSession.windowID)
  }

  @discardableResult
  func openGeneralAssistantWorkspace(withPrompt prompt: String) -> Bool {
    let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedPrompt.isEmpty else { return false }
    guard prepareInspectorForUserRequest(),
      activateCurrentWindowSharedContext()
    else { return false }
    if effectiveFocusMode {
      isFocusMode = false
    }
    guard let conversationID = store.ai.prepareGeneralChatWorkspace() else {
      return false
    }
    seedGeneralAIChatInspectorPrompt(trimmedPrompt, for: conversationID)
    windowSession.inspectorTab = .assistant
    store.setInspectorPresented(true)
    return true
  }

  func performDeferredPaletteAIRequestIfReady() {
    guard controlActiveState == .key, modalPresentation.presented == nil,
      let request = deferredPaletteAIRequest.consume(isKeyWindow: windowSession.isKeyWindow)
    else { return }
    if let draftID = request.draftID {
      guard store.drafts.contains(where: { $0.id == draftID }) else { return }
      focusWindowDraft(draftID, section: .writing)
    }
    _ = openAIAssistantWorkspace(for: request.draftID, quickPrompt: request.quickPrompt)
  }

}
