import PublishingGitCore
import PublishingWorkbenchCore
import SwiftUI

/// The 发布检查 panel: the current article's checks, and the window's two
/// publish actions. Publishing itself happens in the confirmation sheet that
/// either action opens; this panel never commits or pushes.
struct PublishChecklistView: View {
  @Environment(\.openSettings) private var openSettings
  @Environment(\.settingsWorkspaceCommandAction) private var settingsWorkspaceCommandAction
  @Environment(\.publishCommandAction) private var publishCommandAction
  @ObservedObject var publishingFacade: WorkbenchPublishingFeatureFacade
  @ObservedObject private var drawerObservation: WorkbenchPublishDrawerObservationFacade
  let store: WorkbenchStore
  let draftID: UUID?
  let isActive: Bool
  private let onNavigateIssue: ((UUID, PublishReadinessTarget) -> Void)?
  private let onRequestAIFix: ((UUID, PublishReadinessTarget) -> Void)?
  @State private var selectedIssueID: String?
  @State private var reviewingBrokenLinks = false

  init(
    publishingFacade: WorkbenchPublishingFeatureFacade,
    store: WorkbenchStore,
    draftID: UUID?,
    isActive: Bool = true,
    onNavigateIssue: ((UUID, PublishReadinessTarget) -> Void)? = nil,
    onRequestAIFix: ((UUID, PublishReadinessTarget) -> Void)? = nil
  ) {
    self.publishingFacade = publishingFacade
    _drawerObservation = ObservedObject(wrappedValue: store.publishDrawerObservation)
    self.store = store
    self.draftID = draftID
    self.isActive = isActive
    self.onNavigateIssue = onNavigateIssue
    self.onRequestAIFix = onRequestAIFix
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      ScrollView {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          if !isRepositoryConfigured {
            repositorySetupNotice
          }
          if let draft = currentDraft {
            checks(for: draft)
            ArticlePublicationImpactView(store: store, draft: draft).id(draft.id)
          } else {
            Text("选择一篇文章即可查看它的发布检查。")
              .font(.workbenchBody)
              .foregroundStyle(.workbenchSecondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .padding(WorkbenchSpacing.control)
      }
      .accessibilityIdentifier("publish-drawer-scroll-content")
      Divider()
      footer
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(WorkbenchSurface.inspector)
    .onAppear(perform: refreshChecks)
    .onChange(of: draftID) {
      selectedIssueID = nil
      reviewingBrokenLinks = false
      refreshChecks()
    }
    .onChange(of: isActive) {
      reviewingBrokenLinks = false
      refreshChecks()
    }
    .onChange(of: store.activeProfileID) { reviewingBrokenLinks = false }
    .sheet(isPresented: $reviewingBrokenLinks) {
      if let draft = currentDraft {
        BrokenLinkReviewSheet(
          store: store, sourceID: draft.id, profileID: draft.siteProfileID,
          ownsContext: {
            isActive && currentDraft?.id == draft.id
              && store.activeProfileID == draft.siteProfileID
          })
      }
    }
    .articlePreflightRefresh(store: store, draftID: currentDraft?.id, isEnabled: isActive)
  }

  private var currentDraft: ArticleDraft? {
    PublishDrawerDraftPresentation.resolve(
      draftID: draftID, profileID: store.activeProfileID,
      draft: draftID.flatMap { store.draft(for: $0) })
  }

  private var isRepositoryConfigured: Bool {
    PublishDrawerConnectionPresentation.isWorktreeConfigured(store.activeProfile)
  }

  private func refreshChecks() {
    guard isActive, let draft = currentDraft else { return }
    store.prepareSEOSocialPreview(for: draft)
    store.scheduleImageWorkbenchReportRefresh(for: draft)
    publishingFacade.refreshPublishPreviewInBackground(for: draft)
  }

  private var header: some View {
    let title = currentDraft?.title ?? store.activeProfile.name
    let targetPath: String? = {
      guard let draft = currentDraft, !draft.isGeneralDraft else { return nil }
      return store.profile(for: draft).markdownPath(for: draft)
    }()
    return HStack(alignment: .top, spacing: WorkbenchSpacing.tight) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.workbenchBody.weight(.medium))
          .workbenchTruncatedTitle(title)
        if let targetPath, !targetPath.isEmpty {
          Text(targetPath)
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(targetPath)
        }
      }
      Spacer(minLength: WorkbenchSpacing.tight)
      Button {
        guard let draft = currentDraft else { return }
        Task {
          _ = await store.runPreflight(for: draft.id)
          refreshChecks()
        }
      } label: {
        Image(systemName: "arrow.clockwise")
      }
      .buttonStyle(.borderless)
      .disabled(currentDraft == nil)
      .help(String(localized: "重新运行发布检查"))
      .accessibilityLabel("重新运行发布检查")
    }
    .padding(WorkbenchSpacing.control)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("publish-drawer-header")
    .accessibilityLabel("发布检查")
    .accessibilityValue(title)
  }

  private var repositorySetupNotice: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      Label("还不能发布", systemImage: "xmark.octagon")
        .font(.workbenchBody.weight(.semibold)).foregroundStyle(WorkbenchTheme.risk)
      Text("发布会提交并推送本地 Git 仓库。请先在项目配置中选择本地仓库，并确认 origin 指向站点仓库。")
        .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      Button("打开项目配置", action: presentRepositorySettings)
        .buttonStyle(.link)
    }
    .padding(WorkbenchSpacing.control)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .accessibilityIdentifier("publish-inspector-connection-issue")
  }

  @ViewBuilder
  private func checks(for draft: ArticleDraft) -> some View {
    let readiness = ArticlePublishAttention.readiness(store: store, draft: draft)
    HStack(spacing: WorkbenchSpacing.control) {
      PublishDrawerAttentionSummary(
        blockingCount: readiness.isAwaitingPreflight ? 0 : readiness.blockingCount,
        pendingCount: ArticlePublishAttention.pendingCount(
          readiness: readiness, accountStatus: .passed),
        optimizationCount: readiness.optimizationCount,
        isReady: !readiness.isAwaitingPreflight && !readiness.isLoading
          && isRepositoryConfigured)
    }
    HStack {
      Button {
        reviewingBrokenLinks = true
      } label: {
        Label("审阅失效内链", systemImage: "link.badge.plus")
      }
      .controlSize(.small)
      .buttonStyle(.bordered)
      .disabled(!isActive)
      .accessibilityIdentifier("publish-checklist-broken-link-review")
      Spacer(minLength: 0)
    }
    PublishDrawerReadinessChecklist(
      presentation: readiness, selectedIssueID: $selectedIssueID,
      onNavigate: onNavigateIssue.map { callback in
        { issue in
          guard let draftID = issue.draftID, currentDraft?.id == draftID, isActive else { return }
          guard issue.canNavigate(using: store.cachedPreflightResult(for: draftID)) else {
            Task { _ = await store.ensurePreflight(for: draftID) }
            return
          }
          callback(draftID, issue.target)
        }
      },
      onRequestAIFix: onRequestAIFix.map { callback in
        { issue in
          guard let draftID = issue.draftID else { return }
          callback(draftID, issue.target)
        }
      },
      store: store
    )
  }

  private var footer: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      if let feedback = store.publishDrawerFeedback, feedback.status == .inProgress {
        Label(feedback.message, systemImage: "arrow.up.circle")
          .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
          .lineLimit(2)
          .accessibilityIdentifier("publish-drawer-feedback-message")
      }
      if let currentDraft, let command = publishCommandAction,
        command.currentArticleID == nil, let review = command.reviewInWriting
      {
        Button("回到写作，检查这篇") { review(currentDraft.id) }
          .workbenchProminentActionStyle()
          .disabled(command.isBusy || !isActive)
          .accessibilityIdentifier("publish-return-to-writing")
      } else {
        Button {
          publishCommandAction?.publishCurrentArticle()
        } label: {
          Label("发布这篇…", systemImage: "doc.badge.arrow.up")
            .frame(maxWidth: .infinity)
        }
        .workbenchProminentActionStyle()
        .disabled(
          currentDraft == nil || !isRepositoryConfigured
            || publishCommandAction?.canPublishCurrentArticle != true
        )
        .help("只提交并推送这篇文章和它的图片")
        .accessibilityIdentifier("publish-drawer-action-publish-current")
      }
      Divider()
      Button {
        publishCommandAction?.publishAll()
      } label: {
        Label("发布全部仓库改动…", systemImage: "paperplane")
          .frame(maxWidth: .infinity)
      }
      .disabled(!isRepositoryConfigured || publishCommandAction?.canPublishAll != true)
      .help("提交并推送仓库里的全部改动")
      .accessibilityIdentifier("publish-drawer-action-publish-all")
    }
    .padding(WorkbenchSpacing.control)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func presentRepositorySettings() {
    if let draftID = currentDraft?.id, let onNavigateIssue {
      onNavigateIssue(draftID, .repository)
      return
    }
    SettingsNavigation.present(
      destination: .token(.repository),
      workspaceAction: settingsWorkspaceCommandAction
    ) { openSettings() }
  }
}

struct BrokenLinkReviewSelection {
  var targets: [String] = []
  var target = ""
  var replacementID: UUID?

  mutating func reset(targets: [String]) {
    self.targets = targets
    target = targets.first ?? ""
    replacementID = nil
  }
}

private struct BrokenLinkReviewSheet: View {
  @Environment(\.dismiss) private var dismiss
  let store: WorkbenchStore
  let sourceID: UUID
  let profileID: UUID
  let ownsContext: () -> Bool
  @State private var selection = BrokenLinkReviewSelection()
  @State private var review: SiteBrokenLinkReview?
  @State private var feedback = ""

  private var candidates: [ArticleDraft] {
    store.drafts.filter {
      $0.id != sourceID && $0.belongs(toSiteProfileID: profileID)
        && !$0.isPrivate && !$0.isGeneralDraft
    }
    .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("审阅失效内链").font(.workbenchHeadline)
      if selection.targets.isEmpty {
        Text("当前没有可修复的失效内链。")
      } else {
        Picker("失效链接", selection: $selection.target) {
          ForEach(selection.targets, id: \.self) { Text($0).tag($0) }
        }
        Picker("替代文章", selection: $selection.replacementID) {
          Text("请选择").tag(Optional<UUID>.none)
          ForEach(candidates) { Text($0.title).tag(Optional($0.id)) }
        }
        Button("生成修复预览") {
          guard ownsContext(), let replacementID = selection.replacementID else {
            review = nil
            return
          }
          review = store.prepareBrokenLinkReview(
            sourceID: sourceID, replacementID: replacementID, brokenTarget: selection.target)
          feedback = review == nil ? String(localized: "内容已变化或目标不可用，请重新审阅。") : ""
        }
        .disabled(selection.replacementID == nil)
        if let review {
          Text(review.replacementRoute).textSelection(.enabled)
          ScrollView {
            Text(review.proposedBody).textSelection(.enabled).frame(
              maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxHeight: 240)
          Button("确认替换链接") {
            guard ownsContext() else {
              self.review = nil
              feedback = String(localized: "内容已变化或目标不可用，请重新审阅。")
              return
            }
            let saved = store.applyBrokenLinkReview(review)
            self.review = nil
            feedback =
              saved
              ? String(localized: "已保存到本地工作台，未提交或发布。")
              : String(localized: "未保存修复，请检查保存状态并重新审阅。")
            if saved { selection.reset(targets: store.brokenLinkTargets(for: sourceID)) }
          }
          .accessibilityIdentifier("broken-link-review-confirm")
        }
      }
      if !feedback.isEmpty { Text(feedback).accessibilityIdentifier("broken-link-review-feedback") }
      Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
    }
    .padding(WorkbenchSpacing.page)
    .frame(width: 620)
    .onAppear {
      selection.reset(targets: store.brokenLinkTargets(for: sourceID))
    }
    .onChange(of: selection.target) { review = nil }
    .onChange(of: selection.replacementID) { review = nil }
  }
}

struct ArticlePublicationImpactView: View {
  let store: WorkbenchStore
  let draft: ArticleDraft
  @State private var expanded = false
  @State private var impact: ArticlePublicationImpact?

  var body: some View {
    if ArticleLinkRecommendation.supports(draft, in: store.activeProfile),
      !store.privateContentDisplay(for: draft).isMasked
    {
      DisclosureGroup("发布影响预览", isExpanded: $expanded) {
        if expanded {
          VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
            if let impact {
              Text("按本站可见文章估算，实际提交以确认清单为准。")
                .foregroundStyle(.workbenchSecondary)
              paths(String(localized: "文章与附件"), impact.files)
              paths(String(localized: "待处理的旧地址"), impact.redirects)
              paths(String(localized: "可能共用的图片"), impact.sharedImages)
              paths(String(localized: "引用本文的文章"), impact.backlinks.map(\.sourceTitle))
            } else {
              ProgressView().controlSize(.small)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .task(id: store.draftMutationRevision) {
            impact = nil
            let profile = store.activeProfile
            let visible = store.drafts.filter { !store.privateContentDisplay(for: $0).isMasked }
            let target = draft
            let result = await Task.detached(priority: .utility) {
              ArticlePublicationImpact.make(for: target, among: visible, profile: profile)
            }.value
            guard !Task.isCancelled else { return }
            impact = result
          }
        }
      }.font(.workbenchMetadata)
        .accessibilityIdentifier("article-publication-impact")
    }
  }

  private func paths(_ label: String, _ values: [String]) -> some View {
    DisclosureGroup {
      ForEach(Array(values.enumerated()), id: \.offset) { item in
        Text(verbatim: item.element).textSelection(.enabled).fixedSize(
          horizontal: false, vertical: true)
      }
    } label: {
      HStack {
        Text(label)
        Text(verbatim: "\(values.count)").monospacedDigit()
      }
    }.disabled(values.isEmpty)
  }
}
