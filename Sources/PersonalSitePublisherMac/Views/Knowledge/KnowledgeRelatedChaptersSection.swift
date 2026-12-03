import AppKit
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

struct KnowledgeRelatedChaptersSection: View {
  @StateObject private var state: KnowledgeRelatedChaptersFeatureFacade
  var showsHeader = true
  var maximumVisibleRecommendations: Int?

  init(
    knowledge: KnowledgeStore,
    showsHeader: Bool = true,
    maximumVisibleRecommendations: Int? = nil
  ) {
    _state = StateObject(
      wrappedValue: KnowledgeRelatedChaptersFeatureFacade(store: knowledge)
    )
    self.showsHeader = showsHeader
    self.maximumVisibleRecommendations = maximumVisibleRecommendations
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if showsHeader {
        HStack {
          Label(sectionTitle, systemImage: "point.3.connected.trianglepath.dotted")
            .font(.workbenchHeadline)
          Spacer()
          if state.isLoading {
            ProgressView()
              .controlSize(.small)
              .accessibilityLabel("正在查找\(sectionTitle)")
          } else if !state.recommendations.isEmpty {
            Text("本地智能推荐")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
        }
      }

      if state.isLoading, state.recommendations.isEmpty {
        Text("正在结合语义、作者、标签和来源计算关联…")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      } else if state.recommendations.isEmpty {
        Text("暂时没有足够相关的其他内容。")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      } else {
        LazyVStack(spacing: 8) {
          ForEach(visibleRecommendations) { recommendation in
            Button {
              state.select(recommendation)
            } label: {
              relatedChapterRow(recommendation)
            }
            .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.card))
            .accessibilityHint("打开并跳转到这个相关章节")
          }
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(sectionTitle)推荐")
  }

  private var sectionTitle: String {
    state.usesChapterTerminology
      ? String(localized: "相关章节")
      : String(localized: "相关内容")
  }

  private var visibleRecommendations: [KnowledgeRelatedChapter] {
    guard let maximumVisibleRecommendations else {
      return state.recommendations
    }
    return Array(state.recommendations.prefix(maximumVisibleRecommendations))
  }

  private func relatedChapterRow(_ recommendation: KnowledgeRelatedChapter) -> some View {
    let excerpt = KnowledgeSearchPresentationService().presentation(
      for: KnowledgeSearchResult(
        document: recommendation.document,
        chunk: recommendation.chunk,
        score: recommendation.score
      ),
      query: "",
      maximumSnippetCharacters: 180
    ).snippet
    return VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .firstTextBaseline) {
        Text(recommendation.document.title)
          .font(.workbenchCardTitle)
          .workbenchTruncatedTitle(recommendation.document.title)
        Spacer()
        let location =
          recommendation.chunk.locator?.nilIfEmpty
          ?? recommendation.chunk.headingPath?.nilIfEmpty
          ?? String(localized: "正文片段")
        Text(location)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .workbenchTruncatedIdentity(location)
      }
      Text(excerpt)
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .lineLimit(2)
        .multilineTextAlignment(.leading)
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: 72, maximum: 120), spacing: 5)],
        alignment: .leading,
        spacing: 5
      ) {
        ForEach(Array(recommendation.reasons.prefix(3)), id: \.self) { reason in
          Text(reason.localizedDisplayName)
            .font(.workbenchMetadata.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(.workbenchSecondary)
            .padding(.horizontal, WorkbenchSpacing.icon)
            .padding(.vertical, 2)
            .background(WorkbenchBackgroundStyle.subtle, in: Capsule())
        }
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.card, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      "\(recommendation.document.title)，"
        + recommendation.reasons.map(\.localizedDisplayName).joined(separator: "、")
        + "。\(excerpt)"
    )
  }
}

struct KnowledgeLibraryLandingEmptyView: View {
  @ObservedObject var knowledge: KnowledgeStore
  let onPresentImport: () -> Void

  var body: some View {
    let activeDocuments = knowledge.documents.filter { !$0.isArchived }
    if let recentDoc = activeDocuments.max(by: { $0.updatedAt < $1.updatedAt }) {
      GuidedEmptyStateView(
        title: "选择或导入资料",
        message: "从左侧列表选择资料阅读与标注，或直接打开最近更新的资料。",
        systemImage: "books.vertical",
        actions: [
          GuidedEmptyStateAction(
            id: "knowledge-open-recent",
            title: "打开最近：\(recentDoc.title)",
            subtitle: "继续查看最近更新的资料",
            systemImage: "clock.arrow.circlepath",
            action: { knowledge.selectDocument(recentDoc.id) }
          ),
          GuidedEmptyStateAction(
            id: "knowledge-import-more",
            title: "导入资料",
            subtitle: "导入图片、网页、Markdown 或 PDF 到本机资料库",
            systemImage: "tray.and.arrow.down",
            action: onPresentImport
          ),
        ]
      )
    } else {
      EmptyStateView(
        title: "资料库",
        message: LocalizedStringKey("导入图片、文章、网页或 PDF，写作和对话时可以按需检索与引用。"),
        systemImage: "books.vertical",
        density: .fullPage,
        actionTitle: "导入资料",
        actionSystemImage: "tray.and.arrow.down",
        action: onPresentImport
      )
    }
  }
}

struct KnowledgeDetailQuickSourceButtons: View {
  let document: KnowledgeDocument
  @State private var didCopyCitation = false

  var body: some View {
    HStack(spacing: WorkbenchSpacing.tight) {
      Button {
        let citation: String
        if let sourceURL = document.sourceURL, !sourceURL.isFileURL {
          citation = "[\(document.title)](\(sourceURL.absoluteString))"
        } else {
          citation = "《\(document.title)》"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(citation, forType: .string)
        didCopyCitation = true
        Task { @MainActor in
          do {
            try await Task.sleep(for: .seconds(1.5))
            didCopyCitation = false
          } catch {}
        }
      } label: {
        Label(
          didCopyCitation ? String(localized: "已复制") : String(localized: "复制引用"),
          systemImage: didCopyCitation ? "checkmark" : "quote.opening"
        )
      }
      .help(String(localized: "复制该资料的标准 Markdown 引用格式"))
      .accessibilityIdentifier("knowledge-library-copy-citation")

      if let sourceURL = document.sourceURL {
        Button {
          if sourceURL.isFileURL {
            NSWorkspace.shared.activateFileViewerSelecting([sourceURL])
          } else {
            ExternalURLOpener.open(sourceURL)
          }
        } label: {
          Label(
            sourceURL.isFileURL ? String(localized: "在访达中显示") : String(localized: "打开来源"),
            systemImage: sourceURL.isFileURL ? "folder" : "safari"
          )
        }
        .help(
          sourceURL.isFileURL
            ? String(localized: "在访达中定位本机源文件")
            : String(localized: "在浏览器打开来源网页")
        )
        .accessibilityIdentifier("knowledge-library-open-source")
      }
    }
  }
}

struct KnowledgeLongDocumentProtectionBanner: View {
  let contentLimitMessage: String
  let sourceURL: URL?

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      Image(systemName: "doc.text.magnifyingglass")
        .font(.workbenchTitle3)
        .foregroundStyle(WorkbenchTheme.info)
      VStack(alignment: .leading, spacing: 3) {
        Text(String(localized: "超长文档阅读保护")).font(.workbenchBody.weight(.semibold))
        Text(contentLimitMessage).font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
      }
      Spacer()
      if let sourceURL {
        Button {
          if sourceURL.isFileURL {
            NSWorkspace.shared.activateFileViewerSelecting([sourceURL])
          } else {
            ExternalURLOpener.open(sourceURL)
          }
        } label: {
          Label(String(localized: "在系统默认应用中打开完整源文件"), systemImage: "arrow.up.forward.app")
        }
        .buttonStyle(.bordered).controlSize(.small)
      }
    }
    .padding(WorkbenchSpacing.card)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .stroke(WorkbenchTheme.info.opacity(0.2), lineWidth: 1)
    }
  }
}
