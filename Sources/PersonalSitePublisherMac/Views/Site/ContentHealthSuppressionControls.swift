import PublishingWorkbenchCore
import SwiftUI

struct ContentHealthSuppressionMenu: View {
  let row: ContentHealthIssueSelection
  let suppress: (PreflightIssue, UUID, ContentHealthSuppressionMode) -> Void

  private var eligibleArticles: [ContentHealthArticleRowModel] {
    row.articles.filter { $0.issues.contains(where: \.canSuppressInContentHealth) }
  }

  var body: some View {
    if !eligibleArticles.isEmpty {
      Menu {
        ForEach(eligibleArticles) { article in
          Section(article.draftTitle) {
            if let issue = article.issues.first(where: \.canSuppressInContentHealth) {
              Button("此文章忽略该规则") { suppress(issue, article.draftID, .articleRule) }
              Button("此站点忽略该规则") { suppress(issue, article.draftID, .siteRule) }
              Button("仅忽略当前问题") { suppress(issue, article.draftID, .baseline) }
            }
          }
        }
      } label: {
        Label("忽略", systemImage: "eye.slash")
      }
      .accessibilityLabel("忽略可选检查：\(row.title)")
      .accessibilityIdentifier("content-health-suppress-\(row.id)")
    }
  }
}

struct ContentHealthSuppressionControls: View {
  let configuredCount: Int
  let matchedCount: Int
  let canSaveBaseline: Bool
  let manage: () -> Void
  let saveBaseline: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: WorkbenchSpacing.control) { buttons }
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) { buttons }
      }
      Text("仅可选内容警告和提示可忽略。公开风险、仓库与路径检查、错误仍需处理。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      if matchedCount > 0 {
        Text("本次检查已忽略 \(matchedCount) 项。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("content-health-suppression-controls")
  }

  private var buttons: some View {
    Group {
      Button(action: saveBaseline) {
        Label("保存当前问题基线", systemImage: "bookmark")
      }
      .disabled(!canSaveBaseline)
      .help("仅保存当前可忽略问题；问题内容变化后会重新显示。")
      .accessibilityIdentifier("content-health-save-baseline")
      Button(action: manage) {
        Label("已忽略设置（\(configuredCount)）", systemImage: "eye.slash")
      }
      .accessibilityIdentifier("content-health-manage-suppressions")
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
  }
}

struct ContentHealthSuppressionSheet: View {
  let store: WorkbenchStore
  let profileID: UUID
  @ObservedObject var healthState: WorkbenchContentHealthFeatureFacade
  @Environment(\.dismiss) private var dismiss
  @State private var errorMessage: String?
  @State private var showsRestoreAllConfirmation = false

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      Text("已忽略的检查")
        .font(.workbenchPageTitle)
      Text("规则忽略适用于后续检查；问题基线只匹配保存时的问题内容。恢复后会重新检查。")
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
      if let errorMessage {
        AccessibleStatusMessage(message: errorMessage, severity: .error)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          if store.contentHealthSuppressions.isEmpty {
            EmptyStateView(
              title: "没有已忽略的检查",
              message: "此站点当前未配置规则忽略或问题基线。",
              systemImage: "eye.slash",
              density: .compactPane
            )
          }
          ForEach(store.contentHealthSuppressions) { suppression in
            row(suppression)
          }
        }
      }
      HStack(spacing: WorkbenchSpacing.control) {
        Button("全部恢复") {
          showsRestoreAllConfirmation = true
        }
        .disabled(store.contentHealthSuppressions.isEmpty || store.activeProfileID != profileID)
        .accessibilityIdentifier("content-health-restore-all")
        Spacer(minLength: 0)
        Button("完成") { dismiss() }
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(WorkbenchSpacing.page)
    .workbenchSheetSize(.detail)
    .onExitCommand { dismiss() }
    .onChange(of: store.activeProfileID) { _, _ in dismiss() }
    .confirmationDialog(
      "恢复全部已忽略的检查？",
      isPresented: $showsRestoreAllConfirmation,
      titleVisibility: .visible
    ) {
      Button("全部恢复", role: .destructive) {
        errorMessage = nil
        if !store.restoreAllContentHealthSuppressions(profileID: profileID) {
          errorMessage = String(localized: "忽略设置未能保存，请重新检查或确认存储状态后重试。")
        }
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("恢复后所有规则忽略与问题基线将重新参与站点健康检查。")
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("已忽略的检查")
  }

  private func row(_ suppression: ContentHealthSuppression) -> some View {
    HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        Text(ContentHealthSuppressionPresentation.ruleTitle(suppression.ruleID))
          .font(.workbenchItemTitle)
        Text(scopeTitle(suppression))
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        if suppression.mode == .baseline {
          Text("问题变化后自动重新显示")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
      }
      Spacer(minLength: 0)
      Button("恢复") {
        errorMessage = nil
        if !store.restoreContentHealthSuppression(suppression) {
          errorMessage = String(localized: "忽略设置未能保存，请重新检查或确认存储状态后重试。")
        }
      }
      .disabled(store.activeProfileID != profileID)
      .accessibilityLabel(
        "恢复检查：\(ContentHealthSuppressionPresentation.ruleTitle(suppression.ruleID))"
      )
      .accessibilityIdentifier("content-health-restore-\(suppression.id)")
    }
    .padding(WorkbenchSpacing.card)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
  }

  private func scopeTitle(_ suppression: ContentHealthSuppression) -> String {
    if suppression.mode == .siteRule { return String(localized: "整个站点 · 规则忽略") }
    let title: String
    if let draftID = suppression.draftID, let draft = store.draft(for: draftID) {
      title = store.privateContentDisplay(for: draft).title
    } else {
      title = String(localized: "原文章已移除")
    }
    return suppression.mode == .baseline
      ? String(localized: "\(title) · 问题基线") : String(localized: "\(title) · 规则忽略")
  }
}

enum ContentHealthSuppressionPresentation {
  static func ruleTitle(_ ruleID: String) -> String {
    switch ContentHealthRuleID(rawValue: ruleID) {
    case .shortBody: String(localized: "正文偏短")
    case .editorialMarker: String(localized: "正文有待处理标记")
    case .duplicateParagraph: String(localized: "相邻段落重复")
    case .mergeConflict: String(localized: "正文残留 Git 冲突标记")
    case .draftFlag: String(localized: "仍是草稿")
    case .futureDate: String(localized: "日期在未来")
    case .slugFormat: String(localized: "Slug 格式非法")
    case .missingMediaAlt: String(localized: "图片缺少 alt")
    case .unregisteredBodyImage: String(localized: "正文图片未登记")
    case .missingCaption: String(localized: "图片缺少说明")
    case .largeFile: String(localized: "图片体积偏大")
    case .largeDimensions: String(localized: "图片尺寸偏大")
    case .unreferencedAttachment: String(localized: "图片未在正文引用")
    case .duplicateMarkdownReference: String(localized: "图片重复引用")
    case .missingCoverAttachment: String(localized: "封面图片缺失")
    case .brokenInternalLink: String(localized: "内部链接无法解析")
    case .unreachableExternalLink: String(localized: "外部链接无法访问")
    case .none: String(localized: "未知检查规则")
    }
  }
}

/// Editorial notices stay separate from blocking counts, but retain the same ignore controls.
struct ContentHealthOptionalNotices: View {
  let summaries: [DraftPreflightSummary]
  let suppress: (PreflightIssue, UUID, ContentHealthSuppressionMode) -> Void

  private var articles: [DraftPreflightSummary] {
    summaries.filter {
      $0.issues.contains { $0.severity == .info && $0.canSuppressInContentHealth }
    }
  }

  var body: some View {
    if !articles.isEmpty {
      DisclosureGroup("可选内容提示") {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
          ForEach(articles) { summary in
            VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
              Text(summary.draftTitle)
                .font(.workbenchItemTitle)
              ForEach(
                summary.issues.filter { $0.severity == .info && $0.canSuppressInContentHealth }
              ) { issue in
                HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
                  ContentHealthIssueCard(issue: issue)
                  Menu {
                    Button("此文章忽略该规则") { suppress(issue, summary.draftID, .articleRule) }
                    Button("此站点忽略该规则") { suppress(issue, summary.draftID, .siteRule) }
                    Button("仅忽略当前问题") { suppress(issue, summary.draftID, .baseline) }
                  } label: {
                    Label("忽略", systemImage: "eye.slash")
                  }
                  .accessibilityLabel("忽略可选检查：\(issue.title)")
                }
              }
            }
          }
        }
        .padding(.top, WorkbenchSpacing.control)
      }
      .font(.workbenchSupporting)
      .padding(WorkbenchSpacing.card)
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
      )
      .accessibilityIdentifier("content-health-optional-notices")
    }
  }
}

// MARK: - Review repeated paragraphs in the filtered issue list

/// Use the final list projection so search, grouping and ignored findings
/// constrain the review in the same way as the visible issue list.
struct ContentHealthParagraphReviewRequest: Identifiable {
  let id = UUID()
  let profileID: UUID
  let version: Int
  let draftIDs: Set<UUID>

  init?(rows: [ContentHealthIssueSelection], profileID: UUID, version: Int) {
    let ids = Set(
      rows.flatMap(\.articles).compactMap { article in
        article.issues.contains { $0.ruleID == ContentHealthRuleID.duplicateParagraph.rawValue }
          ? article.draftID : nil
      })
    guard !ids.isEmpty else { return nil }
    self.profileID = profileID
    self.version = version
    draftIDs = ids
  }
}

struct ContentHealthParagraphReviewSheet: View {
  let store: WorkbenchStore
  let request: ContentHealthParagraphReviewRequest
  @ObservedObject var health: WorkbenchContentHealthFeatureFacade
  @ObservedObject private var settings: WorkbenchSettingsFeatureFacade
  @Environment(\.dismiss) private var dismiss
  @State private var plan: ContentHealthParagraphRepair?
  @State private var selected = Set<UUID>()
  @State private var confirming = false
  @State private var outcome: ContentHealthParagraphRepair.Outcome?

  init(
    store: WorkbenchStore, request: ContentHealthParagraphReviewRequest,
    health: WorkbenchContentHealthFeatureFacade
  ) {
    self.store = store
    self.request = request
    self.health = health
    _settings = ObservedObject(wrappedValue: store.settings)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      Text("审阅重复段落")
        .font(.workbenchPageTitle)
      if let outcome {
        result(outcome)
      } else if request.version != health.snapshotVersion {
        result(.stale)
      } else if let plan {
        preview(plan)
      } else {
        ProgressView("正在核对重复段落…")
      }
      Spacer(minLength: 0)
      HStack {
        Button("关闭") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Spacer()
        if outcome == nil, let plan, !plan.articles.isEmpty,
          request.version == health.snapshotVersion
        {
          Button(String(format: String(localized: "移除所选的 %lld 段…"), Int64(selected.count))) {
            confirming = true
          }
          .disabled(selected.isEmpty)
          .accessibilityIdentifier("content-health-remove-duplicates")
          .confirmationDialog(
            "确认移除勾选的重复段落？", isPresented: $confirming, titleVisibility: .visible
          ) {
            Button("移除重复段落", role: .destructive) {
              outcome = store.applyRepeatedParagraphRepair(plan, selected: selected)
              self.plan = nil
            }
            Button("取消", role: .cancel) {}
          } message: {
            Text("将先保存每篇文章的恢复版本，再移除所选段落。不会发布文章。")
          }
        }
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(minWidth: 560, idealWidth: 680, minHeight: 380, idealHeight: 540)
    .task {
      let preview = await store.reviewRepeatedParagraphs(
        in: request.draftIDs, profileID: request.profileID, expectedVersion: request.version)
      guard !Task.isCancelled else { return }
      plan = preview
      if preview == nil { outcome = .stale }
    }
    .onChange(of: store.privacySettings.masksPrivateContent) { dismiss() }
    .accessibilityIdentifier("content-health-duplicate-preview")
  }

  @ViewBuilder
  private func preview(_ plan: ContentHealthParagraphRepair) -> some View {
    Text("仅列出与上一段完全相同的副本。请保留有意重复的段落。")
      .font(.workbenchBody)
    let skipped = request.draftIDs.count - plan.articles.count
    if skipped > 0 {
      Text(
        String.localizedStringWithFormat(
          String(localized: "已跳过 %lld 篇文章。请手动检查空白差异、冲突标记、未保存的输入或隐私设置。"),
          Int64(skipped))
      )
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
    }
    if !plan.articles.isEmpty {
      let ids = Set(plan.articles.flatMap { $0.removals.map(\.id) })
      Button(selected == ids ? String(localized: "取消全选") : String(localized: "全选")) {
        selected = selected == ids ? [] : ids
      }
      .buttonStyle(.link)
      List(plan.articles) { article in
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          Text(verbatim: article.title)
            .font(.workbenchBody.weight(.semibold))
          Text(verbatim: article.path)
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
          ForEach(article.removals) { removal in
            let line = String(format: String(localized: "第 %lld 行"), Int64(removal.line))
            Toggle(
              isOn: Binding(
                get: { selected.contains(removal.id) },
                set: { checked in
                  if checked { selected.insert(removal.id) } else { selected.remove(removal.id) }
                })
            ) {
              VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
                Text(line)
                  .font(.workbenchMetadata)
                Text(verbatim: removal.paragraph)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
            .toggleStyle(.checkbox)
            .accessibilityLabel(line)
            .accessibilityValue(Text(verbatim: removal.paragraph))
          }
        }
        .padding(.vertical, WorkbenchSpacing.control)
      }
    }
  }

  @ViewBuilder
  private func result(_ result: ContentHealthParagraphRepair.Outcome) -> some View {
    switch result {
    case .stale:
      Text("站点、文章或检查结果已变化。请关闭后重新检查。")
    case .recoveryUnavailable:
      Text("无法为全部所选文章保存恢复版本，未移除任何段落。")
    case .saveFailed:
      Text("正文已修改，但保存未完成。请重试保存，或从版本历史恢复。")
    case .applied(let articles, let paragraphs):
      Text(
        String.localizedStringWithFormat(
          String(localized: "已从 %lld 篇文章移除 %lld 个重复段落。可从版本历史恢复。"),
          Int64(articles), Int64(paragraphs)))
    }
  }
}
