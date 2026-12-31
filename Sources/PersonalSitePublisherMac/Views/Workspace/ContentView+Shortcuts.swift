import Foundation
import PublishingDomainContracts
import PublishingKnowledgeCore
import SwiftUI

enum ShortcutPendingConfirmation {
  case newArticle
  case quickNote(text: String, title: String?, isPrivate: Bool)
  case saveWeb(url: URL, title: String?)

  var message: String {
    switch self {
    case .newArticle: return String(localized: "新建文章")
    case .quickNote(let text, let title, let isPrivate):
      let visibility = isPrivate ? String(localized: "私密") : String(localized: "非私密")
      let heading = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
      let preview = text.prefix(320)
      let excerpt = String(preview) + (preview.endIndex == text.endIndex ? "" : "…")
      return [visibility, heading.map { String($0.prefix(64)) }, excerpt]
        .compactMap { $0 }.joined(separator: "\n")
    case .saveWeb(let url, _): return url.absoluteString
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

  struct Ticket: Identifiable {
    let id = UUID()
    let request: ShortcutPendingConfirmation
  }

  @Published private(set) var ticket: Ticket?
  @Published var pendingAlert: ShortcutPendingAlert?
  private var waiting: [Ticket] = []
  private var isDismissing = false

  func requestConfirmation(_ request: ShortcutPendingConfirmation) {
    guard waiting.count + (ticket == nil ? 0 : 1) < 8 else {
      presentAlert(
        title: String(localized: "快捷指令等待确认"),
        message: String(localized: "待确认的请求已满。处理当前请求后，请重新运行这条快捷指令。"))
      return
    }
    let next = Ticket(request: request)
    if ticket == nil && !isDismissing {
      ticket = next
    } else {
      waiting.append(next)
    }
  }

  @discardableResult
  func finish(_ id: UUID) -> ShortcutPendingConfirmation? {
    guard let current = ticket, current.id == id else { return nil }
    isDismissing = true
    ticket = nil
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.isDismissing = false
      if !self.waiting.isEmpty { self.ticket = self.waiting.removeFirst() }
    }
    return current.request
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
    let ticket = promptCenter.ticket
    content
      .confirmationDialog(
        confirmationTitle,
        isPresented: Binding(
          get: { ticket != nil },
          set: { presented in
            guard !presented, let ticket else { return }
            // The dialog may write its binding before dispatching a button action.
            Task { @MainActor in promptCenter.finish(ticket.id) }
          }
        ),
        titleVisibility: .visible
      ) {
        if let ticket {
          Button(String(localized: "继续")) {
            if let request = promptCenter.finish(ticket.id) { onConfirm(request) }
          }
          Button(String(localized: "取消"), role: .cancel) {
            promptCenter.finish(ticket.id)
          }
        }
      } message: {
        Text(verbatim: ticket?.request.message ?? "")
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
    switch promptCenter.ticket?.request {
    case .newArticle: return String(localized: "新建文章")
    case .quickNote: return String(localized: "快捷笔记")
    case .saveWeb: return String(localized: "保存到 RepoPress")
    case nil: return ""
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
