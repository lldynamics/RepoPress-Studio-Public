import AppKit
import Foundation
import PublishingDomainContracts
import PublishingKnowledgeCore
import PublishingWorkbenchCore

@MainActor
enum KnowledgeArticleInsertionService {
  static let knowledgeMarkdownPasteboardType = NSPasteboard.PasteboardType(
    "com.jinfang.repopress.knowledge-markdown"
  )
  static let knowledgeCitationPasteboardType = NSPasteboard.PasteboardType(
    "com.jinfang.repopress.knowledge-citation"
  )

  @discardableResult
  static func insertImage(
    document: KnowledgeDocument,
    selectedResult: KnowledgeSearchResult?,
    knowledge: KnowledgeStore,
    into store: WorkbenchStore
  ) async -> Bool {
    guard document.kind == .image,
      let imageURL = await knowledge.originalFileURL(documentID: document.id)
    else {
      store.setPublishActionMessage(
        String(localized: "资料库图片副本不可读，请先运行资料库健康检查。"),
        status: .warning
      )
      return false
    }
    guard let selectedDraft = store.selectedDraft ?? store.ensureEditableDraftSelected() else {
      store.setPublishActionMessage(String(localized: "请先创建或选择一篇当前文章。"), status: .warning)
      return false
    }

    store.flushDraftBodyEditorBuffer(for: selectedDraft.id)
    guard let baselineDraft = store.drafts.first(where: { $0.id == selectedDraft.id }) else {
      store.setPublishActionMessage(String(localized: "当前文章已变化，请重新选择后再插入。"), status: .warning)
      return false
    }

    let fileStore = store.managedAttachmentFileStore
    var attachment: DraftAttachment
    do {
      attachment = try await store.makeAttachment(
        from: imageURL,
        draft: baselineDraft,
        fileStore: fileStore
      )
      attachment.altText = document.title
    } catch is CancellationError {
      store.setPublishActionMessage(String(localized: "已取消插入图片。"), status: .warning)
      return false
    } catch {
      store.setPublishActionMessage(
        String(format: String(localized: "无法把资料图片复制到当前文章：%@"), error.localizedDescription),
        status: .failure
      )
      return false
    }

    guard store.selectedDraftID == baselineDraft.id else {
      discardManagedAttachment(attachment, fileStore: fileStore)
      store.setPublishActionMessage(
        String(localized: "当前文章在图片复制期间已切换，未写入新文章。"),
        status: .warning
      )
      return false
    }

    store.flushDraftBodyEditorBuffer(for: baselineDraft.id)
    guard var currentDraft = store.drafts.first(where: { $0.id == baselineDraft.id }) else {
      discardManagedAttachment(attachment, fileStore: fileStore)
      store.setPublishActionMessage(String(localized: "当前文章已不存在，图片未插入。"), status: .warning)
      return false
    }

    let markdown = ImageMetadataEditingService().markdownReference(
      altText: document.title,
      imagePath: attachment.relativePublishPath
    )
    let plan = KnowledgeArticleInsertionPlan.make(
      fragment: markdown,
      body: currentDraft.bodyMarkdown,
      range: store.activeEditorSelectionRange(for: currentDraft)
    )
    let buffer = store.draftBodyEditorBuffer(for: currentDraft.id)
    guard
      let staged = store.replaceDraftBody(
        plan.updatedBody,
        for: currentDraft.id,
        expectedRevision: buffer.revision
      ), staged.wasAccepted
    else {
      discardManagedAttachment(attachment, fileStore: fileStore)
      store.setPublishActionMessage(
        String(localized: "当前文章在插入前已被其他窗口修改，请重新尝试。"),
        status: .warning
      )
      return false
    }

    currentDraft.bodyMarkdown = plan.updatedBody
    currentDraft.attachments.append(attachment)
    store.updateDraft(currentDraft)
    store.save()
    store.selectSection(.writing)
    store.requestEditorFocus(
      draftID: currentDraft.id,
      field: "body",
      selectedRange: NSRange(location: plan.cursorLocation, length: 0)
    )
    store.scheduleImageWorkbenchCachesRefresh(for: currentDraft)
    store.setPublishActionMessage(
      String(format: String(localized: "已将“%@”复制到当前文章附件并插入。"), document.title),
      status: .success
    )

    let hasImageChunk = selectedResult?.document.id == document.id
    let imageCitation =
      hasImageChunk
      ? makeCitation(
        document: document, selectedResult: selectedResult,
        fallbackText: knowledge.selectedDocumentText) : nil
    Task {
      let target = KnowledgeBacklinkTarget(
        kind: .articleDraft, id: currentDraft.id.uuidString,
        title: currentDraft.title.nilIfEmpty ?? "当前文章", location: "正文图片")
      if let imageCitation {
        await knowledge.recordBacklinks(citations: [imageCitation], target: target)
      } else if let resolved = await knowledge.makeCitationForDocument(
        documentID: document.id, excerpt: document.title)
      {
        await knowledge.recordBacklinks(citations: [resolved], target: target)
      }
    }
    return true
  }

  @discardableResult
  static func insertCurrentArticle(
    document: KnowledgeDocument,
    text: String,
    into store: WorkbenchStore
  ) -> Bool {
    let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !content.isEmpty else {
      store.setPublishActionMessage(
        String(localized: "当前资料正文尚未加载完成，请稍后再试。"), status: .warning)
      return false
    }
    let maximumLength = 100_000
    let truncatedContent = String(content.prefix(maximumLength))
    let notice = String(
      format: String(localized: "（资料内容较长，已截取前 %@ 个字符。）"), String(maximumLength))
    let truncationNotice = content.count > maximumLength ? "\n\n>\(notice)" : ""
    let fragment = "## \(document.title)\n\n\(truncatedContent)\(truncationNotice)"
    let inserted = insert(
      fragment, message: String(format: String(localized: "已将“%@”插入当前文章。"), document.title),
      into: store)
    if inserted, let draft = store.selectedDraft {
      let excerpt = String(content.prefix(240))
      Task {
        guard
          let citation = await store.knowledge.makeCitationForDocument(
            documentID: document.id, excerpt: excerpt)
        else { return }
        await store.knowledge.recordBacklinks(
          citations: [citation],
          target: KnowledgeBacklinkTarget(
            kind: .articleDraft, id: draft.id.uuidString,
            title: draft.title.nilIfEmpty ?? "当前文章", location: "正文"))
      }
    }
    return inserted
  }

  @discardableResult
  static func insertCitation(
    document: KnowledgeDocument,
    selectedResult: KnowledgeSearchResult?,
    fallbackText: String,
    style: KnowledgeArticleInsertionStyle = .blockquote,
    into store: WorkbenchStore
  ) -> Bool {
    guard
      let citation = makeCitation(
        document: document,
        selectedResult: selectedResult,
        fallbackText: fallbackText
      )
    else {
      store.setPublishActionMessage(
        String(localized: "当前资料没有可插入的引用片段。"),
        status: .warning
      )
      return false
    }

    let fragment = markdownFragment(for: citation, style: style)
    let postProcess: ((String) -> String)? =
      style == .footnote
      ? { body in
        KnowledgeCitationMarkdownService.appendingCitations(
          to: body,
          citations: [citation]
        )
      }
      : nil

    let inserted = insert(
      fragment,
      message: style == .footnote
        ? String(format: String(localized: "已将“%@”作为脚注参考插入当前文章。"), document.title)
        : String(format: String(localized: "已将“%@”的引用插入当前文章。"), document.title),
      into: store,
      postProcess: postProcess
    )
    guard inserted, let draft = store.selectedDraft else { return inserted }
    let hasIndexedChunk = selectedResult?.document.id == document.id
    Task {
      let target = KnowledgeBacklinkTarget(
        kind: .articleDraft, id: draft.id.uuidString,
        title: draft.title.nilIfEmpty ?? "当前文章", location: "正文"
      )
      if hasIndexedChunk {
        await store.knowledge.recordBacklinks(citations: [citation], target: target)
      } else if let resolved = await store.knowledge.makeCitationForDocument(
        documentID: document.id, excerpt: citation.excerpt
      ) {
        await store.knowledge.recordBacklinks(citations: [resolved], target: target)
      }
    }
    return inserted
  }

  @discardableResult
  static func insertRSSReference(
    article: RSSArticle,
    summary: String,
    excerpt: String,
    citation: KnowledgeCitation?,
    appendingFootnote: Bool = false,
    into store: WorkbenchStore
  ) -> Bool {
    guard let target = captureRSSDraftInsertionTarget(in: store) else { return false }
    return insertRSSReference(
      article: article,
      summary: summary,
      excerpt: excerpt,
      citation: citation,
      appendingFootnote: appendingFootnote,
      targeting: target,
      into: store
    )
  }

  /// Inserts into a draft captured before an asynchronous RSS operation.
  /// The body revision remains an optimistic-lock token, so a changed or
  /// deleted target is rejected without falling through to the current draft.
  @discardableResult
  static func insertRSSReference(
    article: RSSArticle,
    summary: String,
    excerpt: String,
    citation: KnowledgeCitation?,
    appendingFootnote: Bool = false,
    targeting target: RSSDraftInsertionTarget,
    into store: WorkbenchStore
  ) -> Bool {
    let fragment = RSSArticleWorkflow.safeReferenceMarkdown(
      article: article,
      summary: summary,
      excerpt: excerpt,
      sourceURL: citation?.sourceURL ?? article.link
    )
    let postProcess: ((String) -> String)? =
      appendingFootnote
      ? { body in
        RSSArticleWorkflow.appendingFootnote(
          to: body,
          article: article,
          highlight: nil
        )
      }
      : nil
    let inserted = insert(
      fragment,
      message: String(
        format: String(localized: "已插入“%@”的摘要、摘录和来源；未复制全文。"),
        article.title
      ),
      targeting: target,
      into: store,
      postProcess: postProcess
    )
    guard
      inserted,
      let citation,
      let draft = store.drafts.first(where: { $0.id == target.draftID })
    else { return inserted }
    Task {
      await store.knowledge.recordBacklinks(
        citations: [citation],
        target: KnowledgeBacklinkTarget(
          kind: .articleDraft,
          id: draft.id.uuidString,
          title: draft.title.nilIfEmpty ?? "当前文章",
          location: "正文"
        )
      )
    }
    return inserted
  }

  @discardableResult
  static func insertRSSContent(
    article: RSSArticle,
    highlight: RSSArticleHighlight?,
    style: KnowledgeArticleInsertionStyle,
    into store: WorkbenchStore
  ) -> Bool {
    guard let target = captureRSSDraftInsertionTarget(in: store) else { return false }
    return insertRSSContent(
      article: article,
      highlight: highlight,
      style: style,
      targeting: target,
      into: store
    )
  }

  @discardableResult
  static func insertRSSContent(
    article: RSSArticle,
    highlight: RSSArticleHighlight?,
    style: KnowledgeArticleInsertionStyle,
    targeting target: RSSDraftInsertionTarget,
    into store: WorkbenchStore,
    returnsToWriting: Bool = true
  ) -> Bool {
    let fragment = RSSArticleWorkflow.insertionMarkdown(
      article: article,
      highlight: highlight,
      style: style
    )
    guard !fragment.isEmpty else {
      store.setPublishActionMessage(
        String(localized: "当前 RSS 收藏没有可插入的正文片段。"),
        status: .warning
      )
      return false
    }

    let postProcess: ((String) -> String)? =
      style == .footnote
      ? { body in
        RSSArticleWorkflow.appendingFootnote(
          to: body,
          article: article,
          highlight: highlight
        )
      }
      : nil
    return insert(
      fragment,
      message: style == .footnote
        ? String(localized: "已插入 RSS 脚注。")
        : String(localized: "已插入 RSS 引用块。"),
      targeting: target,
      into: store,
      returnsToWriting: returnsToWriting,
      postProcess: postProcess
    )
  }

  static func dragProvider(
    document: KnowledgeDocument,
    selectedResult: KnowledgeSearchResult?,
    fallbackText: String,
    style: KnowledgeArticleInsertionStyle = .blockquote
  ) -> NSItemProvider {
    let citation = makeCitation(
      document: document,
      selectedResult: selectedResult,
      fallbackText: fallbackText
    )
    let markdown =
      citation.map { markdownFragment(for: $0, style: style) }
      ?? fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
    let provider = NSItemProvider()
    provider.registerDataRepresentation(
      forTypeIdentifier: knowledgeMarkdownPasteboardType.rawValue,
      visibility: .all
    ) { completion in
      completion(Data(markdown.utf8), nil)
      return nil
    }
    if let citation, let citationData = try? JSONEncoder().encode(citation) {
      provider.registerDataRepresentation(
        forTypeIdentifier: knowledgeCitationPasteboardType.rawValue,
        visibility: .all
      ) { completion in
        completion(citationData, nil)
        return nil
      }
    }
    return provider
  }

  static func rssDragProvider(
    article: RSSArticle,
    highlight: RSSArticleHighlight?,
    style: KnowledgeArticleInsertionStyle
  ) -> NSItemProvider {
    let fragment = RSSArticleWorkflow.insertionMarkdown(
      article: article,
      highlight: highlight,
      style: style
    )
    let markdown =
      style == .footnote
      ? RSSArticleWorkflow.appendingFootnote(
        to: fragment,
        article: article,
        highlight: highlight
      )
      : fragment
    let provider = NSItemProvider()
    provider.registerDataRepresentation(
      forTypeIdentifier: knowledgeMarkdownPasteboardType.rawValue,
      visibility: .all
    ) { completion in
      completion(Data(markdown.utf8), nil)
      return nil
    }
    return provider
  }

  static func citation(from pasteboard: any MarkdownPasteboardSource) -> KnowledgeCitation? {
    guard let data = pasteboard.data(forType: knowledgeCitationPasteboardType) else {
      return nil
    }
    return try? JSONDecoder().decode(KnowledgeCitation.self, from: data)
  }

  static func markdownFragment(
    document: KnowledgeDocument,
    selectedResult: KnowledgeSearchResult?,
    fallbackText: String,
    style: KnowledgeArticleInsertionStyle = .blockquote
  ) -> String? {
    guard
      let citation = makeCitation(
        document: document,
        selectedResult: selectedResult,
        fallbackText: fallbackText
      )
    else {
      return nil
    }
    return markdownFragment(for: citation, style: style)
  }

  private static func makeCitation(
    document: KnowledgeDocument,
    selectedResult: KnowledgeSearchResult?,
    fallbackText: String
  ) -> KnowledgeCitation? {
    let result = selectedResult?.document.id == document.id ? selectedResult : nil
    let excerpt = (result?.chunk.content ?? fallbackText)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !excerpt.isEmpty else { return nil }

    let excerptForMarkdown = String(excerpt.prefix(1_200))
    let locator =
      result?.chunk.locator?.nilIfEmpty
      ?? result?.chunk.headingPath?.nilIfEmpty
      ?? "资料正文"
    let documentIDPrefix = String(document.id.uuidString.prefix(8))
    let chunkIDPrefix = result.map { String($0.chunk.id.uuidString.prefix(8)) } ?? "excerpt"
    return KnowledgeCitation(
      id: documentIDPrefix + "-" + chunkIDPrefix,
      documentID: document.id,
      revisionID: result?.chunk.revisionID ?? document.currentRevisionID,
      chunkID: result?.chunk.id ?? UUID(),
      title: document.title,
      authors: document.authors,
      locator: locator,
      excerpt: excerptForMarkdown,
      sourceURL: document.sourceURL
    )
  }

  private static func markdownFragment(
    for citation: KnowledgeCitation,
    style: KnowledgeArticleInsertionStyle
  ) -> String {
    switch style {
    case .blockquote:
      let quote = citation.excerpt
        .split(separator: "\n", omittingEmptySubsequences: false)
        .map { "> \($0)" }
        .joined(separator: "\n")
      let source: String =
        if let sourceURL = citation.sourceURL, !sourceURL.isFileURL {
          "[\(citation.title)](\(sourceURL.absoluteString))"
        } else {
          citation.title
        }
      return "\(quote)\n>\n> — \(source)，\(citation.locator ?? "资料正文")"
    case .footnote:
      return KnowledgeCitationMarkdownService.footnoteReference(for: citation)
    }
  }

  @discardableResult
  private static func insert(
    _ fragment: String,
    message: String,
    into store: WorkbenchStore,
    postProcess: ((String) -> String)? = nil
  ) -> Bool {
    guard let target = captureRSSDraftInsertionTarget(in: store) else { return false }
    return insert(
      fragment,
      message: message,
      targeting: target,
      into: store,
      postProcess: postProcess
    )
  }

  @discardableResult
  static func insert(
    _ fragment: String,
    message: String,
    targeting target: RSSDraftInsertionTarget,
    into store: WorkbenchStore,
    returnsToWriting: Bool = true,
    postProcess: ((String) -> String)? = nil
  ) -> Bool {
    guard let draft = store.drafts.first(where: { $0.id == target.draftID }) else {
      store.setPublishActionMessage(String(localized: "原文章已删除，未写入引用；请重新尝试。"), status: .warning)
      return false
    }
    guard draft.siteProfileID == target.siteProfileID else {
      store.setPublishActionMessage(String(localized: "原文章所属站点已变化，未写入引用；请重新尝试。"), status: .warning)
      return false
    }
    let buffer = store.draftBodyEditorBuffer(for: target.draftID)
    guard
      buffer.revision == target.bodyRevision,
      buffer.bodyMarkdown == target.bodyMarkdown,
      draft.bodyMarkdown == target.bodyMarkdown
    else {
      store.setPublishActionMessage(String(localized: "原文章内容已变化，未写入引用；请重新尝试。"), status: .warning)
      return false
    }

    let plan = KnowledgeArticleInsertionPlan.make(
      fragment: fragment,
      body: target.bodyMarkdown,
      range: target.selectionRange
    )
    let updatedBody = postProcess?(plan.updatedBody) ?? plan.updatedBody
    guard
      let staged = store.replaceDraftBody(
        updatedBody,
        for: target.draftID,
        expectedRevision: target.bodyRevision
      ), staged.wasAccepted
    else {
      store.setPublishActionMessage(
        String(localized: "原文章在插入前已被其他窗口修改，未写入引用；请重新尝试。"),
        status: .warning
      )
      return false
    }

    store.save()
    // A reader operation must never pull a different active editor or another
    // window back to its original target after the user has navigated away.
    if returnsToWriting && store.selectedDraftID == target.draftID {
      store.selectSection(.writing)
      store.requestEditorFocus(
        draftID: target.draftID, field: "body",
        selectedRange: NSRange(location: plan.cursorLocation, length: 0))
    }
    store.setPublishActionMessage(message, status: .success)
    return true
  }

  static func captureRSSDraftInsertionTarget(
    in store: WorkbenchStore,
    draftID: UUID? = nil
  ) -> RSSDraftInsertionTarget? {
    let selection =
      draftID.map { store.draft(for: $0) }
      ?? (store.selectedDraft ?? store.ensureEditableDraftSelected())
    guard let selectedDraft = selection else {
      store.setPublishActionMessage(String(localized: "请先创建或选择一篇当前文章。"), status: .warning)
      return nil
    }
    // Explicit reader targets append: a shared editor range may belong to
    // another window, including another editor for this very same draft.
    let editorSelection = draftID == nil ? store.activeEditorSelection : nil
    store.flushDraftBodyEditorBuffer(for: selectedDraft.id)
    guard let draft = store.drafts.first(where: { $0.id == selectedDraft.id }) else {
      store.setPublishActionMessage(String(localized: "当前文章已变化，请重新选择后再插入。"), status: .warning)
      return nil
    }
    let buffer = store.draftBodyEditorBuffer(for: draft.id)
    // ActiveEditorSelection.validatedRange is a text-selection API and
    // deliberately ignores a caret. An insertion target must preserve both.
    let insertionRange: NSRange?
    if let selection = editorSelection,
      selection.draftID == draft.id,
      selection.bodyUTF16Count == buffer.bodyMarkdown.utf16.count,
      selection.range.location >= 0,
      selection.range.location <= selection.bodyUTF16Count,
      selection.range.length == 0
    {
      insertionRange = selection.range
    } else {
      insertionRange = editorSelection?.validatedRange(in: draft)
    }
    return RSSDraftInsertionTarget(
      draftID: draft.id, siteProfileID: draft.siteProfileID, bodyMarkdown: buffer.bodyMarkdown,
      bodyRevision: buffer.revision, selectionRange: insertionRange)
  }

  private static func discardManagedAttachment(
    _ attachment: DraftAttachment, fileStore: ManagedAttachmentFileStore
  ) {
    guard let sourcePath = attachment.sourceFilePath?.nilIfEmpty else { return }
    do { try fileStore.discardStoredFile(at: URL(fileURLWithPath: sourcePath)) } catch {}
  }
}
