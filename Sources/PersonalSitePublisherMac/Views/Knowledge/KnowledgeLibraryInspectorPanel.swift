import PublishingKnowledgeCore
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

        HStack(spacing: WorkbenchSpacing.control) {
          Button {
            _ = KnowledgeArticleInsertionService.insertCitation(
              document: document,
              selectedResult: activeSearchResult,
              fallbackText: knowledge.selectedDocumentText,
              style: .blockquote,
              into: store
            )
          } label: {
            Label("插入引用", systemImage: "quote.opening")
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .buttonStyle(.bordered)
          .disabled(knowledge.selectedDocumentText.trimmedForPublishing.isEmpty || knowledge.isBusy)
          .help("将当前选中片段作为引用块插入正在编辑的文章")
          .accessibilityIdentifier("knowledge-insert-citation")

          Button {
            _ = KnowledgeArticleInsertionService.insertCitation(
              document: document,
              selectedResult: activeSearchResult,
              fallbackText: knowledge.selectedDocumentText,
              style: .footnote,
              into: store
            )
          } label: {
            Label("脚注参考", systemImage: "text.badge.star")
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .buttonStyle(.bordered)
          .disabled(knowledge.selectedDocumentText.trimmedForPublishing.isEmpty || knowledge.isBusy)
          .help("将当前资料作为脚注参考插入正在编辑的文章")
          .accessibilityIdentifier("knowledge-insert-footnote")
        }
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
  @State private var showsIndexStatus = false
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

        KnowledgeWritingContextView(store: store)

        KnowledgeCorpusRoleControlView(knowledge: knowledge, document: document)

        KnowledgeLibraryInsertionActions(
          store: store,
          knowledge: knowledge,
          document: document,
          activeSearchResult: activeSearchResult
        )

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
            onOpenBacklinkTarget: openBacklinkTarget,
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

        DisclosureGroup(isExpanded: $showsIndexStatus) {
          KnowledgeLibraryIndexStatusView(knowledge: knowledge, document: document)
            .id(document.currentRevisionID)
            .padding(.top, WorkbenchSpacing.control)
        } label: {
          Label("索引与技术状态", systemImage: "cpu")
            .font(.workbenchBody.weight(.semibold))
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

  private func openBacklinkTarget(_ group: KnowledgeBacklinkGroup) {
    guard group.targetKind == .articleDraft,
      let draftID = UUID(uuidString: group.targetID)
    else { return }
    _ = store.focusDraft(draftID, section: .writing)
  }
}

struct KnowledgeLibraryMetadataSummaryView: View {
  let document: KnowledgeDocument
  let folderName: String?
  let readingStats: String
  @Binding var isExpanded: Bool
  var onSelectTag: ((String) -> Void)? = nil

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
          if let onSelectTag {
            HStack(spacing: 4) {
              ForEach(Array(document.tags.prefix(4)), id: \.self) { tag in
                Button {
                  onSelectTag(tag)
                } label: {
                  Text(verbatim: "#\(tag)")
                    .font(.workbenchMetadata)
                    .padding(.horizontal, WorkbenchSpacing.tight)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(
                  WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge)
                )
                .help("按标签“\(tag)”筛选资料")
                .accessibilityLabel("按标签 \(tag) 筛选")
              }
            }
          } else {
            Label(document.tags.joined(separator: "、"), systemImage: "tag").lineLimit(1)
          }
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

struct KnowledgePDFPageRepairView: View {
  @ObservedObject var knowledge: KnowledgeStore
  let revision: KnowledgeDocumentRevision
  @State private var missing: [Int]?
  @State private var selection = Set<Int>()
  @State private var preview: KnowledgePDFRepairPreview?
  @State private var errorMessage: String?
  @State private var work: Task<Void, Never>?
  @State private var progress: KnowledgeImportProgress?
  @State private var cancelling = false
  @State private var requestID = UUID()
  private static let limit = KnowledgeImportOptions().maximumPDFOCRPageCount

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Label("扫描 PDF 补识别", systemImage: "text.viewfinder")
          .font(.workbenchHeadline)
        Spacer()
        Button("检查未识别页") { start(pages: nil) }
          .disabled(work != nil || knowledge.isBusy)
      }
      if let missing {
        if missing.isEmpty {
          Text("所有页面都已有可检索文字。")
        } else {
          pagePicker(missing)
            .disabled(work != nil || knowledge.isBusy)
        }
      }
      if work != nil {
        HStack {
          ProgressView()
            .controlSize(.small)
          Text(
            KnowledgeImportAnalysisPresentation.detail(progress: progress, isCancelling: cancelling)
          )
          Button("取消") {
            cancelling = true
            work?.cancel()
          }
          .disabled(cancelling)
        }
      }
      if let preview { result(preview) }
      if let errorMessage {
        Label(errorMessage, systemImage: "exclamationmark.triangle")
          .foregroundStyle(WorkbenchTheme.warning)
          .textSelection(.enabled)
      }
    }
    .padding(WorkbenchSpacing.content)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
    )
    .onDisappear { work?.cancel() }
    .accessibilityIdentifier("knowledge-pdf-page-repair")
  }

  private func pagePicker(_ pages: [Int]) -> some View {
    VStack(alignment: .leading) {
      Text("仅在本机识别所选页。空白页也可能出现在列表中。")
        .foregroundStyle(.workbenchSecondary)
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), alignment: .leading)]) {
          ForEach(pages, id: \.self) { page in
            Toggle(
              "第 \(page.formatted()) 页",
              isOn: Binding(
                get: { selection.contains(page) },
                set: { selected in
                  preview = nil
                  if selected { selection.insert(page) } else { selection.remove(page) }
                })
            )
            .disabled(selection.count >= Self.limit && !selection.contains(page))
          }
        }
      }
      .frame(minHeight: 60, maxHeight: 150)
      HStack {
        Button("清除选择") {
          preview = nil
          selection.removeAll()
        }
        Text(
          String(
            format: String(localized: "已选 %@ 页，每次最多 %@ 页"),
            selection.count.formatted(), Self.limit.formatted())
        )
        .font(.workbenchMetadata)
        Spacer()
        Button("识别所选页并预览") { start(pages: selection) }
          .disabled(selection.isEmpty)
      }
    }
  }

  private func result(_ repair: KnowledgePDFRepairPreview) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      if !repair.stillMissing.isEmpty {
        Label("仍未识别的页码", systemImage: "exclamationmark.triangle")
          .foregroundStyle(WorkbenchTheme.warning)
        Text(repair.stillMissing.map(String.init).joined(separator: ", "))
          .textSelection(.enabled)
      }
      ForEach(repair.recovered, id: \.locator) { section in
        DisclosureGroup(section.locator ?? "") {
          Text(section.text).textSelection(.enabled)
        }
      }
      if !repair.recovered.isEmpty {
        Text("只补入识别成功的页面，原始 PDF 和旧版本都会保留。")
        Button("保存为新版本") {
          Task {
            if !(await knowledge.applySourceRefresh(repair.refresh)) {
              errorMessage = knowledge.lastError
            }
          }
        }
        .workbenchProminentActionStyle()
        .disabled(knowledge.isBusy)
      }
    }
  }

  private func start(pages: Set<Int>?) {
    let id = UUID()
    requestID = id
    errorMessage = nil
    progress = nil
    preview = nil
    cancelling = false
    work = Task { @MainActor in
      defer { work = nil }
      do {
        if let pages {
          let result = try await knowledge.previewPDFPageRepair(
            documentID: revision.documentID, revisionID: revision.id, pages: pages
          ) { update in
            Task { @MainActor in
              if requestID == id && work != nil { progress = update }
            }
          }
          try Task.checkCancellation()
          preview = result
        } else {
          let numbers = try await knowledge.missingPDFPages(
            documentID: revision.documentID, revisionID: revision.id)
          try Task.checkCancellation()
          missing = numbers
          selection = Set(numbers.prefix(Self.limit))
        }
      } catch is CancellationError {
        return
      } catch {
        if !Task.isCancelled { errorMessage = error.localizedDescription }
      }
    }
  }
}
