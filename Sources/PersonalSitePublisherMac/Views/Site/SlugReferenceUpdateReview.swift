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

  @MainActor
  init?(store: WorkbenchStore, draftID: UUID) {
    guard let target = store.draft(for: draftID),
      target.belongs(toSiteProfileID: store.activeProfileID),
      !store.privateContentDisplay(for: target).isMasked,
      let impact = store.slugChangeImpact(for: draftID)
    else { return nil }
    var sources: [UUID: (draft: ArticleDraft, body: String, path: String)] = [:]
    for id in Set(impact.references.map(\.sourceDraftID)) {
      guard let draft = store.draft(for: id), draft.belongs(toSiteProfileID: store.activeProfileID),
        !store.privateContentDisplay(for: draft).isMasked
      else { return nil }
      sources[id] = (
        draft, store.draftBodyEditorBuffer(for: id).bodyMarkdown,
        store.profile(for: draft).markdownPath(for: draft)
      )
    }
    self.init(
      profileID: store.activeProfileID, impact: impact, targetSlug: target.slug, sources: sources)
  }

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
      let newTarget = impact.replacementTarget(for: reference, targetSlug: targetSlug)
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
  var undoOutcome: SlugChangeApplicationResult?

  var availableUndo: SlugReferenceUndo? {
    guard application.wasApplied, undoOutcome?.wasApplied != true, review != nil else { return nil }
    return application.undo
  }

  @MainActor
  static func reviewSavedBatch(in store: WorkbenchStore) -> Self {
    let unavailable = Self(
      application: SlugChangeApplicationResult(
        wasApplied: false,
        message: String(localized: "无法核对上次引用更新。请检查文章和恢复版本后重试。")), review: nil)
    guard let saved = store.reviewSavedSlugReferenceUpdate(), let receipt = saved.application.undo,
      let target = store.draft(for: saved.impact.targetDraftID)
    else { return unavailable }
    var sources: [UUID: (draft: ArticleDraft, body: String, path: String)] = [:]
    for id in Set(saved.impact.references.map(\.sourceDraftID)) {
      guard let draft = store.draft(for: id), let body = receipt.originalBody(for: id) else {
        return unavailable
      }
      sources[id] = (draft, body, store.activeProfile.markdownPath(for: draft))
    }
    guard
      let review = SlugReferenceUpdateReview(
        profileID: store.activeProfileID, impact: saved.impact, targetSlug: target.slug,
        sources: sources)
    else { return unavailable }
    return Self(application: saved.application, review: review)
  }

  @MainActor
  func isVisible(in store: WorkbenchStore) -> Bool {
    guard let review else { return true }
    guard review.profileID == store.activeProfileID else { return false }
    if let availableUndo, availableUndo.batchID != store.savedSlugReferenceUpdateID { return false }
    return (review.articles.map(\.id) + [review.impact.targetDraftID]).allSatisfy { id in
      guard let draft = store.draft(for: id) else { return false }
      return draft.belongs(toSiteProfileID: review.profileID)
        && !store.privateContentDisplay(for: draft).isMasked
    }
  }

  @MainActor
  func undoing(_ receipt: SlugReferenceUndo, in store: WorkbenchStore) -> Self {
    guard availableUndo === receipt, isVisible(in: store) else { return self }
    var result = self
    result.undoOutcome = store.undoSlugReferenceUpdate(receipt)
    return result
  }
}

struct SlugReferenceHistorySection: View {
  let store: WorkbenchStore
  @Binding var result: SlugReferenceUpdateResult?
  let refresh: () -> Void
  let openVersions: (UUID) -> Void

  var body: some View {
    if let batchID = store.savedSlugReferenceUpdateID,
      result?.availableUndo?.batchID != batchID
    {
      Button {
        result = .reviewSavedBatch(in: store)
      } label: {
        Label("核对上次引用更新…", systemImage: "clock.arrow.circlepath")
      }
      .accessibilityIdentifier("content-health-review-last-slug-references")
    }
    if let current = result, current.isVisible(in: store) {
      SlugReferenceUpdateResultView(
        result: current,
        undo: { receipt in
          guard result?.availableUndo === receipt else { return }
          let updated = current.undoing(receipt, in: store)
          result = updated
          if updated.undoOutcome?.wasApplied == true { refresh() }
        }, openVersions: openVersions)
    }
  }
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
        Text("审阅文章地址变更")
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
      if review.impact.hasAmbiguousLinks {
        AccessibleStatusMessage(
          message: String(localized: "链接地址对应多篇文章，请先处理冲突，再重新审阅。"),
          severity: .warning)
      } else if review.impact.referenceCount == 0 {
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
          if review.articles.isEmpty && !review.impact.hasAmbiguousLinks {
            EmptyStateView(
              title: "无需更新站内引用",
              message: "没有其他文章链接到此旧路径。确认后将完成本次 Slug 变更核对。",
              systemImage: "checkmark.circle",
              density: .compactPane
            )
          } else if visibleArticles.isEmpty && !review.articles.isEmpty {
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
        .disabled(review.impact.hasAmbiguousLinks)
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
  let undo: (SlugReferenceUndo) -> Void
  let openVersions: (UUID) -> Void
  @State private var pendingUndo: SlugReferenceUndo?

  var body: some View {
    let outcome = result.undoOutcome ?? result.application
    VStack(alignment: .leading, spacing: 8) {
      AccessibleStatusMessage(
        message: outcome.message, severity: outcome.wasApplied ? .success : .error)
      if result.application.wasApplied, let review = result.review {
        if let receipt = result.availableUndo {
          Button("撤销本次引用更新…") { pendingUndo = receipt }
            .accessibilityIdentifier("content-health-undo-slug-references")
            .alert(
              "撤销本次引用更新？",
              isPresented: Binding(
                get: { pendingUndo === receipt },
                set: { if !$0 { pendingUndo = nil } }
              )
            ) {
              Button("取消", role: .cancel) {}
              Button("确认撤销引用更新") { undo(receipt) }
                .accessibilityIdentifier("content-health-confirm-undo-slug-references")
            } message: {
              Text("将恢复本批文章的原引用和待处理旧地址，保留目标文章的新地址。若有后续编辑，整批撤销将停止。")
            }
        }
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
