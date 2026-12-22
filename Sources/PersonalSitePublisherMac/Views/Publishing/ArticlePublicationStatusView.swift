import Foundation
import PublishingWorkbenchCore
import SwiftUI

struct ArticlePublicationStatusView: View {
  private struct SourceInput: Hashable, Sendable {
    let draft: ArticleDraft
    let profile: SiteProfile

    var digest: String {
      draft.renderedRepositoryContentDigest(profile: profile)
    }
  }

  private struct ResolvedSource: Equatable {
    let input: SourceInput
    let digest: String
  }

  let store: WorkbenchStore
  let selectedDraftID: UUID?
  let statusIdentifier: String
  @ObservedObject private var statusState: WorkbenchPublishStatusFeatureFacade
  // The status facade deliberately omits editor buffers. Observe them only
  // inside this small status view so unsaved edits immediately lose old proof.
  @ObservedObject private var articleState: WorkbenchPublishingFeatureFacade
  @State private var showsProgress = false
  @State private var resolvedSource: ResolvedSource?

  init(
    store: WorkbenchStore, selectedDraftID: UUID?,
    statusIdentifier: String = "article-publication-status"
  ) {
    self.statusIdentifier = statusIdentifier
    self.store = store
    self.selectedDraftID = selectedDraftID
    _statusState = ObservedObject(wrappedValue: store.publishStatus)
    _articleState = ObservedObject(wrappedValue: store.publishing)
  }

  var body: some View {
    TimelineView(.periodic(from: .now, by: ArticlePublishTrackingRequest.checkInterval)) {
      context in
      statusContent(now: context.date)
    }
  }

  @ViewBuilder
  private func statusContent(now: Date) -> some View {
    if let input = sourceInput {
      let presentation = ArticlePublicationStatusPresentation.make(
        draft: input.draft,
        profile: input.profile,
        currentSourceDigest: currentDigest(for: input),
        records: store.releaseRecords,
        snapshots: store.deploymentStatusSnapshots,
        now: now
      )
      HStack(spacing: WorkbenchSpacing.tight) {
        Button {
          showsProgress.toggle()
        } label: {
          Label(presentation.title, systemImage: systemImage(for: presentation.stage))
            .labelStyle(.titleAndIcon)
            .font(.workbenchMetadata.weight(.medium))
            .foregroundStyle(color(for: presentation.stage))
            .lineLimit(1)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .accessibilityLabel(presentation.title)
        .accessibilityHint("查看发布进度")
        .accessibilityIdentifier(statusIdentifier)
        .popover(isPresented: $showsProgress) {
          ArticleProgressDetails(
            store: store, draft: input.draft, profile: input.profile, status: presentation
          )
          .id(input.draft.id)
        }
        .onChange(of: selectedDraftID) { showsProgress = false }

        if let verifiedAt = presentation.verifiedAt {
          Label(verifiedAt.workbenchShortText, systemImage: "clock")
            .labelStyle(.titleOnly)
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
        }

        if let onlineURL = presentation.onlineURL {
          Link(destination: onlineURL) {
            Image(systemName: "arrow.up.right.square")
          }
          .help(String(localized: "打开已核验文章"))
          .accessibilityLabel(String(localized: "打开已核验文章"))
          .accessibilityIdentifier(statusIdentifier + "-open-online")
        }
      }
      .padding(.horizontal, WorkbenchSpacing.tight)
      .padding(.vertical, WorkbenchSpacing.tight / 2)
      .background(WorkbenchBackgroundStyle.control, in: Capsule())
      .help(presentation.detail)
      .accessibilityElement(children: .contain)
      // Recreate only the toolbar content when its meaning changes; AppKit
      // otherwise retains an earlier status as the native item's AX name.
      .id("\(input.draft.id)-\(presentation.title)")
      .task(id: input) {
        guard resolvedSource?.input != input else { return }
        let digest = await Task.detached(priority: .utility) { input.digest }.value
        guard !Task.isCancelled else { return }
        resolvedSource = ResolvedSource(input: input, digest: digest)
      }
    }
  }

  private var sourceInput: SourceInput? {
    guard let selectedDraftID,
      var draft = store.draft(for: selectedDraftID),
      !draft.isGeneralDraft,
      let profile = store.profiles.first(where: { $0.id == draft.siteProfileID })
    else { return nil }
    draft.bodyMarkdown = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
    return SourceInput(draft: draft, profile: profile)
  }

  private func currentDigest(for input: SourceInput) -> String? {
    if let snapshot = store.cachedPublishPreview(for: input.draft.id),
      snapshot.context.profileID == input.profile.id,
      snapshot.publishPackage.markdownPath == input.profile.markdownPath(for: input.draft)
    {
      return snapshot.publishPackage.sourceDocumentDigest
    }
    guard resolvedSource?.input == input else { return nil }
    return resolvedSource?.digest
  }

  private func systemImage(
    for stage: ArticlePublicationStatusPresentation.Stage
  ) -> String {
    switch stage {
    case .draft: return "square.and.pencil"
    case .ready: return "paperplane"
    case .pendingChanges: return "arrow.up.circle"
    case .waitingForDeployment: return "hourglass"
    case .verifyingArticle: return "doc.text.magnifyingglass"
    case .verifiedOnline: return "checkmark.circle.fill"
    case .needsAttention: return "exclamationmark.triangle.fill"
    }
  }

  private func color(
    for stage: ArticlePublicationStatusPresentation.Stage
  ) -> Color {
    switch stage {
    case .draft: return WorkbenchTheme.secondaryText
    case .ready: return WorkbenchTheme.success
    case .pendingChanges: return WorkbenchTheme.info
    case .waitingForDeployment, .verifyingArticle: return WorkbenchTheme.progress
    case .verifiedOnline: return WorkbenchTheme.success
    case .needsAttention: return WorkbenchTheme.warning
    }
  }
}

struct ArticleProgressDetails: View {
  let store: WorkbenchStore
  let draft: ArticleDraft
  let profile: SiteProfile
  let status: ArticlePublicationStatusPresentation
  @State private var comparing = false
  @State private var checking = false
  @StateObject private var save: WorkbenchMarkdownEditorSaveStatusFeatureFacade

  init(
    store: WorkbenchStore, draft: ArticleDraft, profile: SiteProfile,
    status: ArticlePublicationStatusPresentation
  ) {
    self.store = store
    self.draft = draft
    self.profile = profile
    self.status = status
    _save = StateObject(
      wrappedValue: WorkbenchMarkdownEditorSaveStatusFeatureFacade(store: store, draftID: draft.id))
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        Text(draft.title).font(.workbenchHeadline)
        Text(status.title).font(.workbenchBody.weight(.semibold))
        if status.detail != draft.title { Text(status.detail).font(.workbenchMetadata) }
        Divider()
        LabeledContent("本机保存", value: save.lastSaveStatus)
        LabeledContent("稿件状态", value: draft.articleState.workbenchLocalizedDisplayName)
        if let record = ArticlePublicationStatusPresentation.latestRecord(
          draftID: draft.id, profile: profile, records: store.releaseRecords
        ) {
          Divider()
          Text("最近一次推送").font(.workbenchHeadline)
          Text(record.createdAt.formatted())
          if let sha = record.deploymentCommitSHA {
            Text(sha).font(.workbenchMetadata.monospaced()).textSelection(.enabled)
          }
          if let progress = store.articlePublishProgress(for: record) {
            if progress.isPending && store.canRecheckArticlePublication(record) {
              Button("重新检查上线") {
                checking = true
                Task {
                  await store.recheckArticlePublication(record)
                  checking = false
                }
              }.disabled(checking)
            }
            ArticlePublishProgressView(
              store: store, recordID: record.id, identifier: "toolbar-tracking")
          } else {
            Text("尚无文章版本核验记录").foregroundStyle(.workbenchSecondary)
            if store.canRecheckArticlePublication(record) {
              Button("重新检查上线") {
                checking = true
                Task {
                  await store.recheckArticlePublication(record)
                  checking = false
                }
              }.disabled(checking)
            }
          }
          if !draft.isPrivate && !store.privateContentDisplay(for: draft).isMasked {
            Button("比较已核验版本") { comparing.toggle() }
            if comparing {
              VerifiedArticleComparisonView(store: store, draft: draft, profile: profile)
            }
          }
        }
      }
      .font(.workbenchBody)
      .padding()
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(width: 420, height: comparing ? 480 : 340)
  }
}

struct VerifiedArticleComparisonView: View {
  let store: WorkbenchStore
  let draft: ArticleDraft
  let profile: SiteProfile
  @State private var comparison: VerifiedArticleComparison?
  @State private var loaded = false

  private func lines(_ diff: DraftVersionComparison) -> some View {
    LazyVStack(alignment: .leading) {
      ForEach(diff.bodyLineDiffs) { line in
        let prefix = line.kind == .added ? "+ " : line.kind == .removed ? "− " : ""
        Text(verbatim: line.kind == .skipped ? "…" : prefix + line.text)
          .font(.workbenchMetadata.monospaced()).textSelection(.enabled)
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading) {
      if let result = comparison {
        Text("上次已核验的发布").font(.workbenchHeadline)
        Text(result.recordDate.formatted())
        if result.path != result.currentPath {
          Text(verbatim: "\(result.path) → \(result.currentPath)")
        }
        let diff = result.changes
        Text("新增 \(diff.addedLineCount) 行，删除 \(diff.removedLineCount) 行")
        if !result.addedReferences.isEmpty || !result.removedReferences.isEmpty {
          DisclosureGroup("行内链接与图片") {
            ForEach(result.removedReferences, id: \.self) { Text(verbatim: "− " + $0) }
            ForEach(result.addedReferences, id: \.self) { Text(verbatim: "+ " + $0) }
          }
        }
        if result.metadata.hasChanges {
          DisclosureGroup("元数据差异") { lines(result.metadata) }
        }
        if diff.hasChanges {
          DisclosureGroup("正文差异") { lines(diff) }
        }
      } else if loaded {
        Text("缺少可核对的发布原文或上线记录。可从版本历史比较本地修改。")
      } else {
        ProgressView()
      }
    }
    .task(id: draft) {
      loaded = false
      comparison = nil
      let result = await VerifiedArticleComparison.load(
        draft: draft, profile: profile,
        records: store.releaseRecords, snapshots: store.deploymentStatusSnapshots,
        versions: store.versions(for: draft.id))
      guard !Task.isCancelled else { return }
      comparison = result
      loaded = true
    }
  }
}
