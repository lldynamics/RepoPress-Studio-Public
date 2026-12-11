import Foundation
import PublishingWorkbenchCore
import SwiftUI

/// A local-only bridge between the live Markdown buffer and the knowledge
/// library, presented in the article Inspector without opening the AI assistant.
struct KnowledgeContextRecommendationCard: View {
  let draft: ArticleDraft
  let store: WorkbenchStore
  let onOpenSource: (KnowledgeSearchResult) -> Void
  let onSearch: (String) -> Void
  @ObservedObject private var knowledge: KnowledgeStore
  @StateObject private var queryCoordinator: KnowledgeContextQueryRefreshCoordinator
  @StateObject private var presentationCoordinator = KnowledgeContextPresentationCoordinator()
  @State private var recommendations: [KnowledgeSearchResult] = []
  @State private var dismissedDocumentIDsByQuery: [String: Set<UUID>] = [:]
  @State private var expandedDocumentIDs = Set<UUID>()
  @State private var isPossibleRecommendationsExpanded = false
  @State private var isLoading = false
  @State private var errorMessage: String?

  init(
    draft: ArticleDraft,
    store: WorkbenchStore,
    onOpenSource: @escaping (KnowledgeSearchResult) -> Void = { _ in },
    onSearch: @escaping (String) -> Void = { _ in }
  ) {
    self.draft = draft
    self.store = store
    self.onOpenSource = onOpenSource
    self.onSearch = onSearch
    _knowledge = ObservedObject(wrappedValue: store.knowledge)
    _queryCoordinator = StateObject(
      wrappedValue: KnowledgeContextQueryRefreshCoordinator(
        draft: draft,
        store: store
      )
    )
  }

  private func feedbackScope(for query: String) -> String {
    draft.id.uuidString + "\u{0}" + query
  }

  private var hasLocalSources: Bool {
    knowledge.documents.contains {
      !$0.isArchived && $0.allowsLocalSemanticIndex
    }
  }

  var body: some View {
    let currentQuery = queryCoordinator.query
    let currentMetadata = KnowledgeContextQueryMetadata(draft: draft)
    let dismissedDocumentIDs = dismissedDocumentIDsByQuery[feedbackScope(for: currentQuery)] ?? []
    let presentationInput = KnowledgeContextRecommendationPresentationInput(
      query: currentQuery,
      results: recommendations,
      excludingDocumentIDs: dismissedDocumentIDs
    )
    let presentationSnapshot = presentationCoordinator.snapshot
    let hasCurrentPresentation = presentationSnapshot?.query == currentQuery
    let recommendationGroups =
      hasCurrentPresentation
      ? presentationSnapshot?.groups ?? .empty
      : .empty
    let semanticRecommendationCount =
      hasCurrentPresentation
      ? presentationSnapshot?.semanticRecommendationCount ?? 0
      : 0
    VStack(alignment: .leading, spacing: 9) {
      header(query: currentQuery, semanticRecommendationCount: semanticRecommendationCount)

      if currentQuery.isEmpty {
        Text("写入标题、摘要或正文后，这里会自动关联本地资料。")
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
      } else if !hasCurrentPresentation || (isLoading && recommendations.isEmpty) {
        HStack(spacing: 8) {
          ProgressView()
            .controlSize(.small)
          Text("正在查找相关网页、摘录和参考代码…")
            .font(.workbenchSupporting)
            .foregroundStyle(.workbenchSecondary)
        }
      } else if recommendationGroups.strong.isEmpty && recommendationGroups.possible.isEmpty {
        emptyState
      } else {
        if let presentationSnapshot {
          ForEach(recommendationGroups.strong) { card in
            recommendationCard(card, query: currentQuery, snapshot: presentationSnapshot)
          }
        }
        if !recommendationGroups.possible.isEmpty {
          DisclosureGroup(
            String(localized: "可能相关（\(recommendationGroups.possible.count)）"),
            isExpanded: $isPossibleRecommendationsExpanded
          ) {
            VStack(alignment: .leading, spacing: 8) {
              if let presentationSnapshot {
                ForEach(recommendationGroups.possible) { card in
                  recommendationCard(card, query: currentQuery, snapshot: presentationSnapshot)
                }
              }
            }
            .padding(.top, WorkbenchSpacing.tight)
          }
          .font(.workbenchMetadata)
        }
        let additionalCount = recommendationGroups.strong.reduce(0) {
          $0 + $1.additionalResults.count
        }
        if additionalCount > 0 {
          Text(String(localized: "另有 \(additionalCount) 个同源相关片段，可在资料库中查看全部结果。"))
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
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
    .accessibilityIdentifier("knowledge-context-recommendation-card")
    .task(id: currentQuery) {
      await loadRecommendations(for: currentQuery)
    }
    .task(id: presentationInput) {
      presentationCoordinator.update(with: presentationInput)
    }
    .onChange(of: currentMetadata) { _, metadata in
      queryCoordinator.updateMetadata(metadata)
    }
  }

  private func header(query: String, semanticRecommendationCount: Int) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 7) {
      Label("上下文知识建议", systemImage: "books.vertical")
        .font(.workbenchCardTitle)

      Spacer(minLength: 6)

      if !query.isEmpty {
        Button(String(localized: "查看全部结果")) {
          onSearch(query)
        }
        .buttonStyle(.borderless)
        .font(.workbenchMetadata)
        .help(String(localized: "在资料库中用当前上下文检索查看全部片段。"))
        .accessibilityLabel(String(localized: "查看资料库全部结果"))
        .accessibilityHint(String(localized: "打开资料库，并保留当前文章上下文作为检索词。"))
      }

      if isLoading {
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel("正在更新资料库推荐")
      } else if semanticRecommendationCount > 0 {
        Text("本机语义 \(semanticRecommendationCount)")
          .font(.workbenchMetadata.weight(.medium))
          .foregroundStyle(WorkbenchTheme.info)
      } else {
        Text("自动")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("上下文知识建议")
  }

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: 5) {
      if let errorMessage {
        Label("资料库推荐暂时不可用", systemImage: "exclamationmark.triangle")
          .font(.workbenchSupporting.weight(.medium))
        Text(errorMessage)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      } else {
        Label(
          hasLocalSources ? "暂时没有足够相关的资料" : "还没有可用于本地关联的资料",
          systemImage: hasLocalSources ? "magnifyingglass" : "point.3.connected.trianglepath.dotted"
        )
        .font(.workbenchSupporting.weight(.medium))
        Text(
          hasLocalSources
            ? "继续写几句正文，或在资料库中导入网页、Markdown、PDF 和摘录。"
            : "在资料库中开启本地语义索引后，推荐会留在本机运行。"
        )
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      }
    }
  }

  private func recommendationCard(
    _ card: KnowledgeContextRecommendationPresentation,
    query: String,
    snapshot: KnowledgeContextRecommendationPresentationSnapshot
  ) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      recommendationRow(
        card.primaryResult,
        hit: snapshot.hitsByResultID[card.primaryResult.id]!,
        reason: card.reason
      )

      if !card.additionalResults.isEmpty {
        DisclosureGroup(
          String(localized: "另外 \(card.additionalResults.count) 个片段"),
          isExpanded: Binding(
            get: { expandedDocumentIDs.contains(card.document.id) },
            set: { isExpanded in
              if isExpanded {
                expandedDocumentIDs.insert(card.document.id)
              } else {
                expandedDocumentIDs.remove(card.document.id)
              }
            }
          )
        ) {
          VStack(alignment: .leading, spacing: 7) {
            ForEach(card.additionalResults) { result in
              recommendationRow(
                result,
                hit: snapshot.hitsByResultID[result.id]!,
                reason: nil
              )
            }
          }
          .padding(.top, WorkbenchSpacing.tight)
        }
        .font(.workbenchMetadata)
      }

      HStack {
        Spacer()
        Button(String(localized: "不相关")) {
          dismiss(card.document.id, for: query)
        }
        .buttonStyle(.borderless)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .help(String(localized: "只隐藏本次查询中的这份资料，不会影响其他文章或查询。"))
      }
    }
    .padding(WorkbenchSpacing.control)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.card, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .accessibilityElement(children: .contain)
    .accessibilityLabel(String(localized: "\(card.document.title)。推荐原因：\(card.reason)"))
  }

  private func recommendationRow(
    _ result: KnowledgeSearchResult,
    hit: KnowledgeSearchHitPresentation,
    reason: String?
  ) -> some View {
    return VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: result.document.kind.systemImage)
          .foregroundStyle(.workbenchSecondary)
          .accessibilityHidden(true)
        Text(result.document.title)
          .font(.workbenchItemTitle)
          .workbenchTruncatedTitle(result.document.title)
        Spacer(minLength: 4)
        Text(sourceKindTitle(for: result))
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      if let reason {
        Label(reason, systemImage: "text.magnifyingglass")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      KnowledgeHighlightedText(text: hit.snippet, terms: hit.highlightTerms)
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .lineLimit(3)

      HStack(spacing: 6) {
        if result.signals.contains(.semantic) {
          Text("语义")
            .font(.workbenchMetadata.weight(.medium))
            .foregroundStyle(.workbenchSecondary)
            .padding(.horizontal, WorkbenchSpacing.icon)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.06), in: Capsule())
        }
        if let location = hit.locationLabel {
          Text(location)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
        }
        Spacer(minLength: 0)
      }

      HStack(spacing: 6) {
        Button {
          onOpenSource(result)
        } label: {
          Label("查看来源", systemImage: "arrow.up.right.square")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(String(localized: "在资料库中打开并定位这个来源片段。"))
        .accessibilityLabel(String(localized: "查看来源：\(result.document.title)"))
        .accessibilityHint(String(localized: "打开资料库并跳转到当前推荐片段。"))

        Button {
          insert(result, style: .blockquote)
        } label: {
          Label("引用块", systemImage: "quote.opening")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        Button {
          insert(result, style: .footnote)
        } label: {
          Label("脚注参考", systemImage: "text.badge.star")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        Image(systemName: "hand.draw")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .help("拖入正文将插入引用块")
          .accessibilityLabel("拖入正文插入引用块")
          .onDrag {
            KnowledgeArticleInsertionService.dragProvider(
              document: result.document,
              selectedResult: result,
              fallbackText: result.chunk.content
            )
          }
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(result.document.title)，\(sourceKindTitle(for: result))。\(hit.snippet)")
  }

  private func sourceKindTitle(for result: KnowledgeSearchResult) -> String {
    if result.chunk.content.contains("```")
      || result.chunk.content.contains("func ")
      || result.chunk.content.contains("import ")
    {
      return "参考代码"
    }
    if result.document.kind == .note {
      return "摘录笔记"
    }
    return result.document.kind.localizedDisplayName
  }

  private func insert(
    _ result: KnowledgeSearchResult,
    style: KnowledgeArticleInsertionStyle
  ) {
    _ = KnowledgeArticleInsertionService.insertCitation(
      document: result.document,
      selectedResult: result,
      fallbackText: result.chunk.content,
      style: style,
      into: store
    )
  }

  private func dismiss(_ documentID: UUID, for query: String) {
    dismissedDocumentIDsByQuery[feedbackScope(for: query), default: []].insert(documentID)
    expandedDocumentIDs.remove(documentID)
  }

  private func loadRecommendations(for query: String) async {
    guard !query.trimmedForPublishing.isEmpty else {
      recommendations = []
      errorMessage = nil
      isLoading = false
      return
    }

    isLoading = true
    do {
      let results = try await knowledge.contextRecommendations(query: query, limit: 12)
      guard !Task.isCancelled else { return }
      recommendations = results
      errorMessage = nil
      isLoading = false
    } catch is CancellationError {
      return
    } catch {
      guard !Task.isCancelled else { return }
      recommendations = []
      errorMessage = error.localizedDescription
      isLoading = false
    }
  }
}
