import AppKit
import PublishingWorkbenchCore
import SwiftUI

enum RepositoryChangeGroup: Int, CaseIterable {
  case destructive, articles, images, configuration, other

  static func classify(_ entry: RepositoryWorktreePublishEntry) -> Self {
    if entry.kind == .deleted || entry.kind == .renamed { return .destructive }
    let url = URL(fileURLWithPath: entry.path)
    switch url.pathExtension.lowercased() {
    case "md", "mdx", "markdown", "mdown": return .articles
    case "png", "jpeg", "jpg", "webp", "gif", "svg", "avif", "heic", "tif", "tiff": return .images
    case "json", "toml", "yaml", "yml", "ini", "config", "xml": return .configuration
    default: return url.lastPathComponent.contains(".config.") ? .configuration : .other
    }
  }

  var title: String {
    switch self {
    case .destructive: String(localized: "删除与重命名")
    case .articles: String(localized: "文章")
    case .images: String(localized: "图片")
    case .configuration: String(localized: "配置文件")
    case .other: String(localized: "其他文件")
    }
  }
}

struct RepositoryWorktreeReviewFileList: View {
  let entries: [RepositoryWorktreePublishEntry]
  let reviews: [RepositoryWorktreeFileReview]
  @State private var search = ""

  private var visibleEntries: [RepositoryWorktreePublishEntry] {
    guard !search.isEmpty else { return entries }
    return entries.filter {
      $0.path.localizedCaseInsensitiveContains(search)
        || ($0.sourcePath?.localizedCaseInsensitiveContains(search) ?? false)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("审阅文件内容", systemImage: "doc.text.magnifyingglass")
        .font(.workbenchHeadline)
      Text("展示当前发布预览差异；确认时会自动核对文件是否变动。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      TextField("搜索文件路径", text: $search)
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel("搜索文件路径")
        .accessibilityIdentifier("publish-worktree-file-search")
      if visibleEntries.isEmpty {
        Text(entries.isEmpty ? String(localized: "没有净文件差异。") : String(localized: "没有匹配的文件。"))
          .foregroundStyle(.workbenchSecondary)
      }
      LazyVStack(alignment: .leading, spacing: 8) {
        let groups = Dictionary(grouping: visibleEntries, by: RepositoryChangeGroup.classify)
        ForEach(RepositoryChangeGroup.allCases, id: \.self) { group in
          if let items = groups[group] {
            Text(verbatim: "\(group.title) · \(items.count)")
              .font(.workbenchHeadline)
              .foregroundStyle(
                group == .destructive ? WorkbenchTheme.risk : WorkbenchTheme.secondaryText
              )
              .accessibilityAddTraits(.isHeader)
            ForEach(items) { entry in
              DisclosureGroup {
                if let review = reviews.first(where: { $0.entryID == entry.id }) {
                  if let notice = review.notice {
                    Label(notice, systemImage: "exclamationmark.triangle")
                      .foregroundStyle(WorkbenchTheme.warning)
                      .fixedSize(horizontal: false, vertical: true)
                  }
                  if let data = review.imageData, let image = NSImage(data: data) {
                    Image(nsImage: image)
                      .resizable()
                      .scaledToFit()
                      .frame(maxHeight: 260)
                      .accessibilityLabel("本次审阅的图片：\(entry.path)")
                  }
                  if !review.patch.isEmpty {
                    let summary = RepositoryDiffPresentation.parse(review.patch)
                    ScrollView(.horizontal) {
                      VStack(alignment: .leading, spacing: 1) {
                        ForEach(summary.lines) { line in
                          Text(verbatim: line.text.isEmpty ? " " : line.text)
                            .font(.workbenchMetadata.monospaced())
                            .foregroundStyle(patchLineColor(line.kind))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, WorkbenchSpacing.tight)
                            .padding(.vertical, 1)
                            .background(patchLineBackground(line.kind))
                        }
                      }
                      .textSelection(.enabled)
                      .fixedSize(horizontal: true, vertical: true)
                      .padding(.vertical, WorkbenchSpacing.icon)
                    }
                  } else if review.notice == nil {
                    Text("仅文件状态变化，没有文本差异。")
                      .font(.workbenchMetadata)
                      .foregroundStyle(.workbenchSecondary)
                  }
                } else {
                  Text("此快照没有内容差异，请重新审阅。")
                    .foregroundStyle(WorkbenchTheme.warning)
                }
                DisclosureGroup(String(localized: "文件技术信息")) {
                  Text(RepositoryWorktreePublishPresentation.metadataDescription(for: entry))
                    .font(.workbenchMetadata.monospaced())
                    .textSelection(.enabled)
                }
              } label: {
                HStack(spacing: WorkbenchSpacing.control) {
                  Image(systemName: entry.kind == .deleted ? "minus.circle" : "doc")
                    .foregroundStyle(entryBadgeColor(entry.kind))
                  Text(entry.kind.localizedName)
                    .font(.workbenchMetadata.weight(.semibold))
                    .foregroundStyle(entryBadgeColor(entry.kind))
                    .padding(.horizontal, WorkbenchSpacing.tight)
                    .padding(.vertical, 2)
                    .background(entryBadgeColor(entry.kind).opacity(0.12), in: Capsule())
                  Text(RepositoryWorktreePublishPresentation.pathDescription(for: entry))
                    .font(.workbenchBody)
                    .workbenchTruncatedIdentity(
                      RepositoryWorktreePublishPresentation.pathDescription(for: entry))
                }
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
                .accessibilityLabel(
                  RepositoryWorktreePublishPresentation.accessibilityLabel(for: entry))
              }
              Divider()
            }
          }
        }
      }
    }
    .workbenchAccessibilityContainer(identifier: "publish-worktree-file-review")
  }

  private func entryBadgeColor(_ kind: RepositoryWorktreePublishEntryKind) -> Color {
    switch kind {
    case .added: WorkbenchTheme.success
    case .deleted: WorkbenchTheme.risk
    case .modified, .renamed, .copied, .typeChanged: WorkbenchTheme.info
    }
  }

  private func patchLineColor(_ kind: RepositoryDiffPresentation.LineKind) -> Color {
    switch kind {
    case .addition: WorkbenchTheme.success
    case .deletion: WorkbenchTheme.risk
    case .hunkHeader: WorkbenchTheme.info
    case .metadata: WorkbenchTheme.secondaryText
    case .context: .primary
    }
  }

  private func patchLineBackground(_ kind: RepositoryDiffPresentation.LineKind) -> Color {
    switch kind {
    case .addition: WorkbenchTheme.success.opacity(0.08)
    case .deletion: WorkbenchTheme.risk.opacity(0.08)
    case .hunkHeader: WorkbenchTheme.info.opacity(0.08)
    case .metadata, .context: .clear
    }
  }
}

struct RepositoryPublishConfirmationFeedback: View {
  let feedback: PublishActionFeedback?
  let isPublishing: Bool
  let isReviewComplete: Bool
  let reviewAgainAction: () -> Void

  static func needsReview(_ feedback: PublishActionFeedback?) -> Bool {
    feedback?.status == .failure || feedback?.status == .warning
  }

  var body: some View {
    if !isReviewComplete || feedback != nil {
      VStack(alignment: .leading, spacing: 8) {
        if !isReviewComplete {
          Label(
            String(localized: "文件差异尚未完整审阅，请重新审阅后再发布。"),
            systemImage: "exclamationmark.triangle"
          )
          .font(.workbenchBody)
          .foregroundStyle(WorkbenchTheme.warning)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("publish-confirmation-review-incomplete")
          Button("重新审阅", action: reviewAgainAction)
            .disabled(isPublishing)
            .accessibilityIdentifier("publish-confirmation-review-again")
        }
        if let feedback {
          Label(
            feedback.messageWithAdvice,
            systemImage: Self.needsReview(feedback) ? "exclamationmark.triangle" : "info.circle"
          )
          .font(.workbenchBody)
          .foregroundStyle(
            Self.needsReview(feedback) ? WorkbenchTheme.warning : WorkbenchTheme.secondaryText
          )
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
          .accessibilityIdentifier("publish-confirmation-feedback")
          if Self.needsReview(feedback), isReviewComplete {
            Button("重新审阅", action: reviewAgainAction)
              .disabled(isPublishing)
              .accessibilityIdentifier("publish-confirmation-review-again")
          }
        }
      }
      .padding(.horizontal, WorkbenchSpacing.spacious)
      .padding(.vertical, WorkbenchSpacing.control)
    }
  }
}

struct RepositoryWorktreeArticleTargetRows: View {
  let markdownPath: String?
  let targetURL: String?
  let fallbackURLText: String
  @State private var didCopyURL = false

  var body: some View {
    let urlText = targetURL ?? fallbackURLText
    if let markdownPath = markdownPath?.trimmingCharacters(in: .whitespacesAndNewlines),
      !markdownPath.isEmpty
    {
      LabeledContent(String(localized: "仓库路径")) {
        Text(markdownPath)
          .font(.workbenchMetadata.monospaced())
          .foregroundStyle(.workbenchSecondary)
          .textSelection(.enabled)
          .lineLimit(1)
          .truncationMode(.middle)
          .help(markdownPath)
      }
    }

    HStack(spacing: WorkbenchSpacing.tight) {
      LabeledContent(String(localized: "预计网址"), value: urlText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "预计网址") + ": " + urlText)
        .accessibilityIdentifier("publish-worktree-target-url")

      if let targetURL {
        Button {
          ClipboardWriter.copy(
            targetURL,
            successMessage: String(localized: "已复制预计网址。"),
            announce: EditorAccessibilityAnnouncementCenter.announce
          ) { _ in
            didCopyURL = true
            Task { @MainActor in
              do {
                try await Task.sleep(for: .seconds(1.5))
                didCopyURL = false
              } catch {}
            }
          }
        } label: {
          Image(systemName: didCopyURL ? "checkmark" : "doc.on.doc")
            .font(.workbenchMetadata)
            .foregroundStyle(didCopyURL ? WorkbenchTheme.success : WorkbenchTheme.secondaryText)
            .frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help(didCopyURL ? String(localized: "已复制") : String(localized: "复制预计网址"))
        .accessibilityLabel(String(localized: "复制预计网址"))
        .accessibilityIdentifier("publish-worktree-copy-target-url")
      }
    }
  }
}

struct RepositoryWorktreeTechnicalDetailsSection: View {
  let confirmation: RepositoryWorktreePublishConfirmation
  @State private var didCopyCommitMessage = false

  var body: some View {
    DisclosureGroup(String(localized: "技术细节")) {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
        HStack(spacing: WorkbenchSpacing.tight) {
          LabeledContent("提交说明", value: confirmation.commitMessage)
            .textSelection(.enabled)
          Button {
            ClipboardWriter.copy(
              confirmation.commitMessage,
              successMessage: String(localized: "已复制提交说明。"),
              announce: EditorAccessibilityAnnouncementCenter.announce
            ) { _ in
              didCopyCommitMessage = true
              Task { @MainActor in
                do {
                  try await Task.sleep(for: .seconds(1.5))
                  didCopyCommitMessage = false
                } catch {}
              }
            }
          } label: {
            Image(systemName: didCopyCommitMessage ? "checkmark" : "doc.on.doc")
              .font(.workbenchMetadata)
              .foregroundStyle(
                didCopyCommitMessage ? WorkbenchTheme.success : WorkbenchTheme.secondaryText
              )
              .frame(minWidth: 24, minHeight: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .help(didCopyCommitMessage ? String(localized: "已复制") : String(localized: "复制提交说明"))
          .accessibilityLabel(String(localized: "复制提交说明"))
          .accessibilityIdentifier("publish-worktree-copy-commit-message")
        }
        LabeledContent(
          "本地版本",
          value: RepositoryWorktreePublishPresentation.shortSHA(confirmation.snapshot.headSHA)
        )
        .textSelection(.enabled)
        LabeledContent(
          "远端版本",
          value: RepositoryWorktreePublishPresentation.shortSHA(
            confirmation.snapshot.remoteBranchSHA)
        )
        .textSelection(.enabled)
        LabeledContent("origin", value: confirmation.snapshot.pushOriginURL)
          .textSelection(.enabled)
        if let preflight = confirmation.sitePreflightResult {
          Text(preflight.message)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
          ForEach(preflight.diagnostics, id: \.self) { diagnostic in
            Text(diagnostic)
              .font(.workbenchMetadata.monospaced())
              .foregroundStyle(.workbenchSecondary)
              .textSelection(.enabled)
          }
        }
        Text("确认时会再次核对文件和远端分支；如有变化会停止，不会强制推送。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .font(.workbenchMetadata)
      .padding(.top, WorkbenchSpacing.tight)
    }
    .accessibilityIdentifier("publish-worktree-technical-details")
  }
}
