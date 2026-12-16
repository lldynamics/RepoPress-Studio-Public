import AppKit
import PublishingWorkbenchCore
import SwiftUI

struct LocalArticleRecommendationSection: View {
  let draft: ArticleDraft
  let store: WorkbenchStore
  @State private var isExpanded = false

  var body: some View {
    if ArticleLinkRecommendation.supports(draft, in: store.activeProfile) {
      InspectorDisclosureSection("关联文章", isExpanded: $isExpanded) {
        if isExpanded {
          LocalArticleRecommendations(store: store, sourceID: draft.id)
        }
      }
      .accessibilityIdentifier("article-link-recommendations")
    }
  }
}

private struct LocalArticleRecommendations: View {
  private let store: WorkbenchStore
  @StateObject private var controller: ArticleLinkRecommendationController
  @Environment(\.workspaceWindowSession) private var windowSession
  @State private var copiedID: UUID?
  @State private var copyFailed = false

  init(store: WorkbenchStore, sourceID: UUID) {
    self.store = store
    _controller = StateObject(
      wrappedValue: ArticleLinkRecommendationController(store: store, sourceID: sourceID))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      if let suggestions = controller.suggestions {
        if suggestions.isEmpty {
          Text("暂无合适的已发布文章。可添加标签或分类，或在正文中提及其他文章的标题。")
            .foregroundStyle(.workbenchSecondary)
            .fixedSize(horizontal: false, vertical: true)
        } else {
          ForEach(suggestions) { item in
            recommendation(item)
          }
          if copyFailed {
            Text("无法复制链接，请重试。")
              .foregroundStyle(.workbenchSecondary)
          }
        }
      } else {
        ProgressView("正在查找关联文章…")
          .controlSize(.small)
      }
    }
    .font(.workbenchMetadata)
    .task(id: controller.revision) {
      copiedID = nil
      copyFailed = false
      do {
        try await Task.sleep(for: .milliseconds(250))
        await controller.refresh()
      } catch {}
    }
  }

  private func recommendation(_ item: ArticleLinkRecommendation) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: item.title)
        .font(.workbenchMetadata.weight(.semibold))
        .workbenchTruncatedTitle(item.title)
      Text(verbatim: item.destination)
        .font(.workbenchMetadata.monospaced())
        .foregroundStyle(.workbenchSecondary)
        .workbenchTruncatedIdentity(item.destination)
      if !item.sharedLabels.isEmpty {
        Label {
          Text("共同标签或分类「\(item.sharedLabels.joined(separator: "、"))」")
        } icon: {
          Image(systemName: "tag")
        }
        .foregroundStyle(.workbenchSecondary)
        .lineLimit(2)
      }
      if let name = item.mentionedName {
        Label {
          Text("正文提及「\(name)」")
        } icon: {
          Image(systemName: "text.quote")
        }
        .foregroundStyle(.workbenchSecondary)
        .lineLimit(2)
      }
      ViewThatFits(in: .horizontal) {
        HStack { actions(for: item) }
        VStack(alignment: .leading) { actions(for: item) }
      }
      .controlSize(.small)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(WorkbenchSpacing.control)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
  }

  @ViewBuilder
  private func actions(for item: ArticleLinkRecommendation) -> some View {
    Button {
      guard let current = validated(item) else { return }
      let pasteboard = NSPasteboard.general
      pasteboard.clearContents()
      copyFailed = !pasteboard.setString(current.markdownLink, forType: .string)
      copiedID = copyFailed ? nil : current.id
    } label: {
      if copiedID == item.id {
        Label("已复制链接", systemImage: "checkmark")
      } else {
        Label("复制 Markdown 链接", systemImage: "doc.on.doc")
      }
    }
    .accessibilityIdentifier("article-recommendation-copy-\(item.id.uuidString)")
    Button {
      guard let current = validated(item) else { return }
      if let windowSession {
        windowSession.selectDraft(current.id, activateSharedDraft: store.publishing.selectDraft)
      } else {
        store.publishing.selectDraft(current.id)
      }
    } label: {
      Label("打开目标", systemImage: "arrow.forward.circle")
    }
    .accessibilityIdentifier("article-recommendation-open-\(item.id.uuidString)")
  }

  private func validated(_ item: ArticleLinkRecommendation) -> ArticleLinkRecommendation? {
    let selectedID = windowSession.map(\.selectedDraftID) ?? store.selectedDraftID
    return controller.validatedSuggestion(item, selectedDraftID: selectedID)
  }
}
