import Foundation
import PublishingCoreSupport
import PublishingPreviewCore
import PublishingWorkbenchCore
import SwiftUI

/// One editing session belongs to the repository captured when its window opens.
/// Dirty buffers stay alive while the sheet is open and are never replaced by a refresh.
@MainActor
final class JinfangSitePagesEditorModel: ObservableObject {
  typealias Page = JinfangSitePage

  struct StatusRow: Equatable {
    let label: String
    let value: String
  }

  struct Document {
    var page: JinfangSitePage
    var original: String
    var source: String
    var externalChange = false

    var isDirty: Bool { Data(source.utf8) != Data(original.utf8) }
  }

  let repositoryRoot: URL
  let configuration: SitePageServiceConfiguration
  @Published private(set) var pages: [JinfangSitePage] = []
  @Published private(set) var documents: [String: Document] = [:]
  @Published private(set) var selection: String?
  @Published var errorMessage: String?
  @Published private(set) var notice: String?
  private let service: JinfangSitePageService
  private var watcher: LocalSitePreviewFileWatcher?
  private var watcherSession: UUID?

  init(
    repositoryRoot: URL,
    configuration: SitePageServiceConfiguration = .jinfangDefault
  ) {
    self.repositoryRoot = repositoryRoot.standardizedFileURL
    self.configuration = configuration
    self.service = JinfangSitePageService(configuration: configuration)
  }

  var selectedDocument: Document? { selection.flatMap { documents[$0] } }
  var hasUnsavedChanges: Bool { documents.values.contains(where: \.isDirty) }
  var dirtyCount: Int { documents.values.filter(\.isDirty).count }
  var statusRows: [StatusRow]? {
    guard let source = selectedDocument?.source else { return nil }
    do {
      let rows = try JinfangStatusCard.rows(in: source)
      return rows.map { StatusRow(label: $0.label, value: $0.value) }
    } catch {
      return nil
    }
  }

  private let terminationRegistrationID = UUID()

  func start() {
    WorkspaceTerminationCoordinator.shared.registerSecondaryEditor(
      id: terminationRegistrationID,
      hasUnsavedChanges: { [weak self] in self?.hasUnsavedChanges ?? false },
      saveAllIfPossible: { [weak self] in self?.saveAll() ?? true }
    )
    guard watcher == nil else { return }
    let session = UUID()
    let reconcile: @Sendable () -> Void = { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.watcherSession == session else { return }
        self.refresh()
      }
    }
    let watcher = LocalSitePreviewFileWatcher(
      rootPath: repositoryRoot.appendingPathComponent(
        configuration.contentRoot, isDirectory: true
      ).path,
      onChange: reconcile
    )
    watcherSession = session
    self.watcher = watcher
    watcher.start(onReady: reconcile)
    refresh()
  }

  func stop() {
    WorkspaceTerminationCoordinator.shared.unregisterSecondaryEditor(id: terminationRegistrationID)
    watcherSession = nil
    watcher?.stop()
    watcher = nil
  }

  @discardableResult
  func refresh() -> Bool {
    do {
      var discovered = try service.discover(in: repositoryRoot)
      let discoveredIDs = Set(discovered.map(\.id))
      // A file removed externally still has a selectable, recoverable editing buffer.
      discovered += pages.filter {
        !discoveredIDs.contains($0.id) && documents[$0.id]?.isDirty == true
      }
      pages = discovered
      documents = documents.filter { discoveredIDs.contains($0.key) || $0.value.isDirty }
      for page in pages where documents[page.id] != nil {
        reconcile(page)
      }
      if let selection, pages.contains(where: { $0.id == selection }) {
        if documents[selection] == nil, let page = pages.first(where: { $0.id == selection }) {
          open(page)
        }
      } else if let first = pages.first {
        open(first)
      } else {
        selection = nil
      }
      return true
    } catch {
      errorMessage = error.localizedDescription
      return false
    }
  }

  func open(_ page: JinfangSitePage) {
    if documents[page.id] == nil {
      do {
        let source = try service.read(page, in: repositoryRoot)
        documents[page.id] = Document(page: page, original: source, source: source)
      } catch {
        errorMessage = error.localizedDescription
        return
      }
    }
    selection = page.id
    notice = nil
  }

  func updateSource(_ source: String) {
    guard let selection, var document = documents[selection] else { return }
    document.source = source
    documents[selection] = document
    notice = nil
  }

  func newPageRoute(filename: String) -> String? {
    do {
      return try service.newPageRoute(filename: filename)
    } catch {
      return nil
    }
  }

  @discardableResult
  func createPage(title: String, filename: String) -> Bool {
    do {
      let page = try service.create(title: title, filename: filename, in: repositoryRoot)
      guard refresh() else { return false }
      open(page)
      guard selection == page.id else { return false }
      errorMessage = nil
      notice = String(localized: "已创建草稿页面；可编辑源文件并保存预览。")
      return true
    } catch {
      errorMessage = error.localizedDescription
      return false
    }
  }

  func addStatusRow() {
    editStatusRows { $0.append(JinfangStatusRow(label: "", value: "")) }
  }

  func removeStatusRow(at index: Int) {
    editStatusRows { rows in
      guard rows.indices.contains(index) else { return }
      rows.remove(at: index)
    }
  }

  func statusLabel(at index: Int) -> String {
    guard let rows = statusRows, rows.indices.contains(index) else { return "" }
    return rows[index].label
  }

  func statusValue(at index: Int) -> String {
    guard let rows = statusRows, rows.indices.contains(index) else { return "" }
    return rows[index].value
  }

  func setStatusLabel(_ label: String, at index: Int) {
    editStatusRows { rows in
      guard rows.indices.contains(index) else { return }
      rows[index].label = label
    }
  }

  func setStatusValue(_ value: String, at index: Int) {
    editStatusRows { rows in
      guard rows.indices.contains(index) else { return }
      rows[index].value = value
    }
  }

  private func editStatusRows(_ update: (inout [JinfangStatusRow]) -> Void) {
    guard let document = selectedDocument else { return }
    do {
      var rows = try JinfangStatusCard.rows(in: document.source)
      update(&rows)
      updateSource(try JinfangStatusCard.replacingRows(in: document.source, with: rows))
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  @discardableResult
  func saveSelected() -> Bool {
    guard let selection else { return false }
    guard save(selection) else { return false }
    refresh()
    return true
  }

  func saveForPreview() -> JinfangSitePage? {
    guard let id = selection, save(id), refresh() else { return nil }
    guard let page = pages.first(where: { $0.id == id }) else {
      errorMessage = String(localized: "页面已保存，但目前不在可预览的站点页面列表中。")
      return nil
    }
    return page
  }

  @discardableResult
  func saveAll() -> Bool {
    for id in documents.keys.sorted() where documents[id]?.isDirty == true {
      guard save(id) else { return false }
    }
    refresh()
    return true
  }

  func reloadSelected() {
    guard let selection, let document = documents[selection] else { return }
    do {
      let source = try service.read(document.page, in: repositoryRoot)
      documents[selection] = Document(page: document.page, original: source, source: source)
      notice = String(localized: "已重新载入原文件。")
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  private func reconcile(_ page: JinfangSitePage) {
    guard var document = documents[page.id] else { return }
    do {
      // Validate the descriptor originally opened before accepting fresh metadata.
      let disk = try service.read(document.page, in: repositoryRoot)
      document.page = page
      if !document.isDirty || Data(disk.utf8) == Data(document.source.utf8) {
        document.original = disk
        document.source = disk
        document.externalChange = false
      } else {
        document.externalChange = Data(disk.utf8) != Data(document.original.utf8)
      }
      documents[page.id] = document
    } catch {
      if document.isDirty {
        document.externalChange = true
        documents[page.id] = document
      } else {
        documents.removeValue(forKey: page.id)
        if selection == page.id { selection = nil }
      }
      errorMessage = error.localizedDescription
    }
  }

  private func save(_ id: String) -> Bool {
    guard var document = documents[id] else { return false }
    do {
      // Even an unchanged preview checks the current file against the loaded original.
      try service.save(
        document.source, for: document.page, in: repositoryRoot, original: document.original)
      document.original = document.source
      document.externalChange = false
      documents[id] = document
      errorMessage = nil
      notice = String(localized: "已保存到原文件。")
      return true
    } catch {
      errorMessage = error.localizedDescription
      return false
    }
  }
}
