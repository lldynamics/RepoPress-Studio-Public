import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

enum RSSDigestSourceSelectionMode: String, CaseIterable, Identifiable {
  case recentSevenDays
  case starredOnly
  case unreadOnly
  case selectedScope

  var id: String { rawValue }

  var title: String {
    switch self {
    case .recentSevenDays: String(localized: "最近 7 天文章")
    case .starredOnly: String(localized: "稍后阅读文章")
    case .unreadOnly: String(localized: "当前未读文章")
    case .selectedScope: String(localized: "当前侧边栏范围")
    }
  }
}

struct RSSDigestComposerSheet: View {
  @ObservedObject var rssStore: RSSReaderStore
  let workbenchStore: WorkbenchStore
  let selectedScope: RSSArticleScope?

  @Environment(\.dismiss) private var dismiss
  @State private var title: String
  @State private var introduction = ""
  @State private var selectionMode: RSSDigestSourceSelectionMode = .recentSevenDays
  @State private var groupingMode: RSSDigestGroupingMode = .byFeed
  @State private var useAISynthesis = true
  @State private var saveAsGeneralDraft: Bool
  @State private var selectedProfileID: UUID?
  @State private var maximumArticleCount = 20
  @State private var showsMatchedPreview = false
  @State private var isGenerating = false
  @State private var errorMessage: String?

  init(
    rssStore: RSSReaderStore,
    workbenchStore: WorkbenchStore,
    selectedScope: RSSArticleScope?
  ) {
    self.rssStore = rssStore
    self.workbenchStore = workbenchStore
    self.selectedScope = selectedScope
    let dateText = Date().formatted(date: .abbreviated, time: .omitted)
    self._title = State(initialValue: String(localized: "RSS 精选周报（\(dateText)）"))
    self._saveAsGeneralDraft = State(initialValue: workbenchStore.profiles.isEmpty)
    self._selectedProfileID = State(
      initialValue: workbenchStore.profiles.first { $0.id == workbenchStore.activeProfileID }?.id
        ?? workbenchStore.profiles.first?.id
    )
  }

  private var matchingHeaders: [RSSArticleHeader] {
    Self.matchingHeaders(
      from: rssStore,
      mode: selectionMode,
      selectedScope: selectedScope,
      limit: maximumArticleCount
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        Text("生成 RSS AI 日报 / 周报草稿")
          .font(.workbenchHeadline)
        Text("汇总已订阅文章与高亮笔记，一键生成可直接编辑发布的 Markdown 草稿。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      Form {
        Section("文章来源") {
          Picker("汇总范围", selection: $selectionMode) {
            ForEach(RSSDigestSourceSelectionMode.allCases) { mode in
              Text(mode.title).tag(mode)
            }
          }
          .accessibilityIdentifier("rss-digest-selection-mode")

          Stepper(
            "最多收录文章数：\(maximumArticleCount) 篇（当前匹配 \(matchingHeaders.count) 篇）",
            value: $maximumArticleCount,
            in: 5...50,
            step: 5
          )
          .accessibilityIdentifier("rss-digest-max-count")

          if matchingHeaders.isEmpty {
            Text("当前汇总范围下没有匹配的文章，请切换汇总范围或先刷新订阅源。")
              .font(.workbenchMetadata)
              .foregroundStyle(WorkbenchTheme.warning)
          } else {
            let matchedCountText = matchingHeaders.count.formatted()
            let feedsByID = Dictionary(uniqueKeysWithValues: rssStore.feeds.map { ($0.id, $0) })
            DisclosureGroup(
              "预览将收录的 \(matchedCountText) 篇文章",
              isExpanded: $showsMatchedPreview
            ) {
              VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
                ForEach(matchingHeaders) { header in
                  HStack(spacing: WorkbenchSpacing.control) {
                    Text(header.title.nilIfEmpty ?? String(localized: "未命名文章"))
                      .font(.workbenchMetadata.weight(.medium))
                      .lineLimit(1)
                    Spacer()
                    Text(feedsByID[header.feedID]?.displayTitle ?? "RSS")
                      .font(.workbenchMetadata)
                      .foregroundStyle(.workbenchSecondary)
                      .lineLimit(1)
                  }
                }
              }
              .padding(.top, WorkbenchSpacing.tight)
            }
            .accessibilityIdentifier("rss-digest-matched-preview")
          }
        }

        Section("草稿设置") {
          TextField(String(localized: "草稿标题"), text: $title)
            .accessibilityLabel("RSS 日报草稿标题")
            .accessibilityIdentifier("rss-digest-title")

          TextField(String(localized: "导语或本期聚焦主题（可选）"), text: $introduction)
            .accessibilityLabel("RSS 日报导语或主题")
            .accessibilityIdentifier("rss-digest-intro")

          Picker("分组方式", selection: $groupingMode) {
            Text("按订阅源分组").tag(RSSDigestGroupingMode.byFeed)
            Text("按主题标签分组").tag(RSSDigestGroupingMode.byTag)
            Text("按时间平铺列表").tag(RSSDigestGroupingMode.flat)
          }
          .accessibilityIdentifier("rss-digest-grouping-mode")

          Toggle("使用当前 AI 服务提炼要点并生成导语", isOn: $useAISynthesis)
            .accessibilityIdentifier("rss-digest-use-ai")

          if !workbenchStore.profiles.isEmpty {
            Toggle("保存为通用草稿（暂不绑定具体站点）", isOn: $saveAsGeneralDraft)
              .accessibilityIdentifier("rss-digest-general-toggle")
            if !saveAsGeneralDraft {
              Picker("目标站点", selection: $selectedProfileID) {
                ForEach(workbenchStore.profiles) { profile in
                  Text(profile.name).tag(Optional(profile.id))
                }
              }
              .accessibilityIdentifier("rss-digest-profile-picker")
            }
          }
        }
      }
      .formStyle(.grouped)

      if let errorMessage {
        AccessibleStatusMessage(message: errorMessage, severity: .error)
      }

      HStack {
        Spacer()
        Button("取消") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("rss-digest-cancel")
        Button(isGenerating ? "正在生成…" : "生成汇总草稿") {
          generateDigest()
        }
        .workbenchProminentActionStyle()
        .disabled(isGenerating || matchingHeaders.isEmpty)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("rss-digest-generate")
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(minWidth: 520, minHeight: 490)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-digest-composer-sheet")
  }

  private func generateDigest() {
    guard !isGenerating else { return }
    isGenerating = true
    errorMessage = nil
    let headers = matchingHeaders
    let feedsByID = Dictionary(uniqueKeysWithValues: rssStore.feeds.map { ($0.id, $0) })
    let targetProfile = workbenchStore.profiles.first { $0.id == selectedProfileID }
    let requestTitle = title
    let requestIntro = introduction
    let groupMode = groupingMode
    let aiEnabled = useAISynthesis
    let asGeneral = saveAsGeneralDraft

    Task { @MainActor in
      defer { isGenerating = false }
      do {
        var sourceItems: [RSSDigestSourceItem] = []
        for header in headers {
          guard let article = try await rssStore.loadArticle(id: header.id) else { continue }
          sourceItems.append(
            RSSDigestSourceItem(
              article: article,
              feedTitle: feedsByID[article.feedID]?.displayTitle ?? "RSS",
              excerpt: RSSArticleWorkflow.excerpt(for: article),
              highlights: rssStore.highlights(for: article.id),
              aiSummary: rssStore.aiSummary(for: article.id)
            )
          )
        }
        let request = RSSDigestGenerationRequest(
          title: requestTitle,
          introduction: requestIntro,
          groupingMode: groupMode,
          items: sourceItems,
          useAISynthesis: aiEnabled,
          targetProfile: asGeneral ? nil : targetProfile,
          saveAsGeneralDraft: asGeneral || targetProfile == nil
        )
        _ = try await workbenchStore.createDraftFromRSSDigest(
          request,
          selectCreatedDraft: true
        )
        dismiss()
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  static func matchingHeaders(
    from store: RSSReaderStore,
    mode: RSSDigestSourceSelectionMode,
    selectedScope: RSSArticleScope?,
    limit: Int,
    now: Date = Date()
  ) -> [RSSArticleHeader] {
    let base: [RSSArticleHeader]
    switch mode {
    case .recentSevenDays:
      let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
      base = store.articleHeaders(for: .all).filter {
        ($0.publishedAt ?? $0.fetchedAt) >= cutoff
      }
    case .starredOnly:
      base = store.articleHeaders(for: .starred)
    case .unreadOnly:
      base = store.articleHeaders(for: .unread)
    case .selectedScope:
      base = store.articleHeaders(for: selectedScope ?? .all)
    }
    return Array(base.prefix(max(1, limit)))
  }
}
