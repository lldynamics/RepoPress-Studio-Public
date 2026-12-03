import Foundation
import PublishingDomainContracts
import PublishingKnowledgeCore
import SwiftUI

enum ShortcutPendingConfirmation: Identifiable {
  case newArticle
  case quickNote(text: String, title: String?, isPrivate: Bool)
  case saveWeb(url: URL, title: String?)

  var id: String {
    switch self {
    case .newArticle: return "new-article"
    case .quickNote(let text, let title, _): return "quick-note:\(title ?? ""):\(text.prefix(64))"
    case .saveWeb(let url, _): return "save-web:\(url.absoluteString)"
    }
  }
}

struct ShortcutPendingAlert: Identifiable {
  let id = UUID()
  let title: String
  let message: String
}

@MainActor
final class ShortcutExecutionPromptCenter: ObservableObject {
  static let shared = ShortcutExecutionPromptCenter()

  @Published var pendingConfirmation: ShortcutPendingConfirmation?
  @Published var pendingAlert: ShortcutPendingAlert?

  func requestConfirmation(_ request: ShortcutPendingConfirmation) {
    pendingConfirmation = request
  }

  func presentAlert(title: String, message: String) {
    pendingAlert = ShortcutPendingAlert(title: title, message: message)
  }
}

enum RSSShortcutRouting {
  @MainActor
  static func applySubscribeFeed(
    _ url: URL,
    rssEnabled: Bool,
    presentation: RSSReaderPresentationState,
    rssStore: RSSReaderStore,
    selectRSSSection: () -> Void
  ) {
    guard rssEnabled else { return }
    _ = rssStore
    selectRSSSection()
    presentation.subscriptionURLInput = url.absoluteString
    presentation.isAddSubscriptionPresented = true
  }

  @MainActor
  static func applyOpenRSS(
    articleID: String?,
    feedID: UUID?,
    rssEnabled: Bool,
    presentation: RSSReaderPresentationState,
    rssStore: RSSReaderStore,
    selectRSSSection: () -> Void
  ) {
    guard rssEnabled else { return }
    selectRSSSection()
    presentation.selectedScope = feedID.map { .feed($0) } ?? .all
    if let articleID {
      _ = presentation.openContentSearchResult(articleID, in: rssStore)
    } else {
      presentation.selectedArticleID = nil
    }
  }
}

extension ContentView {
  func handleRSSShortcut(_ request: WorkbenchShortcutRequest) {
    let rssEnabled = WorkspaceModuleVisibility.load(defaults: .standard).rssEnabled
    switch request {
    case .subscribeRSSFeed(let url):
      RSSShortcutRouting.applySubscribeFeed(
        url,
        rssEnabled: rssEnabled,
        presentation: rssPresentation,
        rssStore: rssStore,
        selectRSSSection: { selectWorkspaceSection(.rss) }
      )
    case .openRSSArticle(let articleID, let feedID):
      RSSShortcutRouting.applyOpenRSS(
        articleID: articleID,
        feedID: feedID,
        rssEnabled: rssEnabled,
        presentation: rssPresentation,
        rssStore: rssStore,
        selectRSSSection: { selectWorkspaceSection(.rss) }
      )
    default:
      break
    }
  }

  func handlePrimaryShortcut(_ request: WorkbenchShortcutRequest) {
    switch request {
    case .newArticle:
      ShortcutExecutionPromptCenter.shared.requestConfirmation(.newArticle)
    case .siteChecks:
      contentHealthFilter = .overview
      selectWorkspaceSection(.contentHealth)
    case .openArticle(let draftID):
      guard store.draft(for: draftID) != nil else { return }
      focusWindowDraft(draftID, section: .writing)
    case .publishCurrentArticle:
      guard publishCommandAction.canPublishCurrentArticle else {
        ShortcutExecutionPromptCenter.shared.presentAlert(
          title: String(localized: "请先选择要发布的文章"),
          message: String(localized: "在写作页选择文章后，再运行发布当前文章快捷指令。")
        )
        return
      }
      publishCommandAction.publishCurrentArticle()
    default:
      handleExtendedShortcut(request)
    }
  }

  func performConfirmedShortcutAction(_ confirmation: ShortcutPendingConfirmation) {
    switch confirmation {
    case .newArticle:
      store.createDraft()
      if let draftID = store.selectedDraftID { focusWindowDraft(draftID, section: .writing) }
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
    case .saveWeb(let url, let title):
      selectWorkspaceSection(.library)
      Task { @MainActor in
        do {
          _ = try await ExternalKnowledgeImportCoordinator.shared.importWebURL(
            url, preferredTitle: title)
        } catch {
          ShortcutExecutionPromptCenter.shared.presentAlert(
            title: String(localized: "无法保存共享内容"),
            message: error.localizedDescription
          )
        }
      }
    }
  }
}

struct ShortcutExecutionPromptModifier: ViewModifier {
  @ObservedObject private var promptCenter = ShortcutExecutionPromptCenter.shared
  let onConfirm: @MainActor (ShortcutPendingConfirmation) -> Void

  func body(content: Content) -> some View {
    content
      .confirmationDialog(
        confirmationTitle,
        isPresented: Binding(
          get: { promptCenter.pendingConfirmation != nil },
          set: { if !$0 { promptCenter.pendingConfirmation = nil } }
        ),
        titleVisibility: .visible
      ) {
        if let pending = promptCenter.pendingConfirmation {
          Button(String(localized: "继续")) {
            promptCenter.pendingConfirmation = nil
            onConfirm(pending)
          }
          Button(String(localized: "取消"), role: .cancel) {
            promptCenter.pendingConfirmation = nil
          }
        }
      } message: {
        Text(verbatim: confirmationMessage)
      }
      .alert(
        promptCenter.pendingAlert?.title ?? "",
        isPresented: Binding(
          get: { promptCenter.pendingAlert != nil },
          set: { if !$0 { promptCenter.pendingAlert = nil } }
        )
      ) {
        Button(String(localized: "完成"), role: .cancel) {
          promptCenter.pendingAlert = nil
        }
      } message: {
        Text(verbatim: promptCenter.pendingAlert?.message ?? "")
      }
  }

  private var confirmationTitle: String {
    switch promptCenter.pendingConfirmation {
    case .newArticle: return String(localized: "新建文章")
    case .quickNote: return String(localized: "快捷笔记")
    case .saveWeb: return String(localized: "保存到 RepoPress")
    case nil: return ""
    }
  }

  private var confirmationMessage: String {
    switch promptCenter.pendingConfirmation {
    case .newArticle:
      return String(localized: "新建文章")
    case .quickNote(let text, let title, _):
      return title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        ?? String(text.prefix(120))
    case .saveWeb(let url, _):
      return url.absoluteString
    case nil:
      return ""
    }
  }
}

extension ContentView {
  func rescanWorkspaceImages() {
    imageBrowserSession.refreshRequestID = UUID()
    Task { @MainActor in
      await store.refreshImageWorkbenchSiteSummaryInBackground(force: true)
    }
  }

  func selectWorkspaceSection(_ section: WorkspaceSection) {
    guard windowSession.selectedSection != section else { return }

    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      windowSession.selectSection(section) { selectedSection in
        guard store.selectedSection != selectedSection else { return }
        store.selectSection(selectedSection)
      }
    }
  }

  func selectWindowDraft(_ draftID: UUID?) {
    windowSession.selectDraft(draftID) { selectedDraftID in
      activateSharedContext(
        section: windowSession.selectedSection,
        draftID: selectedDraftID
      )
    }
  }

  func focusWindowDraft(_ draftID: UUID, section: WorkspaceSection) {
    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction) {
      windowSession.selectContext(
        section: section,
        draftID: draftID
      ) { selectedSection, selectedDraftID in
        activateSharedContext(
          section: selectedSection,
          draftID: selectedDraftID
        )
      }
    }
  }
}
