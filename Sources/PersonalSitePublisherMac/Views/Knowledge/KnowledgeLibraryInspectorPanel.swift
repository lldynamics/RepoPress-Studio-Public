import PublishingWorkbenchCore
import SwiftUI

/// Actions that operate on the currently selected library item. Keeping these
/// beside the inspector makes it clear that they act on the selected detail,
/// while the sidebar remains focused on navigation and selection.
struct KnowledgeLibraryInsertionActions: View {
  let store: WorkbenchStore
  @ObservedObject var knowledge: KnowledgeStore
  let document: KnowledgeDocument
  let activeSearchResult: KnowledgeSearchResult?
  @State private var isInsertingImage = false

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Text("插入到当前文章")
        .font(.workbenchBody.weight(.semibold))

      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        if document.kind == .image {
          Button {
            isInsertingImage = true
            Task { @MainActor in
              defer { isInsertingImage = false }
              _ = await KnowledgeArticleInsertionService.insertImage(
                document: document,
                selectedResult: activeSearchResult,
                knowledge: knowledge,
                into: store
              )
            }
          } label: {
            Label(
              isInsertingImage ? String(localized: "正在插入图片") : String(localized: "插入图片"),
              systemImage: isInsertingImage ? "hourglass" : "photo.badge.plus"
            )
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .workbenchProminentActionStyle()
          .disabled(isInsertingImage || knowledge.isBusy)
          .help("将资料库托管副本复制到当前文章附件后插入")
          .accessibilityIdentifier("knowledge-insert-current-image")
        } else {
          Button {
            _ = KnowledgeArticleInsertionService.insertCurrentArticle(
              document: document,
              text: knowledge.selectedDocumentText,
              into: store
            )
          } label: {
            Label("插入当前文章", systemImage: "text.insert")
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .workbenchProminentActionStyle()
          .disabled(
            knowledge.selectedDocumentText.trimmedForPublishing.isEmpty || knowledge.isBusy
          )
          .help("将当前资料正文插入正在编辑的文章")
          .accessibilityIdentifier("knowledge-insert-current-article")
        }

        Button {
          _ = KnowledgeArticleInsertionService.insertCitation(
            document: document,
            selectedResult: activeSearchResult,
            fallbackText: knowledge.selectedDocumentText,
            into: store
          )
        } label: {
          Label("插入引用", systemImage: "quote.opening")
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .disabled(knowledge.selectedDocumentText.trimmedForPublishing.isEmpty || knowledge.isBusy)
        .help("将当前选中片段作为引用插入正在编辑的文章")
        .accessibilityIdentifier("knowledge-insert-citation")
      }
      .controlSize(.regular)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("将当前资料插入文章")
    .accessibilityIdentifier("knowledge-library-insertion-actions")
  }
}

struct KnowledgeLibraryInspectorPanel: View {
  let store: WorkbenchStore
  @ObservedObject var knowledge: KnowledgeStore
  let document: KnowledgeDocument
  let activeSearchResult: KnowledgeSearchResult?
  let onEditMetadata: () -> Void
  let onAddAnnotation: () -> Void
  let onAnnotateSearchHit: () -> Void
  let onEditAnnotation: (KnowledgeAnnotation) -> Void
  let onDeleteAnnotation: (UUID) -> Void
  let onOpenSourceHistory: () -> Void
  let onReportContentIssue: () -> Void

  @State private var showsInsights = true
  @State private var showsRelatedContent = true
  @State private var showsQualityActions = false
  @State private var showsAllRelatedContent = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 8) {
          Label("资料详情栏", systemImage: "sidebar.trailing")
            .font(.workbenchHeadline)
          Spacer()
          Button(action: onEditMetadata) {
            Image(systemName: "pencil")
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
          .help("编辑元数据")
          .accessibilityLabel("编辑资料元数据")
        }

        KnowledgeLibraryInsertionActions(
          store: store,
          knowledge: knowledge,
          document: document,
          activeSearchResult: activeSearchResult
        )

        KnowledgeLibraryIndexStatusView(knowledge: knowledge, document: document)
          .id(document.currentRevisionID)

        Divider()

        VStack(alignment: .leading, spacing: 8) {
          Button(action: onAddAnnotation) {
            Label("添加资料笔记", systemImage: "note.text.badge.plus")
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          if activeSearchResult != nil {
            Button(action: onAnnotateSearchHit) {
              Label("标注当前搜索命中", systemImage: "highlighter")
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
        .controlSize(.regular)

        Divider()

        DisclosureGroup(isExpanded: $showsInsights) {
          KnowledgeDocumentInsightsSection(
            annotations: knowledge.annotations,
            backlinkGroups: knowledge.backlinkGroups,
            onAddAnnotation: onAddAnnotation,
            onEditAnnotation: onEditAnnotation,
            onDeleteAnnotation: onDeleteAnnotation,
            showsHeader: false
          )
          .padding(.top, WorkbenchSpacing.control)
        } label: {
          Label(
            "标注与反向链接（\(knowledge.annotations.count + knowledge.backlinkGroups.count)）",
            systemImage: "link.badge.plus"
          )
          .font(.workbenchBody.weight(.semibold))
        }

        Divider()

        DisclosureGroup(isExpanded: $showsRelatedContent) {
          KnowledgeRelatedChaptersSection(
            knowledge: knowledge,
            showsHeader: false,
            maximumVisibleRecommendations: showsAllRelatedContent ? nil : 3
          )
          .padding(.top, WorkbenchSpacing.control)
          if knowledge.relatedChapters.count > 3 {
            Button(
              showsAllRelatedContent
                ? String(localized: "收起相关内容")
                : String(
                  format: String(localized: "显示全部 %lld 条"),
                  knowledge.relatedChapters.count
                )
            ) {
              showsAllRelatedContent.toggle()
            }
            .buttonStyle(.link)
            .padding(.top, WorkbenchSpacing.tight)
          }
        } label: {
          HStack {
            Label(relatedTitle, systemImage: "point.3.connected.trianglepath.dotted")
              .font(.workbenchBody.weight(.semibold))
            Spacer()
            if knowledge.isLoadingRelatedChapters {
              ProgressView()
                .controlSize(.small)
                .accessibilityLabel("正在查找\(relatedTitle)")
            } else {
              Text("\(knowledge.relatedChapters.count)")
                .font(.workbenchMetadata.monospacedDigit())
                .foregroundStyle(.workbenchSecondary)
            }
          }
        }

        Divider()

        DisclosureGroup(isExpanded: $showsQualityActions) {
          VStack(alignment: .leading, spacing: 9) {
            if document.kind == .webpage {
              Text("如果正文缺失、混入导航、订阅或网页页脚，可以先比较当前正文与重新净化结果，再决定是否创建新版本。")
                .font(.workbenchSupporting)
                .foregroundStyle(.workbenchSecondary)
              Button("正文质量有问题？") {
                onReportContentIssue()
              }
              .disabled(knowledge.isBusy)
            } else {
              Text("可以查看来源更新和历史版本；已有版本不会被静默覆盖。")
                .font(.workbenchSupporting)
                .foregroundStyle(.workbenchSecondary)
            }
            Button("来源更新与版本历史…", action: onOpenSourceHistory)
              .buttonStyle(.link)
          }
          .padding(.top, WorkbenchSpacing.control)
        } label: {
          Label("正文质量与版本", systemImage: "checkmark.shield")
            .font(.workbenchBody.weight(.semibold))
        }
      }
      .padding(WorkbenchSpacing.content)
      .frame(maxWidth: .infinity, alignment: .topLeading)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("knowledge-library-inspector")
    }
    .onChange(of: document.id) { _, _ in
      showsAllRelatedContent = false
    }
  }

  private var relatedTitle: String {
    document.kind == .book ? "相关章节" : "相关内容"
  }
}

struct KnowledgeLibraryMetadataSummaryView: View {
  let document: KnowledgeDocument
  let folderName: String?
  let readingStats: String
  @Binding var isExpanded: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.card) {
        Label(
          folderName ?? String(localized: "未分类"),
          systemImage: folderName == nil ? "tray" : "folder"
        )
        Text("·").foregroundStyle(.workbenchSecondary)
        Text(readingStats)
        if !document.tags.isEmpty {
          Text("·").foregroundStyle(.workbenchSecondary)
          Label(document.tags.joined(separator: "、"), systemImage: "tag").lineLimit(1)
        }
        Spacer(minLength: WorkbenchSpacing.control)
        Button {
          isExpanded.toggle()
        } label: {
          Label(
            isExpanded ? String(localized: "收起详情") : String(localized: "详情"),
            systemImage: isExpanded ? "chevron.up" : "chevron.down"
          )
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .accessibilityIdentifier("knowledge-library-metadata-toggle")
      }
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)

      if isExpanded {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          Label(
            "添加于 \(document.importedAt.formatted(date: .abbreviated, time: .shortened))",
            systemImage: "calendar.badge.plus"
          )
          if !document.authors.isEmpty {
            Label(document.authors.joined(separator: "、"), systemImage: "person")
          }
          if let sourceURL = document.sourceURL {
            if sourceURL.isFileURL {
              Label(document.sourceName, systemImage: "link").textSelection(.enabled)
            } else {
              Button {
                _ = ExternalURLOpener.open(sourceURL)
              } label: {
                Label(sourceURL.absoluteString, systemImage: "link")
              }
              .buttonStyle(WorkbenchFocusRingButtonStyle())
              .foregroundStyle(.tint)
            }
          } else if !document.sourceName.isEmpty {
            Label(document.sourceName, systemImage: "archivebox")
          }
          Label(
            document.allowsLocalSemanticIndex
              ? String(localized: "已建立本地语义索引") : String(localized: "未建立本地语义索引"),
            systemImage: document.allowsLocalSemanticIndex
              ? "point.3.connected.trianglepath.dotted" : "slash.circle"
          )
          .foregroundStyle(
            document.allowsLocalSemanticIndex ? Color.primary : WorkbenchTheme.secondaryText
          )
          Label(
            document.kind == .image
              ? (document.allowsRemoteAIUse
                ? String(localized: "允许发送识别文字给远程 AI")
                : String(localized: "禁止发送识别文字给远程 AI"))
              : (document.allowsRemoteAIUse
                ? String(localized: "允许发送给远程 AI")
                : String(localized: "禁止发送给远程 AI")),
            systemImage: document.allowsRemoteAIUse ? "arrow.up.shield" : "hand.raised"
          )
          .foregroundStyle(
            document.allowsRemoteAIUse ? Color.primary : WorkbenchTheme.secondaryText
          )
        }
        .font(.workbenchSupporting)
        .padding(.top, WorkbenchSpacing.tight)
      }
    }
  }
}
