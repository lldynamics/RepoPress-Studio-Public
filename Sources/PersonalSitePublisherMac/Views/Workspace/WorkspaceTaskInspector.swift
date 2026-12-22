import AppKit
import PublishingCoreSupport
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

struct WorkspaceTaskInspector: View {
  let section: WorkspaceSection
  @Binding var draft: ArticleDraft
  let store: WorkbenchStore
  let rssStore: RSSReaderStore
  let presentation: ArticleInspectorPresentationState
  let prioritizesChecks: Bool

  init(
    section: WorkspaceSection,
    draft: Binding<ArticleDraft>,
    store: WorkbenchStore,
    rssStore: RSSReaderStore,
    presentation: ArticleInspectorPresentationState,
    prioritizesChecks: Bool = false
  ) {
    self.section = section
    _draft = draft
    self.store = store
    self.rssStore = rssStore
    self.presentation = presentation
    self.prioritizesChecks = prioritizesChecks
  }

  var body: some View {
    switch section {
    case .sync:
      RepositoryContextInspectorView(store: store)
    case .library, .rss:
      // Main-window library/reader inspectors are selection-driven and routed by MetadataColumn.
      EmptyView()
    case .writing, .contentHealth, .images:
      ArticleInspectorTabs(
        selectedTab: selectedTab,
        draft: $draft,
        store: store,
        rssStore: rssStore,
        section: section,
        availableTabs: availableTabs,
        presentation: presentation
      )
    }
  }

  private func initialTab(for section: WorkspaceSection) -> ArticleInspectorTab {
    #if DEBUG || SCREENSHOT_CAPTURE_BUILD
      if ScreenshotDemoDataService.isEnabledFromEnvironment,
        ScreenshotDemoDataService.requestedSurfaceFromEnvironment == .seoSocialPreview,
        section == .writing
      {
        return .seo
      }
    #endif
    if prioritizesChecks && ArticleInspectorTab.availableTabs(for: section).contains(.checks) {
      return .checks
    }
    if section == .writing,
      !store.knowledge.documents.contains(where: { !$0.isArchived && $0.allowsLocalSemanticIndex })
    {
      return .metadata
    }
    return ArticleInspectorTab.defaultTab(for: section)
  }

  private var availableTabs: [ArticleInspectorTab] {
    ArticleInspectorTab.availableTabs(for: section)
  }

  private var selectedTab: Binding<ArticleInspectorTab> {
    presentation.binding(
      for: draft.id,
      section: section,
      defaultTab: initialTab(for: section)
    )
  }
}

struct RepositoryContextInspectorView: View {
  let store: WorkbenchStore
  @ObservedObject private var statusState: WorkbenchPublishStatusFeatureFacade
  @Binding private var changedFileSelection: RepositoryChangedFileSelection?

  init(
    store: WorkbenchStore,
    changedFileSelection: Binding<RepositoryChangedFileSelection?> = .constant(nil)
  ) {
    self.store = store
    _statusState = ObservedObject(wrappedValue: store.publishStatus)
    _changedFileSelection = changedFileSelection
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: "arrow.left.arrow.right")
          .foregroundStyle(.workbenchSecondary)
        VStack(alignment: .leading, spacing: 2) {
          Text("仓库与发布详情栏")
            .font(.workbenchHeadline)
          Text("只显示当前阻断与文件变更")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
        Spacer()
      }
      .padding(WorkbenchSpacing.content)

      Divider()

      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          blockerSection
          selectedFileSection
        }
        .padding(WorkbenchSpacing.content)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("repository-context-inspector")
    .accessibilityLabel("仓库与发布详情栏")
  }

  @ViewBuilder
  private var blockerSection: some View {
    let issues = statusState.repositoryReport?.preflightIssues ?? []
    let repositoryFailureIsShownInOverview =
      store.repositoryOperationLifecycle?.readFailure != nil
      || statusState.repositoryReport?.hasGitDirectory == false
    if repositoryFailureIsShownInOverview {
      EmptyView()
    } else if let issue = issues.first(where: { $0.severity == .error })
      ?? issues.first(where: { $0.severity == .warning })
    {
      // Only an error blocks; a warning is shown under a neutral heading so the
      // card title never contradicts its own severity badge.
      inspectorCard(
        title: issue.severity == .error
          ? LocalizedStringKey("当前阻断") : LocalizedStringKey("需要注意"),
        systemImage: "exclamationmark.triangle"
      ) {
        SeverityBadge(severity: issue.severity)
        Text(issue.title)
          .font(.workbenchBody.weight(.medium))
        Text(issue.message)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    } else if let readiness = statusState.localPublishReadiness,
      readiness.blockingIssueCount > 0
    {
      inspectorCard(title: "当前阻断", systemImage: "checklist") {
        Text("当前文章有 \(readiness.blockingIssueCount) 个发布阻断项。")
          .font(.workbenchBody)
        Text("在“检查”中选择文章，可在详情栏直接处理检查结果。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    } else {
      Label("没有仓库或发布阻断", systemImage: "checkmark.circle")
        .foregroundStyle(WorkbenchTheme.success)
    }
  }

  @ViewBuilder
  private var selectedFileSection: some View {
    let report = statusState.repositoryReport
    let localFiles = report?.changedFiles ?? []
    let remoteFiles = report?.remoteChangedFiles ?? []
    let selection = RepositoryChangedFileSelectionPresentation.reconciledSelection(
      changedFileSelection,
      localFiles: localFiles,
      remoteFiles: remoteFiles
    )
    let file = RepositoryChangedFileSelectionPresentation.selectedFile(
      for: selection,
      localFiles: localFiles,
      remoteFiles: remoteFiles
    )

    inspectorCard(title: "当前文件", systemImage: "doc.text.magnifyingglass") {
      if let selection, let file {
        selectedFileDetails(file, source: selection.source)
          .onAppear { reconcileSelection(selection) }
      } else {
        Text("在主区域选择本地或远端文件后，这里会显示完整状态和可选差异。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .onAppear { reconcileSelection(nil) }
      }
    }
    .onChange(of: report) { _, newReport in
      reconcileSelection(
        RepositoryChangedFileSelectionPresentation.reconciledSelection(
          changedFileSelection,
          localFiles: newReport?.changedFiles ?? [],
          remoteFiles: newReport?.remoteChangedFiles ?? []
        )
      )
    }
  }

  private func selectedFileDetails(
    _ file: RepositoryChangedFile,
    source: RepositoryChangedFileSource
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(
        source.localizedDisplayName,
        systemImage: source == .local ? "desktopcomputer" : "arrow.down.doc"
      )
      .font(.workbenchMetadata.weight(.semibold))
      .foregroundStyle(.workbenchSecondary)
      WorkbenchPathIdentity(path: file.displayPath)
      LabeledContent("状态", value: file.status)
        .font(.workbenchMetadata.monospaced())
      LabeledContent("变更", value: file.kind.localizedDisplayName)
        .font(.workbenchMetadata)

      if let lineDiff = file.lineDiff {
        DisclosureGroup("完整差异") {
          ScrollView([.horizontal, .vertical]) {
            Text(lineDiff)
              .font(.workbenchMetadata.monospaced())
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxHeight: 260)
          .padding(.top, WorkbenchSpacing.icon)
        }
        .font(.workbenchMetadata.weight(.medium))
        .accessibilityIdentifier("repository-inspector-selected-file-diff")
      } else {
        Button {
          Task {
            _ = await store.repository.loadLineDiff(for: file, isRemote: source == .remote)
          }
        } label: {
          Label("读取完整差异", systemImage: "doc.text.magnifyingglass")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("repository-inspector-selected-file-load-diff")
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("当前选择的\(source.localizedDisplayName)文件")
    .accessibilityValue("\(file.displayPath)，\(file.status)，\(file.kind.localizedDisplayName)")
    .accessibilityIdentifier("repository-inspector-selected-file")
  }

  private func reconcileSelection(_ selection: RepositoryChangedFileSelection?) {
    guard changedFileSelection != selection else { return }
    changedFileSelection = selection
  }

  private func inspectorCard<Content: View>(
    title: LocalizedStringKey,
    systemImage: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(title, systemImage: systemImage)
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(.workbenchSecondary)
      content()
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.card, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
  }
}

extension ArticleInspectorTabs {
  func writingToolbar(using proxy: ScrollViewProxy) -> some View {
    let profile = store.profile(for: draft)
    let markdownPath = draft.isGeneralDraft ? nil : profile.markdownPath(for: draft)
    let repoRoot = profile.localRepositoryRootPath.trimmingCharacters(in: .whitespacesAndNewlines)
    let relativePath =
      draft.repositoryPath?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
      ?? markdownPath
    let candidateURL: URL? = {
      guard !draft.isGeneralDraft, !repoRoot.isEmpty, let relativePath, !relativePath.isEmpty else {
        return nil
      }
      let url = URL(fileURLWithPath: repoRoot).appendingPathComponent(relativePath)
      return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }()

    return ArticleInspectorWritingToolbar(
      markdownPath: markdownPath,
      existingFileURL: candidateURL,
      availableTabs: availableTabs,
      isTabExpanded: isExpanded,
      onJumpToTab: { tab in
        selectedTab = tab
        presentation.setExpanded(true, group: tab, for: draft.id, section: section)
        Task { @MainActor in
          await Task.yield()
          proxy.scrollTo(tab.informationAnchor, anchor: .top)
        }
      },
      onToggleAllGroups: {
        let shouldCollapse = availableTabs.filter(isExpanded).count >= 2
        for tab in availableTabs {
          presentation.setExpanded(!shouldCollapse, group: tab, for: draft.id, section: section)
        }
      }
    )
  }
}

struct ArticleInspectorWritingToolbar: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let markdownPath: String?
  let existingFileURL: URL?
  let availableTabs: [ArticleInspectorTab]
  let isTabExpanded: (ArticleInspectorTab) -> Bool
  let onJumpToTab: (ArticleInspectorTab) -> Void
  let onToggleAllGroups: () -> Void
  @State private var didCopyPath = false

  private var hasMultipleExpanded: Bool {
    availableTabs.filter(isTabExpanded).count >= 2
  }

  var body: some View {
    HStack(spacing: WorkbenchSpacing.tight) {
      if let markdownPath, !markdownPath.isEmpty {
        HStack(spacing: WorkbenchSpacing.tight) {
          Button {
            ClipboardWriter.copy(
              markdownPath,
              successMessage: String(localized: "已复制相对路径。"),
              announce: EditorAccessibilityAnnouncementCenter.announce
            ) { _ in
              didCopyPath = true
              Task { @MainActor in
                do {
                  try await Task.sleep(for: .seconds(1.5))
                  didCopyPath = false
                } catch {}
              }
            }
          } label: {
            Label {
              Text("复制相对路径")
                .lineLimit(1)
            } icon: {
              Image(systemName: didCopyPath ? "checkmark" : "doc.on.doc")
            }
            .font(.workbenchMetadata)
            .foregroundStyle(didCopyPath ? WorkbenchTheme.success : WorkbenchTheme.secondaryText)
            .frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .help(didCopyPath ? String(localized: "已复制相对路径") : markdownPath)
          .accessibilityLabel(String(localized: "复制相对路径"))
          .accessibilityValue(markdownPath)
          .accessibilityIdentifier("article-inspector-copy-path")

          if let existingFileURL {
            Button {
              NSWorkspace.shared.activateFileViewerSelecting([existingFileURL])
            } label: {
              Image(systemName: "folder")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
                .frame(minWidth: 24, minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
            .help(String(localized: "在访达中显示"))
            .accessibilityLabel(String(localized: "在访达中显示"))
            .accessibilityIdentifier("article-inspector-reveal-in-finder")
          }
        }
      }

      Spacer(minLength: 0)
      HStack(spacing: WorkbenchSpacing.tight) {
        ForEach(availableTabs) { tab in
          let expanded = isTabExpanded(tab)
          Button {
            onJumpToTab(tab)
          } label: {
            Image(systemName: tab.systemImage)
              .font(.workbenchBody)
              .foregroundStyle(
                expanded
                  ? AnyShapeStyle(workbenchAccentColor) : AnyShapeStyle(.workbenchSecondary)
              )
              .frame(width: 26, height: 26)
              .contentShape(Rectangle())
          }
          .buttonStyle(
            WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.bubble)
          )
          .help(String(localized: "定位到\(tab.informationTitle)"))
          .accessibilityLabel(String(localized: "定位到\(tab.informationTitle)"))
          .accessibilityIdentifier("article-inspector-jump-\(tab.rawValue)")
        }

        Button(action: onToggleAllGroups) {
          Image(
            systemName: hasMultipleExpanded
              ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
          )
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .frame(width: WorkbenchIconSize.section, height: WorkbenchIconSize.section)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .help(hasMultipleExpanded ? String(localized: "全部收起分组") : String(localized: "全部展开分组"))
        .accessibilityLabel(
          hasMultipleExpanded ? String(localized: "全部收起分组") : String(localized: "全部展开分组")
        )
        .accessibilityIdentifier("article-inspector-toggle-all-groups")
      }
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.tight)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("article-inspector-writing-toolbar")
  }
}

struct InspectorFrontMatterPreviewSection: View {
  let frontMatterPreview: String
  @Binding var isExpanded: Bool
  @State private var didCopy = false

  var body: some View {
    InspectorDisclosureSection(
      "文章头信息",
      detail: "Front Matter",
      isExpanded: $isExpanded
    ) {
      HStack {
        Spacer(minLength: 0)
        Button {
          ClipboardWriter.copy(
            frontMatterPreview,
            successMessage: String(localized: "已复制 Front Matter。"),
            announce: EditorAccessibilityAnnouncementCenter.announce
          ) { _ in
            didCopy = true
            Task { @MainActor in
              do {
                try await Task.sleep(for: .seconds(1.5))
                didCopy = false
              } catch {}
            }
          }
        } label: {
          Label(
            didCopy ? String(localized: "已复制") : String(localized: "复制 Front Matter"),
            systemImage: didCopy ? "checkmark" : "doc.on.doc"
          )
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
        .accessibilityIdentifier("seo-copy-front-matter-button")
      }

      ScrollView(.vertical) {
        Text(frontMatterPreview)
          .font(.workbenchMetadata.monospaced())
          .textSelection(.enabled)
          .padding(WorkbenchSpacing.control)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 220)
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
    }
  }
}

struct WorkspaceTaskChecksSection: View {
  let state: WorkspaceTaskChecksState
  let actions: WorkspaceTaskChecksActions
  @Environment(\.showPublishChecks) private var showPublishChecks

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      InspectorSection("摘要") {
        InspectorStatRow(title: "错误", value: "\(state.errorCount)", systemImage: "xmark.octagon")
        InspectorStatRow(
          title: "警告", value: "\(state.warningCount)", systemImage: "exclamationmark.triangle")
        InspectorStatRow(
          title: "公开风险", value: state.publicRisk.statusTitle,
          systemImage: state.publicRisk.isClear ? "lock.open" : "lock.shield")

        Button {
          actions.rerunPreflight()
        } label: {
          Label("重新检查", systemImage: "arrow.clockwise")
        }
        .controlSize(.small)
      }

      InspectorSection("公开风险") {
        publicRiskSummaryBlock(state.publicRisk)
      }

      if let deploymentStatus = state.deploymentStatus,
        deploymentStatus.level == .failed
          || deploymentStatus.level == .running
          || deploymentStatus.signals.contains(where: { !$0.logExcerpt.isEmpty })
      {
        WorkspaceDeploymentLogInspectorSection(
          snapshot: deploymentStatus, sourceContext: state.deploymentSourceContext)
      }

      InspectorSection("问题") {
        if state.issues.isEmpty {
          Label("当前文章检查通过", systemImage: "checkmark.circle")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        } else {
          PublishChecksLink(
            summary: String(
              localized: "\(state.errorCount) 个错误 · \(state.warningCount) 个警告"),
            action: showPublishChecks
          )
        }
      }
    }
  }

  private func publicRiskSummaryBlock(_ summary: PublicRiskSummary) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Image(systemName: summary.isClear ? "lock.open" : "lock.shield")
          .foregroundStyle(
            summary.isClear
              ? WorkbenchTheme.neutral
              : (summary.errorCount > 0 ? WorkbenchTheme.risk : WorkbenchTheme.warning)
          )
          .frame(width: 16)
        VStack(alignment: .leading, spacing: 2) {
          Text(summary.statusTitle)
            .font(.workbenchBody.weight(.medium))
          Text(summary.statusMessage)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(3)
        }
      }

      if !summary.isClear {
        HStack(spacing: 10) {
          Label("\(summary.errorCount) 错误", systemImage: "xmark.octagon")
            .foregroundStyle(
              summary.errorCount > 0 ? WorkbenchTheme.risk : WorkbenchTheme.secondaryText)
          Label("\(summary.warningCount) 警告", systemImage: "exclamationmark.triangle")
            .foregroundStyle(
              summary.warningCount > 0 ? WorkbenchTheme.warning : WorkbenchTheme.secondaryText)
        }
        .font(.workbenchMetadata)

        ForEach(summary.issues.prefix(3)) { issue in
          let issueTitle = "\(issue.severity.localizedDisplayName) · \(issue.title)"
          Text(issueTitle)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .workbenchTruncatedTitle(issueTitle)
        }
      }
    }
    .padding(WorkbenchSpacing.control)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
  }
}

/// Article issues are listed and fixed only in 发布检查; other surfaces link there.
