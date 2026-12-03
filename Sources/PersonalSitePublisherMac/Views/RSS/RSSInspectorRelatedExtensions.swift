import AppKit
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

struct RSSInspectorRelatedContent: View {
  let article: RSSArticleHeader
  let loadedArticle: RSSArticle?
  let feedTitle: String
  let highlights: [RSSArticleHighlight]
  @ObservedObject var knowledge: KnowledgeStore
  @ObservedObject var publishing: WorkbenchPublishingFeatureFacade
  let store: WorkbenchStore
  let onOpenDraft: (UUID) -> Void
  let onOpenDocument: (UUID) -> Void
  @WorkspaceModuleVisibilityStorage private var moduleVisibility
  @State private var semanticResult: RSSSemanticRelatedResult?
  @State private var isSyncingNote = false
  @State private var noteSyncOutcome: RSSKnowledgeNoteSyncOutcome?
  @State private var noteSyncError: String?

  private var fallbackDrafts: [ArticleDraft] {
    publishing.drafts.filter {
      !store.privateContentDisplay(for: $0).isMasked
        && RSSInspectorContent.relation(
          article: article, title: $0.title, tags: $0.tags, sourceURL: nil) != nil
    }.sorted { $0.updatedAt > $1.updatedAt }
  }

  private var fallbackDocuments: [KnowledgeDocument] {
    guard moduleVisibility.libraryEnabled else { return [] }
    return knowledge.documents.filter {
      !$0.isArchived
        && RSSInspectorContent.relation(
          article: article, title: $0.title, tags: $0.tags, sourceURL: $0.sourceURL) != nil
    }.sorted { $0.updatedAt > $1.updatedAt }
  }

  private var displayedDraftItems: [(id: UUID, title: String)] {
    if let semanticResult, !semanticResult.drafts.isEmpty {
      return semanticResult.drafts.prefix(4).map { ($0.draftID, $0.title) }
    }
    return fallbackDrafts.prefix(3).map { ($0.id, $0.title) }
  }

  private var displayedDocumentItems: [(id: UUID, title: String, isNote: Bool)] {
    guard moduleVisibility.libraryEnabled else { return [] }
    if let semanticResult, !semanticResult.knowledgeDocuments.isEmpty {
      let kindByID = Dictionary(uniqueKeysWithValues: knowledge.documents.map { ($0.id, $0.kind) })
      return semanticResult.knowledgeDocuments.prefix(4).map {
        ($0.documentID, $0.title, kindByID[$0.documentID] == .note)
      }
    }
    return fallbackDocuments.prefix(3).map { ($0.id, $0.title, $0.kind == .note) }
  }

  var body: some View {
    InspectorSection("关联的本地内容") {
      Text("结合语义相关性与相同来源、标题、标签智能匹配。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)

      ForEach(displayedDraftItems, id: \.id) { draft in
        Button {
          onOpenDraft(draft.id)
        } label: {
          Label(draft.title, systemImage: "doc.text")
        }
        .buttonStyle(.link)
        .accessibilityIdentifier("rss-inspector-related-draft-\(draft.id.uuidString)")
      }

      ForEach(displayedDocumentItems, id: \.id) { document in
        Button {
          onOpenDocument(document.id)
        } label: {
          Label(
            document.title,
            systemImage: document.isNote ? "note.text" : "books.vertical"
          )
          .lineLimit(2)
        }
        .buttonStyle(.link)
        .accessibilityIdentifier("rss-inspector-related-doc-\(document.id.uuidString)")
      }

      if displayedDraftItems.isEmpty && displayedDocumentItems.isEmpty {
        Text("尚未找到匹配的本地内容。")
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
      }

      if moduleVisibility.libraryEnabled, let targetArticle = loadedArticle {
        Divider()
        Button(
          isSyncingNote ? "正在同步笔记…" : "同步到本地笔记",
          systemImage: "arrow.triangle.2.circlepath.doc.on.clipboard"
        ) {
          syncToNote(targetArticle)
        }
        .buttonStyle(.bordered)
        .disabled(isSyncingNote)
        .accessibilityIdentifier("rss-inspector-sync-knowledge-note")

        if let noteSyncOutcome {
          HStack(spacing: WorkbenchSpacing.tight) {
            Text(noteSyncOutcome.wasUpdated ? "已更新关联笔记" : "已创建关联笔记")
              .font(.workbenchMetadata)
              .foregroundStyle(WorkbenchTheme.success)
            Button("查看笔记") {
              onOpenDocument(noteSyncOutcome.noteID)
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("rss-inspector-open-synced-note")
          }
        }
        if let noteSyncError {
          Text(noteSyncError)
            .font(.workbenchMetadata)
            .foregroundStyle(WorkbenchTheme.risk)
        }
      }
    }
    .task(id: "\(article.id)|\(loadedArticle?.fetchedAt.timeIntervalSince1970 ?? 0)") {
      noteSyncOutcome = nil
      noteSyncError = nil
      let sourceArticle = loadedArticle ?? RSSArticle(header: article)
      let related = await store.findRelatedContent(for: sourceArticle, limit: 4)
      guard !Task.isCancelled else { return }
      semanticResult = related
    }
  }

  private func syncToNote(_ targetArticle: RSSArticle) {
    guard !isSyncingNote else { return }
    isSyncingNote = true
    noteSyncError = nil
    let articleHighlights = highlights.filter { $0.articleID == targetArticle.id }
    Task { @MainActor in
      defer { isSyncingNote = false }
      do {
        noteSyncOutcome = try await store.syncRSSArticleToKnowledgeNote(
          targetArticle,
          feedTitle: feedTitle,
          highlights: articleHighlights
        )
      } catch {
        noteSyncError = error.localizedDescription
      }
    }
  }
}

struct RSSLibraryFilterToolbar: View {
  @Binding var searchText: String
  @Binding var filter: RSSLibraryEntryFilter

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
      HStack(spacing: WorkbenchSpacing.icon) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.workbenchSecondary)
          .font(.workbenchMetadata)
          .accessibilityHidden(true)

        TextField("筛选摘录或标题…", text: $searchText)
          .textFieldStyle(.plain)
          .accessibilityLabel("筛选摘录暂存篮")
          .accessibilityIdentifier("rss-basket-search")

        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
              .padding(2)
              .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .help(String(localized: "清除搜索"))
          .accessibilityLabel(String(localized: "清除搜索"))
          .accessibilityIdentifier("rss-basket-search-clear")
        }
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.tight)
      .background(
        WorkbenchBackgroundStyle.control,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )

      Picker("摘录类型", selection: $filter) {
        ForEach(RSSLibraryEntryFilter.allCases) { option in
          Text(option.title).tag(option)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .accessibilityLabel("摘录类型筛选")
      .accessibilityIdentifier("rss-basket-type-filter")
    }
  }
}
