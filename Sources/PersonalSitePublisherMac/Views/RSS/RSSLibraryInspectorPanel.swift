import AppKit
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

enum RSSLibraryEntryFilter: String, CaseIterable, Identifiable {
  case all
  case highlights
  case starred

  var id: String { rawValue }

  var title: LocalizedStringKey {
    switch self {
    case .all: "全部"
    case .highlights: "高亮"
    case .starred: "稍后阅读"
    }
  }
}

private struct RSSLibraryInspectorEntry: Identifiable {
  let id: String
  let article: RSSArticleHeader
  let highlight: RSSArticleHighlight?

  var date: Date {
    highlight?.updatedAt ?? article.publishedAt ?? article.fetchedAt
  }

  var excerpt: String {
    let value = highlight?.text ?? article.readableSummary
    return String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(280))
  }

  var isStarred: Bool { article.isStarred }

  var kindTitle: String {
    highlight == nil ? String(localized: "稍后阅读") : String(localized: "RSS 高亮")
  }
}

struct RSSLibraryInspectorPanel: View {
  @ObservedObject var rssStore: RSSReaderStore
  let workbenchStore: WorkbenchStore
  var showsWritingContext = true
  @Environment(\.workspaceWindowSession) private var windowSession
  @State private var dragStyle: KnowledgeArticleInsertionStyle = .blockquote
  @State private var loadingEntryIDs: Set<String> = []
  @State private var errorMessage: String?
  @State private var searchText = ""
  @State private var entryFilter: RSSLibraryEntryFilter = .all
  @State private var copiedEntryID: String?

  private var entries: [RSSLibraryInspectorEntry] {
    let articlesByID = Dictionary(
      rssStore.articleHeaders.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    let highlightedArticleIDs = Set(rssStore.highlights.map(\RSSArticleHighlight.articleID))
    let highlights = rssStore.highlights.compactMap { highlight -> RSSLibraryInspectorEntry? in
      guard let article = articlesByID[highlight.articleID] else { return nil }
      return RSSLibraryInspectorEntry(
        id: "highlight-\(highlight.id.uuidString)",
        article: article,
        highlight: highlight
      )
    }
    let starredArticles = rssStore.articleHeaders
      .filter { $0.isStarred && !highlightedArticleIDs.contains($0.id) }
      .map { article in
        RSSLibraryInspectorEntry(
          id: "article-\(article.id)",
          article: article,
          highlight: nil
        )
      }

    return (highlights + starredArticles).sorted { lhs, rhs in
      if lhs.date != rhs.date { return lhs.date > rhs.date }
      return lhs.id < rhs.id
    }
  }

  private var filteredEntries: [RSSLibraryInspectorEntry] {
    let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    return entries.filter { entry in
      switch entryFilter {
      case .all:
        break
      case .highlights:
        guard entry.highlight != nil else { return false }
      case .starred:
        guard entry.highlight == nil else { return false }
      }
      guard !trimmed.isEmpty else { return true }
      return entry.article.title.localizedStandardContains(trimmed)
        || entry.excerpt.localizedStandardContains(trimmed)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if showsWritingContext { KnowledgeWritingContextView(store: workbenchStore) }
      header

      if entries.isEmpty {
        Label(
          "RSS 资料库中还没有稍后阅读文章或高亮。",
          systemImage: "tray"
        )
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      } else {
        RSSLibraryFilterToolbar(searchText: $searchText, filter: $entryFilter)

        Picker("拖拽格式", selection: $dragStyle) {
          Text("引用块").tag(KnowledgeArticleInsertionStyle.blockquote)
          Text("脚注").tag(KnowledgeArticleInsertionStyle.footnote)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("拖拽格式")
        .accessibilityValue(dragStyle == .blockquote ? "引用块" : "脚注")

        if filteredEntries.isEmpty {
          HStack(spacing: WorkbenchSpacing.control) {
            Text("没有匹配的摘录。")
              .font(.workbenchSupporting)
              .foregroundStyle(.workbenchSecondary)
            Spacer(minLength: 0)
            Button("重置筛选") {
              searchText = ""
              entryFilter = .all
            }
            .buttonStyle(.link)
            .font(.workbenchMetadata)
            .accessibilityIdentifier("rss-basket-reset-filter")
          }
        } else {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(filteredEntries.prefix(30)) { entry in
              entryRow(entry)
            }
          }

          if filteredEntries.count > 30 {
            Text("仅显示最近 30 条 RSS 稍后阅读文章与高亮。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
        }
      }
    }
    .padding(WorkbenchSpacing.card)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5))
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-library-inspector-panel")
    .alert(
      "RSS 插入失败",
      isPresented: Binding(
        get: { errorMessage != nil },
        set: { if !$0 { errorMessage = nil } }
      )
    ) {
      Button("确定") { errorMessage = nil }
    } message: {
      Text(errorMessage ?? "")
    }
  }

  private var header: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Label("摘录暂存篮", systemImage: "dot.radiowaves.left.and.right")
        .font(.workbenchCardTitle)
      Spacer(minLength: 6)
      if !entries.isEmpty {
        Text("\(entries.count)")
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("摘录暂存篮")
  }

  private func entryRow(_ entry: RSSLibraryInspectorEntry) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        loadAndInsert(entry, style: .blockquote)
      } label: {
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: entry.highlight == nil ? "star.fill" : "highlighter")
            .foregroundStyle(
              entry.highlight == nil
                ? WorkbenchTheme.warning
                : WorkbenchTheme.secondaryText
            )
            .frame(width: 16)

          VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text(entry.kindTitle)
                .font(.workbenchMetadata.weight(.medium))
                .foregroundStyle(.workbenchSecondary)
              if entry.isStarred {
                Image(systemName: "star.fill")
                  .font(.workbenchMetadata)
                  .foregroundStyle(WorkbenchTheme.warning)
                  .accessibilityLabel("已加入稍后阅读")
              }
            }
            Text(entry.article.title)
              .font(.workbenchItemTitle)
              .workbenchTruncatedTitle(entry.article.title)
            Text(entry.excerpt)
              .font(.workbenchSupporting)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(4)
              .fixedSize(horizontal: false, vertical: true)
          }
          Spacer(minLength: 0)
        }
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .disabled(loadingEntryIDs.contains(entry.id))
      .help("点击高亮文本插入引用块")
      .accessibilityLabel("\(entry.article.title)，\(entry.kindTitle)：\(entry.excerpt)")

      HStack(spacing: 6) {
        Button("引用块", systemImage: "quote.opening") {
          loadAndInsert(entry, style: .blockquote)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(loadingEntryIDs.contains(entry.id))

        Button("脚注", systemImage: "text.badge.star") {
          loadAndInsert(entry, style: .footnote)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(loadingEntryIDs.contains(entry.id))

        Button {
          copyEntryMarkdown(entry)
        } label: {
          Image(systemName: copiedEntryID == entry.id ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .foregroundStyle(
          copiedEntryID == entry.id ? WorkbenchTheme.success : WorkbenchTheme.secondaryText
        )
        .help(String(localized: "复制 Markdown 引用"))
        .accessibilityLabel(String(localized: "复制 Markdown 引用"))
        .accessibilityIdentifier("rss-basket-copy-\(entry.id)")

        Button {
          workbenchStore.selectSection(.rss)
          WorkbenchShortcutCoordinator.shared.enqueue(
            .openRSSArticle(articleID: entry.article.id, feedID: entry.article.feedID)
          )
        } label: {
          Image(systemName: "arrow.up.forward.square")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .foregroundStyle(.workbenchSecondary)
        .help(String(localized: "在订阅阅读器中打开源文章"))
        .accessibilityLabel(String(localized: "在订阅阅读器中打开源文章"))
        .accessibilityIdentifier("rss-basket-open-\(entry.id)")

        Spacer(minLength: 0)

        if loadingEntryIDs.contains(entry.id) {
          ProgressView()
            .controlSize(.small)
            .accessibilityLabel("正在读取文章正文")
        }

        Image(systemName: "hand.draw")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .help("拖拽到正文")
          .accessibilityLabel("拖拽到正文")
          .onDrag {
            KnowledgeArticleInsertionService.rssDragProvider(
              article: RSSArticle(header: entry.article),
              highlight: entry.highlight,
              style: dragStyle
            )
          }
      }
    }
    .padding(WorkbenchSpacing.control)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.card, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
  }

  private func loadAndInsert(
    _ entry: RSSLibraryInspectorEntry,
    style: KnowledgeArticleInsertionStyle
  ) {
    guard loadingEntryIDs.insert(entry.id).inserted else { return }
    let draftID = windowSession.map { $0.selectedDraftID } ?? workbenchStore.selectedDraftID
    guard let draftID,
      let target = KnowledgeArticleInsertionService.captureRSSDraftInsertionTarget(
        in: workbenchStore, draftID: draftID
      )
    else {
      loadingEntryIDs.remove(entry.id)
      errorMessage = String(localized: "请先创建或选择一篇当前文章。")
      return
    }
    Task { @MainActor in
      defer { loadingEntryIDs.remove(entry.id) }
      do {
        guard let article = try await rssStore.loadArticle(id: entry.article.id) else {
          errorMessage = String(localized: "找不到这篇文章的本机正文。")
          return
        }
        guard
          KnowledgeArticleInsertionService.insertRSSContent(
            article: article,
            highlight: entry.highlight,
            style: style,
            targeting: target,
            into: workbenchStore, returnsToWriting: false
          )
        else {
          errorMessage = String(localized: "目标文章在读取 RSS 内容期间已变化；未写入，请重新尝试。")
          return
        }
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  private func copyEntryMarkdown(_ entry: RSSLibraryInspectorEntry) {
    let sourceLabel: String
    if let url = RSSInspectorContent.safeWebURL(entry.article.link) {
      sourceLabel = "[\(entry.article.title)](\(url.absoluteString))"
    } else {
      sourceLabel = entry.article.title
    }
    let quotedLines = entry.excerpt
      .components(separatedBy: .newlines)
      .map { "> \($0)" }
      .joined(separator: "\n")
    let markdown = "\(quotedLines)\n>\n> — \(sourceLabel)"
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(markdown, forType: .string)
    copiedEntryID = entry.id
    let currentID = entry.id
    Task { @MainActor in
      do {
        try await Task.sleep(for: .seconds(1.5))
        if copiedEntryID == currentID {
          copiedEntryID = nil
        }
      } catch {}
    }
  }
}

/// Shares the reader's window-local selection; saved highlights form the scratchpad.
struct RSSReaderInspectorPanel: View {
  @ObservedObject var rssStore: RSSReaderStore
  @ObservedObject var presentation: RSSReaderPresentationState
  let workbenchStore: WorkbenchStore
  let selectedDraftID: UUID?
  let onOpenDraft: (UUID) -> Void
  let onOpenDocument: (UUID) -> Void
  @State private var article: RSSArticle?
  @State private var loadedRequest: RSSArticleLoadRequest?
  @State private var links: RSSInspectorContent.LinkExtraction = .available([])
  @State private var linksSource: RSSArticle?
  @State private var showsAllLinks = false
  @State private var errorMessage: String?
  @State private var statusMessage: String?
  @State private var retryToken = 0

  private var header: RSSArticleHeader? {
    presentation.selectedArticleID.flatMap { rssStore.articleHeader(id: $0) }
  }

  private var feed: RSSFeed? {
    let id: UUID?
    if let header {
      id = header.feedID
    } else if case .feed(let feedID) = presentation.selectedScope {
      id = feedID
    } else {
      id = presentation.selectedSourceID
    }
    return rssStore.feeds.first { $0.id == id }
  }

  private var request: RSSArticleLoadRequest {
    RSSArticleLoadRequest(
      articleID: header?.id, retryToken: retryToken, articleRevision: header?.fetchedAt
    )
  }

  private var currentArticle: RSSArticle? {
    guard loadedRequest == request, let article, article.id == header?.id else { return nil }
    return presentation.effectiveArticle(for: article)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
        KnowledgeWritingContextView(store: workbenchStore)
        InspectorSection("当前订阅源") {
          if let feed {
            Text(feed.displayTitle).font(.workbenchHeadline)
            if let url = RSSInspectorContent.safeWebURL(feed.url) {
              Link(url.absoluteString, destination: url)
                .font(.workbenchSupporting).lineLimit(2)
            }
            if let date = feed.lastUpdatedAt {
              LabeledContent("最近更新") { Text(date, style: .relative) }
                .font(.workbenchSupporting)
            }
            if let error = feed.lastError {
              Text(error).font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
            }
          } else {
            Text("选择订阅源或文章后查看来源信息。")
              .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
          }
        }
        if let header {
          Divider()
          InspectorSection("文章链接") {
            Text(header.title).font(.workbenchItemTitle)
            if let url = RSSInspectorContent.safeWebURL(header.link) {
              Link("打开原文", destination: url)
            }
            if let errorMessage {
              Text(errorMessage).font(.workbenchSupporting)
              Button("重试") { retryToken &+= 1 }
            } else if currentArticle == nil {
              ProgressView("正在读取文章正文")
            } else if linksSource != currentArticle {
              ProgressView("正在提取正文链接")
            } else {
              switch links {
              case .unavailable(let failure):
                Text(linkExtractionFailureMessage(failure))
                  .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
              case .available(let extracted) where extracted.isEmpty:
                Text("当前正文中没有可用的网页链接。")
                  .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
              case .available(let extracted):
                ForEach(extracted.prefix(showsAllLinks ? 50 : 5)) { link in
                  Link(destination: link.url) {
                    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
                      if !link.title.isEmpty { Text(link.title).lineLimit(2) }
                      Text(link.url.absoluteString).font(.workbenchMetadata).lineLimit(2)
                    }
                  }
                }
                if extracted.count > 5 {
                  Button(showsAllLinks ? "收起正文链接" : "展开正文链接") { showsAllLinks.toggle() }
                    .buttonStyle(.link)
                }
                Text("最多显示 50 个正文链接；仅解析本机已加载内容。")
                  .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
              }
            }
          }
          Divider()
          RSSInspectorRelatedContent(
            article: header,
            loadedArticle: currentArticle,
            feedTitle: feed?.displayTitle ?? String(localized: "未命名订阅"),
            highlights: rssStore.highlights,
            knowledge: workbenchStore.knowledge,
            publishing: workbenchStore.publishing,
            store: workbenchStore,
            onOpenDraft: onOpenDraft,
            onOpenDocument: onOpenDocument
          )
          Divider()
          InspectorSection("当前摘录") {
            Text(
              presentation.selectedReaderText.isEmpty
                ? String(localized: "在正文中选择文字可暂存或插入；未选择时插入正文摘要。")
                : String(presentation.selectedReaderText.prefix(280))
            )
            .font(.workbenchSupporting).lineLimit(5)
            Button("暂存选中文字", systemImage: "tray.and.arrow.down") { saveSelection() }
              .disabled(
                presentation.selectedReaderText.trimmingCharacters(in: .whitespacesAndNewlines)
                  .isEmpty
              )
              .accessibilityIdentifier("rss-inspector-save-excerpt")
            Button("摘录到当前草稿", systemImage: "text.insert") { insertExcerpt() }
              .disabled(currentArticle == nil || selectedDraftID == nil)
              .accessibilityIdentifier("rss-inspector-insert-excerpt")
            if let statusMessage { Text(statusMessage).font(.workbenchSupporting) }
          }
        }
        RSSLibraryInspectorPanel(
          rssStore: rssStore, workbenchStore: workbenchStore, showsWritingContext: false)
      }
      .padding(WorkbenchSpacing.content)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-reader-inspector")
    .task(id: request) { await loadArticle(request) }
    .task(id: currentArticle) {
      let expected = currentArticle
      showsAllLinks = false
      let extracted = await Task.detached(priority: .utility) {
        expected.map { RSSInspectorContent.links(in: $0) } ?? .available([])
      }.value
      guard !Task.isCancelled, currentArticle == expected else { return }
      links = extracted
      linksSource = expected
    }
  }

  private func loadArticle(_ requested: RSSArticleLoadRequest) async {
    article = nil
    links = .available([])
    errorMessage = nil
    statusMessage = nil
    guard let id = requested.articleID else { return }
    do {
      let loaded = try await rssStore.loadArticle(id: id)
      guard !Task.isCancelled, requested == request else { return }
      guard let loaded else {
        errorMessage = String(localized: "找不到这篇文章的本地正文。")
        return
      }
      article = loaded
      loadedRequest = requested
    } catch {
      guard !Task.isCancelled, requested == request else { return }
      errorMessage = error.localizedDescription
    }
  }

  private func linkExtractionFailureMessage(
    _ failure: RSSInspectorContent.LinkExtractionFailure
  ) -> String {
    switch failure {
    case .tooLarge:
      String(localized: "正文过大，暂时无法提取链接。")
    case .unsupportedEntity:
      String(localized: "正文包含不支持的实体声明，无法提取链接。")
    case .invalidContent:
      String(localized: "无法解析正文中的链接。")
    }
  }

  private func saveSelection() {
    guard let header else { return }
    do {
      _ = try rssStore.saveHighlight(articleID: header.id, text: presentation.selectedReaderText)
      statusMessage = String(localized: "已保存到摘录暂存篮。")
    } catch { statusMessage = error.localizedDescription }
  }

  private func insertExcerpt() {
    guard let article = currentArticle, let selectedDraftID,
      let target = KnowledgeArticleInsertionService.captureRSSDraftInsertionTarget(
        in: workbenchStore, draftID: selectedDraftID)
    else { return }
    let selectedText = presentation.selectedReaderText.trimmingCharacters(
      in: .whitespacesAndNewlines)
    let highlight =
      selectedText.isEmpty ? nil : RSSArticleHighlight(articleID: article.id, text: selectedText)
    let inserted = KnowledgeArticleInsertionService.insertRSSContent(
      article: article, highlight: highlight, style: .blockquote,
      targeting: target, into: workbenchStore, returnsToWriting: false
    )
    statusMessage =
      inserted
      ? String(localized: "已插入当前草稿，阅读位置保持不变。")
      : String(localized: "目标文章已变化或没有可插入的正文；未写入，请重新尝试。")
  }
}
