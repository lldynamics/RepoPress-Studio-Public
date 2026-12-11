import AppKit
import Foundation
import PublishingCoreSupport
import PublishingKnowledgeCore
import SwiftUI

struct KnowledgeLibraryDetailView: View {
  @ObservedObject var knowledge: KnowledgeStore
  @Binding var inspectorPresentation: KnowledgeLibraryInspectorPresentationState
  var onConvertNoteToDraft: ((KnowledgeDocument, String) -> Void)? = nil
  @State private var isImportPresented = false
  @State private var documentPendingDeletion: KnowledgeDocument?
  @State private var isDeleteConfirmationPresented = false
  @State private var contentPresentation: KnowledgeContentPresentation = .cleaned
  @State private var readerBlocks: [KnowledgeDocumentBlock] = []
  @State private var isParsingReaderBlocks = false
  @State private var selectedImageURL: URL?
  @State private var isMetadataExpanded = false
  @State private var isFindBarPresented = false
  @State private var findQuery = ""
  @State private var findMatchIndex = 0
  @AppStorage(ReaderTypographyConfiguration.fontSizeKey)
  private var readingFontSize = ReaderTypographyConfiguration.defaultFontSize
  @AppStorage(ReaderTypographyConfiguration.lineSpacingKey)
  private var readingLineSpacing = ReaderTypographyConfiguration.defaultLineSpacing
  @AppStorage(ReaderTypographyConfiguration.paragraphSpacingKey)
  private var readingParagraphSpacing = ReaderTypographyConfiguration.defaultParagraphSpacing
  @AppStorage(ReaderTypographyConfiguration.fontFamilyKey)
  var readingFontFamilyRawValue = ReaderTypographyConfiguration.defaultFontFamily.rawValue
  @AppStorage(ReaderTypographyConfiguration.textAlignmentKey)
  var readingTextAlignmentRawValue = ReaderTypographyConfiguration.defaultTextAlignment
    .rawValue
  @AppStorage(ReaderTypographyConfiguration.codeHighlightThemeKey)
  var readingCodeHighlightThemeRawValue = ReaderTypographyConfiguration
    .defaultCodeHighlightTheme.rawValue

  var body: some View {
    Group {
      if let document = knowledge.selectedDocument {
        documentDetail(document)
      } else {
        KnowledgeLibraryLandingEmptyView(
          knowledge: knowledge,
          onPresentImport: { isImportPresented = true }
        )
      }
    }
    .sheet(isPresented: $isImportPresented) {
      KnowledgeImportAssistantView(
        knowledge: knowledge,
        importDestination: detailImportDestination
      )
    }
    .confirmationDialog(
      deletionConfirmationTitle,
      isPresented: $isDeleteConfirmationPresented,
      titleVisibility: .visible
    ) {
      Button("移到回收站", role: .destructive) {
        confirmDocumentDeletion()
      }
      Button("取消", role: .cancel) {
        documentPendingDeletion = nil
      }
    } message: {
      Text("资料会移到回收站并停止参与搜索与 AI 检索；之后可以恢复。")
    }
    .onChange(of: knowledge.selectedDocumentID) { _, _ in
      contentPresentation = .cleaned
      isMetadataExpanded = false
      isFindBarPresented = false
      findQuery = ""
      findMatchIndex = 0
    }
    .onChange(of: findQuery) { _, _ in
      findMatchIndex = 0
    }
    .onChange(of: knowledge.selectedSearchResult?.id) { _, resultID in
      if resultID != nil {
        contentPresentation = .cleaned
      }
    }
    .task(id: readerBlockRequest) {
      await rebuildReaderBlocks(for: readerBlockRequest)
    }
    .task(id: knowledge.selectedDocument?.currentRevisionID) {
      selectedImageURL = nil
      guard let document = knowledge.selectedDocument, document.kind == .image else { return }
      let revisionID = document.currentRevisionID
      let imageURL = await knowledge.originalFileURL(documentID: document.id)
      guard !Task.isCancelled,
        knowledge.selectedDocument?.id == document.id,
        knowledge.selectedDocument?.currentRevisionID == revisionID
      else { return }
      selectedImageURL = imageURL
    }
  }

  private func documentDetail(_ document: KnowledgeDocument) -> some View {
    VStack(spacing: 0) {
      header(document)
      Divider()
      if isFindBarPresented, document.kind != .image {
        KnowledgeDocumentInPageFindBar(
          query: $findQuery,
          matchCount: inPageMatchingBlockIDs.count,
          currentMatchIndex: clampedFindMatchIndex,
          onPrevious: { stepInPageMatch(offset: -1) },
          onNext: { stepInPageMatch(offset: 1) },
          onClose: {
            isFindBarPresented = false
            findQuery = ""
            findMatchIndex = 0
          }
        )
        Divider()
      }

      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            metadata(document)
            if showsContentPresentationControl {
              contentPresentationControl
            }
            Divider()
            if let activeSearchHit {
              searchLocationBanner(activeSearchHit)
            }
            if document.kind == .image {
              KnowledgeImageDocumentView(
                imageURL: selectedImageURL,
                title: document.title,
                sourceName: document.sourceName,
                ocrText: knowledge.selectedDocumentCapturedText
                  ?? knowledge.selectedDocumentText,
                highlightedAnchor: activeSearchResult?.chunk.visualAnchor
              )
            } else {
              KnowledgeDocumentReader(
                blocks: readerBlocks,
                isLoading: isDisplayedContentLoading || isParsingReaderBlocks,
                errorMessage: displayedContentError,
                highlightedBlockID: effectiveHighlightedBlockID,
                highlightTerms: effectiveHighlightTerms,
                fontSize: readingFontSize,
                lineSpacing: readingLineSpacing,
                paragraphSpacing: readingParagraphSpacing,
                fontFamily: selectedReadingFontFamily,
                textAlignment: selectedReadingTextAlignment,
                codeHighlightTheme: selectedReadingCodeHighlightTheme,
                retry: { knowledge.selectDocument(document.id) },
                onAnnotateBlock: { beginAnnotatingBlock($0, document: document) },
                onCopyBlockCitation: { copyBlockCitation($0, document: document) }
              )
            }
            if document.kind != .image,
              displayedContentText.count > 100_000,
              activeSearchResult == nil
            {
              KnowledgeLongDocumentProtectionBanner(
                contentLimitMessage: contentLimitMessage,
                sourceURL: document.sourceURL
              )
            }
          }
          .padding(WorkbenchSpacing.spacious)
          .frame(maxWidth: 900, alignment: .leading)
          .frame(maxWidth: .infinity, alignment: .center)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("knowledge-library-reader")
        .task(id: effectiveHighlightedBlockID) {
          guard let blockID = effectiveHighlightedBlockID else { return }
          await Task.yield()
          proxy.scrollTo(blockID, anchor: .center)
        }
      }
    }
    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("knowledge-library-detail")
  }

  private func header(_ document: KnowledgeDocument) -> some View {
    HStack(spacing: 12) {
      Image(systemName: document.kind.systemImage)
        .font(.workbenchTitle3)
        .foregroundStyle(.workbenchSecondary)
      VStack(alignment: .leading, spacing: 2) {
        Text(document.title)
          .font(.workbenchTitle3.weight(.semibold))
          .workbenchTruncatedTitle(document.title)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(document.title)
          .accessibilityIdentifier("knowledge-library-detail-title")
        Text("仅保存在本机 · \(document.kind.localizedDisplayName)")
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
      }
      .layoutPriority(1)
      Spacer(minLength: WorkbenchSpacing.control)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: WorkbenchSpacing.control) { headerActions(document, compact: false) }
        HStack(spacing: WorkbenchSpacing.tight) { headerActions(document, compact: true) }
      }
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.card)
  }

  @ViewBuilder
  private func headerActions(_ document: KnowledgeDocument, compact: Bool) -> some View {
    if document.kind == .note {
      Button {
        Task {
          if let note = await knowledge.note(documentID: document.id) {
            inspectorPresentation.noteEditor = note
          }
        }
      } label: {
        Label(String(localized: "编辑笔记"), systemImage: "square.and.pencil")
          .workbenchAdaptiveLabelStyle(iconOnly: compact)
      }
      .workbenchProminentActionStyle()
      .fixedSize()
      .help(String(localized: "编辑这篇本地笔记"))
      .accessibilityIdentifier("knowledge-library-edit-note")
    }
    if document.kind != .image {
      Button {
        isFindBarPresented.toggle()
        if !isFindBarPresented { findQuery = "" }
      } label: {
        Image(systemName: "magnifyingglass")
      }
      .help(String(localized: "在当前资料中查找"))
      .accessibilityLabel("在当前资料中查找")
      .accessibilityIdentifier("knowledge-library-find-toggle")
      ReaderTypographyMenu(
        fontSize: $readingFontSize, lineSpacing: $readingLineSpacing,
        paragraphSpacing: $readingParagraphSpacing, fontFamily: selectedReadingFontFamilyBinding,
        textAlignment: selectedReadingTextAlignmentBinding,
        codeHighlightTheme: selectedReadingCodeHighlightThemeBinding, readingTheme: nil,
        accessibilityIdentifier: "knowledge-reader-typography"
      )
      .labelStyle(.iconOnly)
    }
    KnowledgeDetailQuickSourceButtons(document: document)
    Button {
      Task { await knowledge.setPinned(!knowledge.isPinned(document.id), documentID: document.id) }
    } label: {
      Label(
        knowledge.isPinned(document.id) ? String(localized: "取消固定") : String(localized: "固定到 AI"),
        systemImage: knowledge.isPinned(document.id) ? "pin.slash" : "pin"
      )
      .workbenchAdaptiveLabelStyle(iconOnly: compact)
    }
    .fixedSize()
    .help(knowledge.isPinned(document.id) ? String(localized: "取消固定") : String(localized: "固定到 AI"))
    .accessibilityIdentifier("knowledge-library-pin-toggle")

    Menu {
      if document.kind == .note {
        Button {
          Task {
            if let note = await knowledge.note(documentID: document.id) {
              inspectorPresentation.noteEditor = note
            }
          }
        } label: {
          Label("编辑笔记…", systemImage: "square.and.pencil")
        }
        if let onConvertNoteToDraft {
          Button {
            onConvertNoteToDraft(document, knowledge.selectedDocumentText)
          } label: {
            Label("转为文章草稿", systemImage: "doc.badge.plus")
          }
        }
        Divider()
      }
      Button {
        inspectorPresentation.editMetadata(for: document)
      } label: {
        Label("编辑元数据…", systemImage: "pencil")
      }
      Button {
        beginAddingAnnotation(to: document)
      } label: {
        Label("添加资料笔记…", systemImage: "note.text.badge.plus")
      }
      if activeSearchResult != nil {
        Button {
          beginAnnotatingSearchResult(document: document)
        } label: {
          Label("标注当前命中…", systemImage: "highlighter")
        }
      }
      Button {
        inspectorPresentation.openSourceHistory(for: document.id)
      } label: {
        Label("来源更新与版本…", systemImage: "clock.arrow.circlepath")
      }
      Divider()
      Toggle(
        String(localized: "建立本地语义索引"),
        isOn: Binding(
          get: { document.allowsLocalSemanticIndex },
          set: { v in
            Task { await knowledge.setAllowsLocalSemanticIndex(v, documentID: document.id) }
          }
        )
      )
      Toggle(
        document.kind == .image
          ? String(localized: "允许发送识别文字给远程 AI") : String(localized: "允许发送给远程 AI"),
        isOn: Binding(
          get: { document.allowsRemoteAIUse },
          set: { v in Task { await knowledge.setAllowsRemoteAIUse(v, documentID: document.id) } }
        )
      )
      documentFolderMenu(document)
      Divider()
      Button(role: .destructive) {
        requestDocumentDeletion(document)
      } label: {
        Label(String(localized: "移到回收站"), systemImage: "trash")
      }
    } label: {
      Label(String(localized: "资料操作"), systemImage: "ellipsis.circle")
        .workbenchAdaptiveLabelStyle(iconOnly: compact)
    }
    .fixedSize()
    .disabled(knowledge.isBusy)
    .help(String(localized: "资料操作"))
    .accessibilityIdentifier("knowledge-library-actions-menu")

    Button {
      isImportPresented = true
    } label: {
      Label(String(localized: "导入"), systemImage: "plus")
        .workbenchAdaptiveLabelStyle(iconOnly: compact)
    }
    .fixedSize()
    .help(String(localized: "导入"))
    .accessibilityIdentifier("knowledge-library-import-button")
  }

  private var deletionConfirmationTitle: String {
    guard let documentPendingDeletion else { return String(localized: "移到回收站？") }
    return String(
      format: String(localized: "将“%@”移到回收站？"),
      documentPendingDeletion.title
    )
  }

  private func requestDocumentDeletion(_ document: KnowledgeDocument) {
    documentPendingDeletion = document
    isDeleteConfirmationPresented = true
  }

  private func confirmDocumentDeletion() {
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

  private func beginAddingAnnotation(to document: KnowledgeDocument) {
    inspectorPresentation.addAnnotation(to: document)
  }

  private func beginAnnotatingSearchResult(document: KnowledgeDocument) {
    inspectorPresentation.annotateSearchResult(activeSearchResult, in: document)
  }

  private func beginAnnotatingBlock(
    _ block: KnowledgeDocumentBlock,
    document: KnowledgeDocument
  ) {
    inspectorPresentation.annotationDraft = KnowledgeAnnotation(
      documentID: document.id,
      revisionID: document.currentRevisionID,
      locator: blockLocator(block),
      highlightedText: String(block.text.prefix(4_000)),
      note: ""
    )
  }

  private func metadata(_ document: KnowledgeDocument) -> some View {
    KnowledgeLibraryMetadataSummaryView(
      document: document,
      folderName: knowledge.folderDisplayPath(for: document.folderID),
      readingStats: readingStatsLabel(for: document),
      isExpanded: $isMetadataExpanded,
      onSelectTag: { tag in
        knowledge.setFolderScope(.smartCollection(.tag(tag)))
      }
    )
  }

  private func documentFolderMenu(_ document: KnowledgeDocument) -> some View {
    Menu("移动到文件夹") {
      Button {
        Task { await knowledge.moveDocument(document.id, to: nil) }
      } label: {
        Label("未分类", systemImage: document.folderID == nil ? "checkmark" : "tray")
      }
      let entries = KnowledgeFolder.flattenedTree(from: knowledge.folders)
      if !entries.isEmpty {
        Divider()
        ForEach(entries) { entry in
          Button {
            Task { await knowledge.moveDocument(document.id, to: entry.folder.id) }
          } label: {
            Label(
              String(repeating: "　", count: entry.depth) + entry.folder.name,
              systemImage: document.folderID == entry.folder.id ? "checkmark" : "folder"
            )
          }
        }
      }
    }
  }

  private func searchLocationBanner(_ hit: KnowledgeSearchHitPresentation) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: "scope")
        .foregroundStyle(WorkbenchTheme.info)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text("已跳转到命中段落")
          .font(.workbenchBody.weight(.semibold))
        HStack(spacing: 6) {
          if let location = hit.locationLabel {
            Text(location)
          }
          Text(hit.reasons.map(\.shortDisplayName).joined(separator: "、"))
        }
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchTheme.info.opacity(0.08),
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      "已跳转到命中段落，\(hit.locationLabel ?? "正文")，"
        + hit.reasons.map(\.accessibilityDisplayName).joined(separator: "、")
    )
  }

  private var activeSearchResult: KnowledgeSearchResult? {
    guard let result = knowledge.selectedSearchResult,
      result.document.id == knowledge.selectedDocumentID
    else { return nil }
    return result
  }

  private var activeSearchHit: KnowledgeSearchHitPresentation? {
    activeSearchResult.map {
      KnowledgeSearchPresentationService().presentation(
        for: $0,
        query: knowledge.selectedResultQuery
      )
    }
  }

  private var readerScrollTarget: KnowledgeReaderScrollTarget? {
    guard let result = activeSearchResult,
      let blockID = KnowledgeSearchPresentationService().targetBlockID(
        in: readerBlocks,
        for: result,
        query: knowledge.selectedResultQuery
      )
    else { return nil }
    return KnowledgeReaderScrollTarget(resultID: result.id, blockID: blockID)
  }

  private var readerBlockRequest: KnowledgeReaderBlockRequest {
    KnowledgeReaderBlockRequest(
      documentID: knowledge.selectedDocumentID,
      revisionID: knowledge.selectedDocument?.currentRevisionID,
      contentPresentation: contentPresentation,
      searchResultID: activeSearchResult?.id,
      isLoading: isDisplayedContentLoading
    )
  }

  @MainActor
  private func rebuildReaderBlocks(
    for request: KnowledgeReaderBlockRequest
  ) async {
    guard knowledge.selectedDocument?.kind != .image else {
      readerBlocks = []
      isParsingReaderBlocks = false
      return
    }
    let limitsPreview = activeSearchResult == nil
    let source = limitsPreview ? displayedContentText : knowledge.selectedDocumentText
    guard !source.isEmpty, !request.isLoading else {
      readerBlocks = []
      isParsingReaderBlocks = false
      return
    }

    isParsingReaderBlocks = true
    let parsingTask = Task.detached(priority: .userInitiated) {
      let readerText: String
      if limitsPreview, source.count > 100_000 {
        readerText = String(source.prefix(100_000))
      } else {
        readerText = source
      }
      return KnowledgeDocumentBlockParser().blocks(in: readerText)
    }
    let blocks = await withTaskCancellationHandler {
      await parsingTask.value
    } onCancel: {
      parsingTask.cancel()
    }

    guard !Task.isCancelled, readerBlockRequest == request else { return }
    readerBlocks = blocks
    isParsingReaderBlocks = false
  }

  private var showsContentPresentationControl: Bool {
    knowledge.selectedDocument?.kind == .webpage
      && (knowledge.selectedDocumentCapturedText != nil
        || knowledge.isLoadingSelectedDocumentCapturedText
        || knowledge.selectedDocumentCapturedTextError != nil)
  }

  private var contentPresentationControl: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 8) {
        Picker("正文版本", selection: $contentPresentation) {
          Text("清洗内容").tag(KnowledgeContentPresentation.cleaned)
          Text("原始内容").tag(KnowledgeContentPresentation.original)
        }
        .pickerStyle(.segmented)
        .frame(width: 220)
        .disabled(knowledge.selectedDocumentCapturedText == nil)
        .accessibilityIdentifier("knowledge-library-content-presentation-picker")

        Button {
          guard let documentID = knowledge.selectedDocumentID else { return }
          inspectorPresentation.openSourceHistory(
            for: documentID,
            preparesLocalRepairOnAppear: true
          )
        } label: {
          Label(String(localized: "重新清洗…"), systemImage: "arrow.clockwise")
        }
        .disabled(knowledge.isBusy || currentRevision == nil)
        .help(String(localized: "使用本机保存的原始网页归档预览新版清洗结果"))
        .accessibilityIdentifier("knowledge-library-reclean-button")
      }

      if let currentRevision,
        currentRevision.parserVersion < KnowledgeLibraryService.parserVersion
      {
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
            .foregroundStyle(WorkbenchTheme.warning)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text("清洗规则已升级")
              .font(.workbenchBody.weight(.semibold))
            Text(
              String(
                format: String(
                  localized: "当前正文使用清洗规则 v%@，新版 v%@ 可进一步过滤社交平台界面噪声。重新清洗后，阅读、搜索与 AI 检索会改用新版内容。"),
                String(currentRevision.parserVersion),
                String(KnowledgeLibraryService.parserVersion)
              )
            )
            .font(.workbenchSupporting)
            .foregroundStyle(.workbenchSecondary)
          }
        }
        .padding(WorkbenchSpacing.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          WorkbenchTheme.warning.opacity(0.08),
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("knowledge-library-cleaning-upgrade-prompt")
      }

      if let error = knowledge.selectedDocumentCapturedTextError {
        Label(
          String(
            format: String(localized: "原始抓取正文读取失败：%@"),
            error
          ),
          systemImage: "exclamationmark.triangle"
        )
        .font(.workbenchSupporting)
        .foregroundStyle(WorkbenchTheme.risk)
      } else {
        Text("清洗内容用于阅读、搜索与 AI 检索；原始抓取正文仅供核对，不会进入 AI 索引。")
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("knowledge-library-content-presentation")
  }

  private var detailImportDestination: KnowledgeImportDestination {
    if case .folder(let folderID) = knowledge.folderScope { return .folder(folderID) }
    if case .unfiled = knowledge.folderScope { return .unfiled }
    return .preserveExisting
  }

  private var inPageMatchingBlockIDs: [Int] {
    let trimmed = findQuery.trimmedForPublishing
    guard isFindBarPresented, !trimmed.isEmpty else { return [] }
    return readerBlocks.compactMap {
      $0.text.localizedCaseInsensitiveContains(trimmed) ? $0.id : nil
    }
  }

  private var clampedFindMatchIndex: Int {
    guard !inPageMatchingBlockIDs.isEmpty else { return 0 }
    return min(max(findMatchIndex, 0), inPageMatchingBlockIDs.count - 1)
  }

  private var effectiveHighlightedBlockID: Int? {
    if !inPageMatchingBlockIDs.isEmpty { return inPageMatchingBlockIDs[clampedFindMatchIndex] }
    return readerScrollTarget?.blockID
  }

  private var effectiveHighlightTerms: [String] {
    let trimmed = findQuery.trimmedForPublishing
    if isFindBarPresented, !trimmed.isEmpty { return [trimmed] }
    return activeSearchHit?.highlightTerms ?? []
  }

  private func stepInPageMatch(offset: Int) {
    let total = inPageMatchingBlockIDs.count
    guard total > 0 else { return }
    findMatchIndex = (clampedFindMatchIndex + offset + total) % total
  }

  private var currentRevision: KnowledgeDocumentRevision? {
    guard let revisionID = knowledge.selectedDocument?.currentRevisionID else { return nil }
    return knowledge.revisions.first { $0.id == revisionID }
  }

  var displayedContentText: String {
    if contentPresentation == .original,
      let capturedText = knowledge.selectedDocumentCapturedText
    {
      return capturedText
    }
    return knowledge.selectedDocumentText
  }

  private var isDisplayedContentLoading: Bool {
    contentPresentation == .original
      ? knowledge.isLoadingSelectedDocumentCapturedText
      : knowledge.isLoadingSelectedDocumentText
  }

  private var displayedContentError: String? {
    contentPresentation == .original
      ? knowledge.selectedDocumentCapturedTextError
      : knowledge.selectedDocumentTextError
  }

  private var contentLimitMessage: String {
    contentPresentation == .original
      ? String(localized: "原始抓取正文较长，当前只显示前 100,000 个字符；原文已完整保存。")
      : String(localized: "正文较长，当前详情只显示前 100,000 个字符；全文已完整保存并可检索。")
  }
}
