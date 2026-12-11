import PublishingCoreSupport
import PublishingKnowledgeCore
import SwiftUI

extension KnowledgeSourceListColumn {
  @ViewBuilder
  var documentList: some View {
    if !searchText.trimmedForPublishing.isEmpty {
      searchResultList
    } else if listPresentation.documentRows.isEmpty {
      emptyFolderState
        .padding(WorkbenchSpacing.card)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .contextMenu {
          blankListContextMenu
        }
    } else {
      VStack(spacing: 0) {
        if selectedDocumentIDs.count > 1 {
          batchActionBar
          Divider()
        }
        List(selection: $selectedDocumentIDs) {
          ForEach(listPresentation.documentRows) { row in
            documentRow(row)
          }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        .contextMenu {
          blankListContextMenu
        }
        .onChange(of: selectedDocumentIDs) { previous, current in
          handleListSelectionChange(previous: previous, current: current)
        }
        .onDeleteCommand(perform: requestSelectedDocumentDeletion)
        .accessibilityIdentifier("knowledge-document-list")
      }
    }
  }

  @ViewBuilder
  private var blankListContextMenu: some View {
    Button {
      beginQuickNoteInFolder(activeFolderID)
    } label: {
      Label(
        activeFolderID == nil ? "新建笔记" : "在此文件夹新建笔记",
        systemImage: "note.text.badge.plus"
      )
    }
    Button {
      beginImportingIntoFolder(activeFolderID)
    } label: {
      Label(
        activeFolderID == nil ? "导入资料…" : "导入资料到此文件夹…",
        systemImage: "square.and.arrow.down"
      )
    }
    Divider()
    Button {
      beginCreatingFolder(parentID: activeFolderID)
    } label: {
      Label(
        activeFolderID == nil ? "新建文件夹…" : "在此新建子文件夹…",
        systemImage: "folder.badge.plus"
      )
    }
  }

  private func documentRow(_ row: KnowledgeDocumentListRowSnapshot) -> some View {
    let document = row.document
    let isHovered = hoveredDocumentID == document.id
    let dragIDs = KnowledgeSourceListContextActionSelection.documentIDs(
      contextDocumentID: document.id,
      selectedDocumentIDs: selectedDocumentIDs,
      isDocumentListSelectionActive: true
    )
    return HStack(alignment: .top, spacing: 9) {
      if document.kind == .image {
        KnowledgeDocumentThumbnailView(knowledge: knowledge, document: document)
          .padding(.top, 2)
      } else {
        Image(systemName: document.kind.systemImage)
          .foregroundStyle(.workbenchSecondary)
          .frame(width: 16)
          .padding(.top, 2)
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(displayTitle(for: document))
          .font(.workbenchItemTitle)
          .workbenchTruncatedTitle(document.title, lineLimit: 2)
        if let summary = row.summaryPreview {
          Text(summary)
            .font(.workbenchSupporting)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        HStack(spacing: 6) {
          corpusRolePill(row.corpusRole)
          if let folderPath = row.folderDisplayPath {
            Label(folderPath, systemImage: "folder")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
          Text(row.subtitle)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .workbenchTruncatedIdentity(row.subtitle)
        }
        if !row.visibleTags.isEmpty {
          HStack(spacing: 4) {
            ForEach(row.visibleTags, id: \.self) { tag in
              Text(verbatim: "#\(tag)")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
                .lineLimit(1)
                .padding(.horizontal, WorkbenchSpacing.tight)
                .padding(.vertical, 1)
                .background(Color.primary.opacity(0.05), in: Capsule())
            }
          }
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(
        document.kind == .image
          ? "\(document.title)，图片，\(row.corpusRole.localizedDisplayName)，\(row.subtitle)"
          : "\(document.title)，\(row.corpusRole.localizedDisplayName)，\(row.subtitle)"
      )

      Spacer(minLength: 4)

      let showsMenu = isHovered || selectedDocumentIDs.contains(document.id)
      documentActionsMenu(document)
        .opacity(showsMenu ? 1 : 0)
        .allowsHitTesting(showsMenu)
        .accessibilityHidden(!showsMenu)
    }
    .padding(.vertical, WorkbenchSpacing.tight)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      isHovered ? Color.primary.opacity(0.05) : Color.clear,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
    .contentShape(Rectangle())
    .onHover { isHovered in
      if isHovered {
        hoveredDocumentID = document.id
      } else if hoveredDocumentID == document.id {
        hoveredDocumentID = nil
      }
    }
    .draggable(KnowledgeDocumentDragPayload.encode(dragIDs))
    .listRowInsets(KnowledgeSidebarMetrics.listRowInsets)
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
    .tag(document.id)
    .contextMenu {
      documentActionItems(document)
    }
  }

  private func corpusRolePill(_ role: KnowledgeCorpusRole) -> some View {
    HStack(spacing: 3) {
      Image(systemName: role.systemImage)
        .font(.system(size: WorkbenchIconSize.indicator, weight: .semibold))
      Text(role.localizedShortDisplayName)
        .font(.workbenchMetadata.weight(.medium))
        .lineLimit(1)
    }
    .foregroundStyle(role.badgeColor)
    .padding(.horizontal, WorkbenchSpacing.tight)
    .padding(.vertical, 1)
    .background(role.badgeColor.opacity(0.12), in: Capsule())
  }

  private func documentActionsMenu(_ document: KnowledgeDocument) -> some View {
    Menu {
      documentActionItems(document)
    } label: {
      Image(systemName: "ellipsis.circle")
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .help("资料操作")
    .accessibilityLabel("\(document.title)的资料操作")
  }

  @ViewBuilder
  private func documentActionItems(
    _ document: KnowledgeDocument,
    usesDocumentListSelection: Bool = true
  ) -> some View {
    let targetIDs = KnowledgeSourceListContextActionSelection.documentIDs(
      contextDocumentID: document.id,
      selectedDocumentIDs: selectedDocumentIDs,
      isDocumentListSelectionActive: usesDocumentListSelection
    )
    let isBatch = targetIDs.count > 1
    let currentRole = knowledge.corpusRole(for: document)

    if !isBatch {
      Button {
        openWindow(id: "content-popout", value: PopOutWindowTarget.reference(document.id))
      } label: {
        Label("弹出为独立窗口", systemImage: "arrow.up.forward.app")
      }
      if document.kind == .note {
        Button {
          beginEditingNote(document)
        } label: {
          Label("编辑笔记…", systemImage: "square.and.pencil")
        }
        Button {
          convertNoteToDraft(document)
        } label: {
          Label("转为文章草稿", systemImage: "doc.badge.plus")
        }
      }
      Button {
        metadataEditorDocument = document
      } label: {
        Label("编辑元数据…", systemImage: "info.circle")
      }
      Divider()
    }

    documentFolderMenu(document, usesDocumentListSelection: usesDocumentListSelection)
    Button {
      beginAddingTags(to: targetIDs)
    } label: {
      Label(isBatch ? "批量添加标签（\(targetIDs.count) 条）…" : "添加标签…", systemImage: "tag")
    }

    Menu(isBatch ? "设置 AI 语料角色（\(targetIDs.count) 条）" : "AI 语料角色") {
      ForEach(KnowledgeCorpusRole.allCases) { role in
        Button {
          Task { await knowledge.setCorpusRole(role, documentIDs: targetIDs) }
        } label: {
          Label(
            role.localizedDisplayName,
            systemImage: (!isBatch && currentRole == role) ? "checkmark" : role.systemImage
          )
        }
      }
      Divider()
      Button(
        document.allowsLocalSemanticIndex
          ? String(localized: "关闭本地语义索引")
          : String(localized: "建立本地语义索引")
      ) {
        Task {
          await knowledge.setAllowsLocalSemanticIndex(
            !document.allowsLocalSemanticIndex,
            documentIDs: targetIDs
          )
        }
      }
    }

    if !isBatch {
      Divider()
      Menu("写入当前文章") {
        if document.kind == .image {
          Button {
            Task { @MainActor in
              _ = await KnowledgeArticleInsertionService.insertImage(
                document: document,
                selectedResult: nil,
                knowledge: knowledge,
                into: store
              )
            }
          } label: {
            Label("插入图片到当前文章", systemImage: "photo.badge.plus")
          }
        } else {
          Button {
            insertDocumentIntoArticle(document, mode: .fullText)
          } label: {
            Label("插入正文到当前文章", systemImage: "text.insert")
          }
          Button {
            insertDocumentIntoArticle(document, mode: .blockquote)
          } label: {
            Label("插入引用块", systemImage: "quote.opening")
          }
          Button {
            insertDocumentIntoArticle(document, mode: .footnote)
          } label: {
            Label("插入脚注参考", systemImage: "text.badge.star")
          }
        }
      }
      Button {
        copyDocumentCitation(document)
      } label: {
        Label("复制 Markdown 引用", systemImage: "doc.on.doc")
      }
    }

    Divider()
    Button(
      isBatch ? "将 \(targetIDs.count) 条资料移到回收站…" : "移到回收站…",
      role: .destructive
    ) {
      if isBatch {
        selectedDocumentIDs = targetIDs
        isBatchRecycleConfirmationPresented = true
      } else {
        requestDocumentDeletion(document)
      }
    }
    .disabled(knowledge.isBusy)
  }

  private enum ContextArticleInsertMode {
    case fullText
    case blockquote
    case footnote
  }

  private func insertDocumentIntoArticle(
    _ document: KnowledgeDocument,
    mode: ContextArticleInsertMode
  ) {
    Task { @MainActor in
      let text: String
      if knowledge.selectedDocumentID == document.id,
        !knowledge.selectedDocumentText.trimmedForPublishing.isEmpty
      {
        text = knowledge.selectedDocumentText
      } else {
        do {
          let snapshot = try await knowledge.referenceDocumentSnapshot(documentID: document.id)
          text = snapshot?.normalizedText ?? document.summary
        } catch {
          text = document.summary
        }
      }
      switch mode {
      case .fullText:
        _ = KnowledgeArticleInsertionService.insertCurrentArticle(
          document: document,
          text: text,
          into: store
        )
      case .blockquote:
        _ = KnowledgeArticleInsertionService.insertCitation(
          document: document,
          selectedResult: nil,
          fallbackText: text,
          style: .blockquote,
          into: store
        )
      case .footnote:
        _ = KnowledgeArticleInsertionService.insertCitation(
          document: document,
          selectedResult: nil,
          fallbackText: text,
          style: .footnote,
          into: store
        )
      }
    }
  }

  private func copyDocumentCitation(_ document: KnowledgeDocument) {
    Task { @MainActor in
      let excerpt: String
      if !document.summary.trimmedForPublishing.isEmpty {
        excerpt = document.summary.trimmedForPublishing
      } else if knowledge.selectedDocumentID == document.id,
        !knowledge.selectedDocumentText.trimmedForPublishing.isEmpty
      {
        excerpt = String(knowledge.selectedDocumentText.trimmedForPublishing.prefix(400))
      } else {
        do {
          let snapshot = try await knowledge.referenceDocumentSnapshot(documentID: document.id)
          excerpt = String(
            (snapshot?.normalizedText ?? document.title).trimmedForPublishing.prefix(400))
        } catch {
          excerpt = document.title
        }
      }
      let source: String =
        if let sourceURL = document.sourceURL, !sourceURL.isFileURL {
          "[\(document.title)](\(sourceURL.absoluteString))"
        } else {
          document.title
        }
      let markdown = "> \(excerpt)\n>\n> — \(source)"
      _ = ClipboardWriter.copy(
        markdown,
        successMessage: String(format: String(localized: "已复制“%@”的 Markdown 引用。"), document.title)
      ) { message in
        EditorAccessibilityAnnouncementCenter.announce(message, priority: .low)
      }
    }
  }

  private func convertNoteToDraft(_ document: KnowledgeDocument) {
    Task { @MainActor in
      do {
        let snapshot = try await knowledge.referenceDocumentSnapshot(documentID: document.id)
        let body = snapshot?.normalizedText ?? ""
        let draft = store.createDraftWithContent(
          title: document.title,
          summary: document.summary,
          bodyMarkdown: body,
          tags: document.tags,
          asGeneralDraft: true,
          selectCreatedDraft: true
        )
        _ = store.focusDraft(draft.id, section: .writing)
        store.setPublishActionMessage(
          String(format: String(localized: "已将笔记“%@”转为文章草稿。"), document.title),
          status: .success
        )
      } catch {
        store.setPublishActionMessage(
          String(format: String(localized: "转为文章草稿失败：%@"), error.localizedDescription),
          status: .warning
        )
      }
    }
  }

  private func displayTitle(for document: KnowledgeDocument) -> String {
    document.kind == .note && document.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? "未命名笔记"
      : document.title
  }

  private func requestSelectedDocumentDeletion() {
    guard !selectedDocumentIDs.isEmpty else { return }
    if selectedDocumentIDs.count > 1 {
      isBatchRecycleConfirmationPresented = true
    } else if let documentID = selectedDocumentIDs.first,
      let document = knowledge.documents.first(where: { $0.id == documentID })
    {
      requestDocumentDeletion(document)
    }
  }

  @ViewBuilder
  private var searchResultList: some View {
    if knowledge.isSearching {
      VStack(spacing: 10) {
        ProgressView()
          .controlSize(.small)
        Text("正在执行全文与本地语义检索…")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .padding(.top, WorkbenchSpacing.spacious + WorkbenchSpacing.tight)
      .accessibilityElement(children: .combine)
      .accessibilityLabel("正在搜索资料全文和本地语义索引")
    } else if listPresentation.searchResults.isEmpty {
      EmptyStateView(
        title: "没有匹配资料",
        message: "尝试更短的关键词或换一种说法。",
        systemImage: "magnifyingglass",
        density: .inline,
        actionTitle: "清除搜索",
        actionSystemImage: "xmark.circle",
        action: {
          searchText = ""
          knowledge.updateSearchText("")
        }
      )
      .padding(WorkbenchSpacing.card)
      .frame(maxHeight: .infinity, alignment: .top)
    } else {
      List(selection: searchResultSelection) {
        ForEach(listPresentation.searchGroups) { group in
          Section {
            ForEach(group.results) { result in
              KnowledgeSearchResultRow(
                result: result,
                query: knowledge.searchText,
                showsDocumentTitle: false
              )
              .listRowInsets(KnowledgeSidebarMetrics.listRowInsets)
              .listRowSeparator(.hidden)
              .tag(result.id)
              .contextMenu {
                documentActionItems(result.document, usesDocumentListSelection: false)
              }
            }
          } header: {
            HStack(spacing: 6) {
              Image(systemName: group.document.kind.systemImage)
                .accessibilityHidden(true)
              Text(group.document.title)
                .lineLimit(1)
              Spacer(minLength: 2)
              Text("\(group.results.count) 个片段")
                .font(.workbenchMetadata.monospacedDigit())
                .foregroundStyle(.workbenchSecondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(group.document.title)，\(group.results.count) 个命中片段")
          }
        }
      }
      .listStyle(.sidebar)
      .scrollContentBackground(.hidden)
      .background(Color.clear)
      .accessibilityLabel("资料搜索命中片段")
      .accessibilityValue(
        String(localized: "共 \(listPresentation.searchResults.count) 个片段")
      )
      .accessibilityIdentifier("knowledge-search-result-list")
    }
  }

  private var searchResultSelection: Binding<UUID?> {
    Binding(
      get: { knowledge.selectedSearchResult?.id },
      set: { resultID in
        guard let resultID else {
          if knowledge.clearSearchResultSelection() {
            EditorAccessibilityAnnouncementCenter.announce(
              "已取消搜索命中的高亮，继续显示当前资料。",
              priority: .low
            )
          }
          return
        }
        guard let result = knowledge.searchResult(id: resultID) else { return }
        knowledge.selectSearchResult(result)
        let location =
          result.chunk.locator?.nilIfEmpty
          ?? result.chunk.headingPath?.nilIfEmpty
          ?? "正文段落"
        EditorAccessibilityAnnouncementCenter.announce(
          "已选择\(result.document.title)的\(location)，将跳转并高亮命中段落。",
          priority: .low
        )
      }
    )
  }

  var documentDeletionConfirmationTitle: String {
    guard let documentPendingDeletion else { return String(localized: "移到回收站？") }
    return String(
      format: String(localized: "将“%@”移到回收站？"),
      documentPendingDeletion.title
    )
  }

  private func requestDocumentDeletion(_ document: KnowledgeDocument) {
    documentPendingDeletion = document
    isDocumentDeleteConfirmationPresented = true
  }

  func confirmDocumentDeletion() {
    guard let document = documentPendingDeletion else { return }
    documentPendingDeletion = nil
    Task {
      if await knowledge.moveToRecycleBin([document.id]) {
        EditorAccessibilityAnnouncementCenter.announce(
          "已将资料移到回收站：\(document.title)。",
          priority: .medium
        )
      }
    }
  }
}
