import PublishingKnowledgeCore
import SwiftUI

struct KnowledgeDocumentListRowSnapshot: Identifiable {
  var id: UUID { document.id }
  let document: KnowledgeDocument
  let subtitle: String
  let summaryPreview: String?
  let folderDisplayPath: String?
  let corpusRole: KnowledgeCorpusRole
  let visibleTags: [String]
}

struct KnowledgeSourceListPresentationSnapshot {
  let revision: UInt64
  let documentRows: [KnowledgeDocumentListRowSnapshot]
  let searchResults: [KnowledgeSearchResult]
  let searchGroups: [KnowledgeSearchDocumentGroup]

  @MainActor
  static func make(knowledge: KnowledgeStore) -> Self {
    let showsFolderBadge: Bool = {
      if case .folder = knowledge.folderScope { return false }
      if case .unfiled = knowledge.folderScope { return false }
      return true
    }()
    let documentRows = knowledge.visibleDocuments.map { document in
      let date =
        knowledge.documentSort.field == .updatedAt
        ? document.updatedAt
        : document.importedAt
      // A byte count describes the downloaded page container, which is not
      // useful when browsing web sources. The detail inspector shows readable
      // text statistics once the extracted body is available.
      let size =
        document.kind == .webpage
        ? nil
        : ByteCountFormatter.string(fromByteCount: document.sourceByteCount, countStyle: .file)
      let relativeDate = date.formatted(
        .relative(presentation: .named, unitsStyle: .abbreviated)
      )
      let subtitle: String
      if let size {
        subtitle =
          knowledge.documentSort.field == .fileSize
          ? "\(size) · \(document.kind.localizedDisplayName) · \(relativeDate)"
          : "\(document.kind.localizedDisplayName) · \(relativeDate) · \(size)"
      } else {
        subtitle = "\(document.kind.localizedDisplayName) · \(relativeDate)"
      }
      let trimmedSummary = document.summary
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
      let summaryPreview = trimmedSummary.isEmpty ? nil : trimmedSummary
      let folderPath = showsFolderBadge ? knowledge.folderDisplayPath(for: document.folderID) : nil
      return KnowledgeDocumentListRowSnapshot(
        document: document,
        subtitle: subtitle,
        summaryPreview: summaryPreview,
        folderDisplayPath: folderPath,
        corpusRole: knowledge.corpusRole(for: document),
        visibleTags: Array(document.tags.prefix(2))
      )
    }

    let searchResults = knowledge.visibleSearchResults
    var searchGroups: [KnowledgeSearchDocumentGroup] = []
    var indices: [UUID: Int] = [:]
    for result in searchResults {
      if let index = indices[result.document.id] {
        searchGroups[index].results.append(result)
      } else {
        indices[result.document.id] = searchGroups.count
        searchGroups.append(
          KnowledgeSearchDocumentGroup(document: result.document, results: [result])
        )
      }
    }
    return Self(
      revision: knowledge.listPresentationRevision,
      documentRows: documentRows,
      searchResults: searchResults,
      searchGroups: searchGroups
    )
  }
}

enum FolderEditorMode {
  case create(parentID: UUID?, moveDocumentIDsAfterCreate: Set<UUID>)
  case rename(UUID)
}

struct KnowledgeSearchDocumentGroup: Identifiable {
  var id: UUID { document.id }
  let document: KnowledgeDocument
  var results: [KnowledgeSearchResult]
}

struct KnowledgeQuickCapturePopover: View {
  enum Mode: String, CaseIterable, Identifiable {
    case excerpt
    case webpage
    var id: String { rawValue }
  }

  @ObservedObject var knowledge: KnowledgeStore
  let initialFolderID: UUID?
  let onOpenFileImport: (UUID?) -> Void
  let onDismiss: () -> Void

  @State private var mode: Mode = .excerpt
  @State private var targetFolderID: UUID?
  @State private var corpusRole: KnowledgeCorpusRole = .personal
  @State private var title = ""
  @State private var excerptBody = ""
  @State private var urlText = ""
  @State private var isSubmitting = false
  @State private var errorMessage: String?

  init(
    knowledge: KnowledgeStore,
    initialFolderID: UUID?,
    onOpenFileImport: @escaping (UUID?) -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.knowledge = knowledge
    self.initialFolderID = initialFolderID
    self.onOpenFileImport = onOpenFileImport
    self.onDismiss = onDismiss
    _targetFolderID = State(initialValue: initialFolderID)
    _corpusRole = State(
      initialValue: knowledge.effectiveDefaultCorpusRole(forFolderID: initialFolderID) ?? .personal
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      HStack {
        Label("速收资料", systemImage: "tray.and.arrow.down")
          .font(.workbenchHeadline)
        Spacer()
        Button("导入本地文件…") {
          onDismiss()
          onOpenFileImport(targetFolderID)
        }
        .buttonStyle(.link)
        .font(.workbenchMetadata)
      }

      Picker("速收方式", selection: $mode) {
        Text("摘录 / 速记").tag(Mode.excerpt)
        Text("网页链接").tag(Mode.webpage)
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      if mode == .excerpt {
        TextField("标题（可选）", text: $title)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel("速记标题")
        TextEditor(text: $excerptBody)
          .font(.workbenchBody)
          .frame(height: 110)
          .padding(WorkbenchSpacing.tight)
          .background(
            WorkbenchBackgroundStyle.control,
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          )
          .accessibilityLabel("速记或摘录内容")
      } else {
        TextField("https://example.com/article", text: $urlText)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel("要收藏的网页地址")
        Text("自动提取网页正文并保存到所选文件夹。")
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
      }

      HStack(spacing: WorkbenchSpacing.control) {
        Picker("文件夹", selection: $targetFolderID) {
          Text("未分类").tag(UUID?.none)
          ForEach(KnowledgeFolder.flattenedTree(from: knowledge.folders)) { entry in
            Text(String(repeating: "　", count: entry.depth) + entry.folder.name)
              .tag(Optional(entry.folder.id))
          }
        }
        .onChange(of: targetFolderID) { _, newFolderID in
          if let role = knowledge.effectiveDefaultCorpusRole(forFolderID: newFolderID) {
            corpusRole = role
          }
        }

        Picker("AI 角色", selection: $corpusRole) {
          ForEach(KnowledgeCorpusRole.allCases) { role in
            Text(role.localizedShortDisplayName).tag(role)
          }
        }
      }

      if let errorMessage {
        Text(errorMessage)
          .font(.workbenchSupporting)
          .foregroundStyle(WorkbenchTheme.risk)
      }

      HStack {
        Button("取消") { onDismiss() }
          .keyboardShortcut(.cancelAction)
        Spacer()
        Button(isSubmitting ? "正在保存…" : "保存到资料库") {
          submit()
        }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .disabled(isSubmitting || !canSubmit)
      }
    }
    .padding(WorkbenchSpacing.content)
    .frame(width: 400)
    .accessibilityIdentifier("knowledge-quick-capture-popover")
  }

  private var canSubmit: Bool {
    switch mode {
    case .excerpt:
      !excerptBody.trimmedForPublishing.isEmpty || !title.trimmedForPublishing.isEmpty
    case .webpage:
      parsedWebURL != nil
    }
  }

  private var parsedWebURL: URL? {
    let trimmed = urlText.trimmedForPublishing
    guard !trimmed.isEmpty,
      let url = URL(string: trimmed),
      let scheme = url.scheme?.lowercased(),
      scheme == "https" || scheme == "http",
      url.host?.isEmpty == false
    else { return nil }
    return url
  }

  private func submit() {
    errorMessage = nil
    isSubmitting = true
    Task { @MainActor in
      defer { isSubmitting = false }
      switch mode {
      case .excerpt:
        let noteTitle = title.trimmedForPublishing
        let noteBody = excerptBody.trimmedForPublishing
        let note = KnowledgeNote(
          title: noteTitle.isEmpty ? String(noteBody.prefix(40)) : noteTitle,
          markdown: noteBody
        )
        guard let saved = await knowledge.createNote(note) else {
          errorMessage = knowledge.lastError ?? String(localized: "保存速记失败。")
          return
        }
        if let targetFolderID {
          await knowledge.moveDocument(saved.id, to: targetFolderID)
        }
        await knowledge.setCorpusRole(corpusRole, documentID: saved.id)
        onDismiss()

      case .webpage:
        guard let url = parsedWebURL else {
          errorMessage = String(localized: "请输入有效的网页地址。")
          return
        }
        do {
          let preview = try await knowledge.makeWebImportPreview(url: url)
          let destination: KnowledgeImportDestination =
            targetFolderID.map(KnowledgeImportDestination.folder) ?? .unfiled
          let result = try await knowledge.commit(preview, destination: destination)
          if !result.documentIDs.isEmpty {
            await knowledge.setCorpusRole(corpusRole, documentIDs: Set(result.documentIDs))
          }
          onDismiss()
        } catch {
          errorMessage = error.localizedDescription
        }
      }
    }
  }
}
