import Foundation
import PublishingWorkbenchCore
import SwiftUI

struct SlugReferenceUpdateReview: Identifiable {
  struct Change: Identifiable {
    let id: String
    let draftID: UUID
    let title: String
    let path: String
    let oldTarget: String
    let newTarget: String
  }

  struct Article: Identifiable {
    let id: UUID
    let title: String
    let path: String
    let changes: [Change]
  }

  let id = UUID()
  let profileID: UUID
  let impact: SlugChangeImpact
  let targetSlug: String
  let articles: [Article]

  init?(
    profileID: UUID, impact: SlugChangeImpact, targetSlug: String,
    sources: [UUID: (draft: ArticleDraft, body: String, path: String)]
  ) {
    var changes: [Change] = []
    for reference in impact.references {
      guard let source = sources[reference.sourceDraftID] else { return nil }
      let body = source.body as NSString
      let range = reference.targetUTF16Range
      guard range.location >= 0, range.length >= 0,
        range.location <= body.length, range.length <= body.length - range.location
      else { return nil }
      let newTarget =
        reference.syntax == .wiki
        ? (targetSlug.trimmedForPublishing.nilIfEmpty
          ?? impact.newRoute.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        : impact.newRoute
      changes.append(
        Change(
          id: reference.id, draftID: reference.sourceDraftID,
          title: source.draft.title, path: source.path,
          oldTarget: body.substring(with: range), newTarget: newTarget))
    }
    self.profileID = profileID
    self.impact = impact
    self.targetSlug = targetSlug
    articles = Dictionary(grouping: changes, by: \.draftID).compactMap { id, changes in
      guard let first = changes.first else { return nil }
      return Article(id: id, title: first.title, path: first.path, changes: changes)
    }.sorted { ($0.path, $0.id.uuidString) < ($1.path, $1.id.uuidString) }
  }

  func filteredArticles(searchText: String) -> [Article] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return articles }
    return articles.filter { article in
      article.title.localizedCaseInsensitiveContains(query)
        || article.path.localizedCaseInsensitiveContains(query)
        || article.changes.contains {
          $0.oldTarget.localizedCaseInsensitiveContains(query)
            || $0.newTarget.localizedCaseInsensitiveContains(query)
        }
    }
  }

  var summaryText: String {
    articles.map { article in
      let rows = article.changes.map { "  - \($0.oldTarget) -> \($0.newTarget)" }.joined(
        separator: "\n")
      return "\(article.title) (\(article.path))\n\(rows)"
    }.joined(separator: "\n")
  }
}

struct SlugReferenceUpdateResult {
  let application: SlugChangeApplicationResult
  let review: SlugReferenceUpdateReview?
}

struct SlugReferenceUpdateReviewSheet: View {
  let review: SlugReferenceUpdateReview
  let confirm: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var searchText = ""
  @State private var didCopySummary = false

  var body: some View {
    let visibleArticles = review.filteredArticles(searchText: searchText)
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      HStack(spacing: WorkbenchSpacing.control) {
        Text("审阅 Slug 引用更新")
          .font(.workbenchHeadline)
        Spacer()
        if !review.articles.isEmpty {
          Button {
            ClipboardWriter.copy(
              review.summaryText,
              successMessage: String(localized: "已复制引用更新清单。"),
              announce: EditorAccessibilityAnnouncementCenter.announce
            ) { _ in
              didCopySummary = true
              Task { @MainActor in
                do {
                  try await Task.sleep(for: .milliseconds(1500))
                } catch {
                  return
                }
                didCopySummary = false
              }
            }
          } label: {
            Label(
              didCopySummary ? "已复制清单" : "复制变更清单",
              systemImage: didCopySummary ? "checkmark" : "doc.on.doc"
            )
            .font(.workbenchMetadata)
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle())
          .accessibilityIdentifier("slug-review-copy-summary")
        }
      }
      Text(review.impact.targetTitle)
        .font(.workbenchBody.weight(.medium))
      if review.impact.referenceCount == 0 {
        Text("当前没有其他文章引用旧路径。")
          .font(.workbenchBody)
      } else {
        Text("将更新 \(review.impact.affectedDraftCount) 篇文章中的 \(review.impact.referenceCount) 处引用。")
          .font(.workbenchBody)
        Text("仅替换以下链接目标，保留链接文字、查询参数和锚点；更新前会创建恢复版本。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      if review.articles.count > 1 {
        HStack(spacing: WorkbenchSpacing.icon) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(.workbenchSecondary)
            .accessibilityHidden(true)
          TextField(String(localized: "筛选来源文章标题、路径或链接目标"), text: $searchText)
            .textFieldStyle(.plain)
            .font(.workbenchMetadata)
            .accessibilityLabel("筛选引用来源文章")
            .accessibilityIdentifier("slug-review-search")
          if !searchText.isEmpty {
            Button {
              searchText = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.workbenchSecondary)
                .frame(minWidth: 24, minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkbenchFocusRingButtonStyle())
            .help("清空引用来源筛选")
            .accessibilityLabel("清空引用来源筛选")
            .accessibilityIdentifier("slug-review-search-clear")
          }
        }
        .padding(.horizontal, WorkbenchSpacing.control)
        .padding(.vertical, WorkbenchSpacing.tight)
        .background(
          WorkbenchBackgroundStyle.control,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )
      }

      ScrollView {
        LazyVStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
          ForEach(Array(visibleArticles.enumerated()), id: \.element.id) { index, article in
            if index > 0 {
              Divider()
            }
            VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
              Text(article.title).font(.workbenchBody.weight(.semibold))
              Text(article.path)
                .font(.workbenchMetadata.monospaced())
                .foregroundStyle(.workbenchSecondary)
                .workbenchTruncatedIdentity(article.path)
                .textSelection(.enabled)
              ForEach(article.changes) { change in
                VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
                  Label("原目标：\(change.oldTarget)", systemImage: "minus.circle")
                    .foregroundStyle(WorkbenchTheme.risk)
                  Label("新目标：\(change.newTarget)", systemImage: "plus.circle")
                    .foregroundStyle(WorkbenchTheme.success)
                }
                .font(.workbenchMetadata.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
              }
            }
          }
          if review.articles.isEmpty {
            EmptyStateView(
              title: "无需更新站内引用",
              message: "没有其他文章链接到此旧路径。确认后将完成本次 Slug 变更核对。",
              systemImage: "checkmark.circle",
              density: .compactPane
            )
          } else if visibleArticles.isEmpty {
            EmptyStateView(
              title: "未找到匹配的来源文章",
              systemImage: "line.3.horizontal.decrease.circle",
              density: .compactPane,
              actionTitle: "清空筛选",
              actionSystemImage: "arrow.counterclockwise"
            ) {
              searchText = ""
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack(spacing: WorkbenchSpacing.control) {
        Spacer(minLength: 0)
        Button("取消", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button(
          review.impact.referenceCount == 0
            ? "确认完成 Slug 变更核对"
            : "确认更新 \(review.impact.referenceCount) 处引用"
        ) { confirm() }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("content-health-confirm-slug-references")
      }
    }
    .padding(WorkbenchSpacing.page)
    .workbenchSheetSize(.wide)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("slug-reference-update-review-sheet")
  }
}

struct SlugReferenceUpdateResultView: View {
  let result: SlugReferenceUpdateResult
  let openVersions: (UUID) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      AccessibleStatusMessage(
        message: result.application.message,
        severity: result.application.wasApplied ? .success : .error)
      if result.application.wasApplied, let review = result.review {
        DisclosureGroup(String(localized: "查看更新文章与恢复版本")) {
          ForEach(review.articles) { article in
            Button {
              openVersions(article.id)
            } label: {
              Label("查看/恢复版本：\(article.title)", systemImage: "clock.arrow.circlepath")
            }
            .buttonStyle(.link)
            .help(article.path)
          }
          Button("查看目标文章的恢复版本") { openVersions(review.impact.targetDraftID) }
            .buttonStyle(.link)
        }
      }
    }
    .padding(WorkbenchSpacing.card)
    .accessibilityIdentifier("content-health-slug-update-result")
  }
}
