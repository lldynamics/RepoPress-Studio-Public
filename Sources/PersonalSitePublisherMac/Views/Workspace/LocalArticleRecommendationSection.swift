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

struct EditorialPlanningSection: View {
  @Binding var draft: ArticleDraft
  let store: WorkbenchStore
  @Environment(\.workspaceWindowSession) private var windowSession
  @State private var copied: Bool?
  @State private var permissionMissing = false

  var body: some View {
    InspectorSection("系列与复查") {
      let allowsSeriesLinks = ArticleLinkRecommendation.supports(draft, in: store.activeProfile)
      if allowsSeriesLinks
        || (draft.isGeneralDraft && !draft.isPrivate && draft.softwareGuideID == nil)
      {
        TextField(
          "系列名称",
          text: Binding(
            get: { draft.seriesName ?? "" },
            set: { value in
              let name: String? = value.isEmpty ? nil : value
              guard name != draft.seriesName else { return }
              var updated = draft
              updated.seriesName = name
              updated.seriesPosition = nil
              draft = updated
            }
          )
        )
        .accessibilityLabel("系列名称")
        .onChange(of: draft.seriesName) { copied = nil }
        if allowsSeriesLinks, let name = draft.seriesName,
          !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          let articles = EditorialPlanning.series(
            for: draft,
            among: store.drafts.filter {
              !store.privateContentDisplay(for: $0).isMasked
            }, profile: store.activeProfile)
          Stepper(
            "系列序号 \(draft.seriesPosition ?? 1)",
            value: Binding(
              get: { draft.seriesPosition ?? 1 },
              set: {
                draft.seriesPosition = $0
                copied = nil
              }
            ), in: 1...9999)
          if let index = articles.firstIndex(where: { $0.id == draft.id }) {
            if index > 0 { jump(String(localized: "上一篇"), to: articles[index - 1]) }
            if index + 1 < articles.count {
              jump(String(localized: "下一篇"), to: articles[index + 1])
            }
          }
          let directory = EditorialPlanning.directory(articles, profile: store.activeProfile)
          Button("复制已发布篇目目录") {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(directory, forType: .string)
          }.disabled(directory.isEmpty)
          if let copied {
            if copied { Text("已复制 Markdown 目录") } else { Text("无法复制链接，请重试。") }
          }
        }
        Divider()
      }
      if let due = draft.reviewDueAt {
        DatePicker(
          "下次复查",
          selection: Binding(get: { draft.reviewDueAt ?? due }, set: { draft.reviewDueAt = $0 }),
          displayedComponents: .date)
        if due <= Date() { Label("已到复查日期", systemImage: "clock") }
        Button("完成复查并顺延") { schedule(draft.reviewIntervalDays ?? 30) }
        Button("取消复查提醒") {
          draft.reviewDueAt = nil
          draft.reviewIntervalDays = nil
          permissionMissing = false
        }
      }
      Menu("设置复查周期") {
        ForEach([7, 30, 90, 180], id: \.self) { days in
          Button("\(days) 天后复查") { schedule(days) }
        }
      }
      if permissionMissing {
        Text("已记录日期，系统通知未开启。").foregroundStyle(.workbenchSecondary)
      }
    }
    .controlSize(.small)
    .accessibilityIdentifier("article-editorial-planning")
  }

  private func jump(_ title: String, to target: ArticleDraft) -> some View {
    Button {
      guard let latest = store.draft(for: target.id),
        !store.privateContentDisplay(for: latest).isMasked,
        ArticleLinkRecommendation.supports(latest, in: store.activeProfile)
      else { return }
      if let windowSession {
        windowSession.selectDraft(target.id, activateSharedDraft: store.publishing.selectDraft)
      } else {
        store.publishing.selectDraft(target.id)
      }
    } label: {
      HStack {
        Text(title)
        Text(verbatim: target.title).lineLimit(1)
      }
    }.buttonStyle(.link)
  }

  private func schedule(_ days: Int) {
    let id = draft.id
    guard let due = Calendar.current.date(byAdding: .day, value: days, to: Date()) else { return }
    draft.reviewIntervalDays = days
    draft.reviewDueAt = due
    Task {
      let granted: Bool
      do {
        granted = try await ArticlePublishReminderCoordinator.shared.requestPermission()
      } catch {
        guard draft.id == id, draft.reviewDueAt == due else { return }
        permissionMissing = true
        return
      }
      guard draft.id == id, draft.reviewDueAt == due else { return }
      permissionMissing = !granted
      if granted { ArticlePublishReminderCoordinator.shared.refreshAfterPermissionChange() }
    }
  }
}
