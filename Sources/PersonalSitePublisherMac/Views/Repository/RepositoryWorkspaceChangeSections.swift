import AppKit
import PublishingWorkbenchCore
import SwiftUI

extension RepositoryWorkspaceView {
  @ViewBuilder
  var changedFiles: some View {
    if let report = store.repositoryReport {
      let summary = repositoryChangeSummary(for: report)
      let importableArticleCount = importableChangedArticleCount(for: report)

      VStack(alignment: .leading, spacing: 10) {
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .firstTextBaseline, spacing: 12) {
            localChangesHeading
            Spacer(minLength: 12)
            localChangesHeaderActions(
              importableArticleCount: importableArticleCount,
              publishRelevantCount: summary.publishRelevantCount
            )
          }

          VStack(alignment: .leading, spacing: 10) {
            localChangesHeading
            localChangesHeaderActions(
              importableArticleCount: importableArticleCount,
              publishRelevantCount: summary.publishRelevantCount
            )
          }
        }

        if summary.totalCount > 0 {
          LazyVGrid(columns: repositoryMetricGridColumns, spacing: 8) {
            MetricTile(title: "文章", value: "\(summary.articleCount)", systemImage: "doc.text")
            MetricTile(title: "图片", value: "\(summary.imageCount)", systemImage: "photo")
            MetricTile(
              title: "配置", value: "\(summary.configurationCount)", systemImage: "gearshape")
            MetricTile(title: "其他", value: "\(summary.otherCount)", systemImage: "ellipsis")
          }
        }

        if report.changedFiles.isEmpty {
          Text("当前工作树没有变更。")
            .foregroundStyle(.workbenchSecondary)
        } else {
          LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(RepositoryChangedFileRole.allCases, id: \.self) { role in
              let files = report.changedFiles(
                role: role,
                contentRoot: store.activeProfile.contentRoot,
                assetRoot: store.activeProfile.assetRoot
              )

              if !files.isEmpty {
                LazyVStack(alignment: .leading, spacing: 8) {
                  Text("\(role.localizedDisplayName)变更")
                    .font(.workbenchMetadata.weight(.semibold))
                    .foregroundStyle(.workbenchSecondary)

                  ForEach(files) { file in
                    RepositoryChangedFileDisclosureRow(
                      file: file,
                      source: .local,
                      profile: store.activeProfile,
                      upstreamName: nil,
                      selection: $changedFileSelection
                    ) {
                      localChangedFileIdentity(file)
                    } actions: {
                      localChangedFileActions(file)
                    } loadLineDiff: {
                      _ = await store.repository.loadLineDiff(for: file, isRemote: false)
                    } diffActions: {
                      EmptyView()
                    }
                    Divider()
                  }
                }
              }
            }
          }
        }
      }
      .padding(WorkbenchSpacing.content)
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
      )
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("repository-section-local-changes")
    }
  }

  private var localChangesHeading: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text("本地文件变更")
        .font(.workbenchHeadline)
      Text("检查这台 Mac 上尚未发布的文章、图片和配置修改。")
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)
    }
  }

  private func localChangesHeaderActions(
    importableArticleCount: Int,
    publishRelevantCount: Int
  ) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10) {
        localArticleImportButton(importableArticleCount: importableArticleCount)
        localPublishRelevantCount(publishRelevantCount)
      }

      VStack(alignment: .leading, spacing: 7) {
        localArticleImportButton(importableArticleCount: importableArticleCount)
        localPublishRelevantCount(publishRelevantCount)
      }
    }
  }

  private func localArticleImportButton(importableArticleCount: Int) -> some View {
    Button {
      Task {
        await store.importChangedArticleDraftsFromLocalRepository()
      }
    } label: {
      Label("导入文章变更", systemImage: "tray.and.arrow.down")
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .buttonStyle(.bordered)
    .disabled(importableArticleCount == 0)
    .accessibilityLabel("导入本地文章变更")
    .accessibilityValue(String(localized: "\(importableArticleCount) 篇可导入"))
    .accessibilityIdentifier("repository-local-import-articles")
  }

  private func localPublishRelevantCount(_ count: Int) -> some View {
    Text("\(count) 个发布相关变更")
      .font(.workbenchBody)
      .foregroundStyle(.workbenchSecondary)
      .accessibilityLabel("发布相关本地变更")
      .accessibilityValue(String(localized: "\(count) 个"))
      .accessibilityIdentifier("repository-local-publish-relevant-count")
  }

  private func localChangedFileIdentity(_ file: RepositoryChangedFile) -> some View {
    let badgeColor = changeBadgeColor(for: file.kind)
    return HStack(spacing: 10) {
      Text(file.kind.localizedDisplayName)
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(badgeColor)
        .padding(.horizontal, WorkbenchSpacing.tight)
        .padding(.vertical, 2)
        .background(badgeColor.opacity(0.12), in: Capsule())
      WorkbenchPathIdentity(path: file.path)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("repository-local-file-\(file.accessibilityIdentifierToken)-identity")
  }

  private func changeBadgeColor(for kind: RepositoryChangeKind) -> Color {
    switch kind {
    case .added, .untracked: WorkbenchTheme.success
    case .deleted: WorkbenchTheme.risk
    case .modified, .renamed, .other: WorkbenchTheme.info
    }
  }

  private func localChangedFileActions(_ file: RepositoryChangedFile) -> some View {
    let matchedDraftID = matchingDraftID(forChangedPath: file.path)
    let existingURL = file.kind == .deleted ? nil : changedFileRepositoryURL(file)
    return HStack(spacing: WorkbenchSpacing.icon) {
      if let matchedDraftID {
        Button {
          _ = store.focusDraft(matchedDraftID, section: .writing)
        } label: {
          Image(systemName: "square.and.pencil")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .padding(2)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help(String(localized: "编辑文章"))
        .accessibilityLabel(String(localized: "编辑文章"))
        .accessibilityIdentifier(
          "repository-local-file-\(file.accessibilityIdentifierToken)-open-draft")
      }

      if existingURL != nil {
        Button {
          revealChangedFileInFinder(file)
        } label: {
          Image(systemName: "folder")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .padding(2)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help(String(localized: "在访达中显示"))
        .accessibilityLabel(String(localized: "在访达中显示"))
        .accessibilityIdentifier(
          "repository-local-file-\(file.accessibilityIdentifierToken)-reveal")
      }

      Button {
        copy(file.path, message: String(localized: "已复制相对路径"))
      } label: {
        Image(systemName: "doc.on.doc")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .padding(2)
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
      .help(String(localized: "复制相对路径"))
      .accessibilityLabel(String(localized: "复制相对路径"))
      .accessibilityIdentifier(
        "repository-local-file-\(file.accessibilityIdentifierToken)-copy-path")

      Text(file.status)
        .font(.workbenchMetadata.monospaced())
        .foregroundStyle(.workbenchSecondary)
        .accessibilityLabel("本地文件状态")
        .accessibilityValue(file.status)
        .accessibilityIdentifier(
          "repository-local-file-\(file.accessibilityIdentifierToken)-status")
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("repository-local-file-\(file.accessibilityIdentifierToken)-actions")
  }

  func repositoryChangeSummary(for report: RepositoryScanReport) -> RepositoryChangeSummary {
    report.changeSummary(
      contentRoot: store.activeProfile.contentRoot,
      assetRoot: store.activeProfile.assetRoot
    )
  }

  func importableChangedArticleCount(for report: RepositoryScanReport) -> Int {
    report.changedFiles(
      role: .article,
      contentRoot: store.activeProfile.contentRoot,
      assetRoot: store.activeProfile.assetRoot
    )
    .filter { $0.kind != .deleted }
    .count
  }

}

struct RepositoryChangedFileDisclosureRow<Identity: View, Actions: View, DiffActions: View>: View {
  let file: RepositoryChangedFile
  let source: RepositoryChangedFileSource
  let profile: SiteProfile
  let upstreamName: String?
  @Binding var selection: RepositoryChangedFileSelection?
  @ViewBuilder let identity: () -> Identity
  @ViewBuilder let actions: () -> Actions
  let loadLineDiff: () async -> Void
  @ViewBuilder let diffActions: () -> DiffActions
  @Environment(\.workbenchAccentColor) private var accentColor
  @State private var isDiffExpanded = false
  @State private var isLoadingLineDiff = false
  @State private var showsFullDiff = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) {
          identityButton
          Spacer(minLength: 12)
          rowActions
        }

        VStack(alignment: .leading, spacing: 8) {
          identityButton
          rowActions
        }
      }

      if isDiffExpanded {
        VStack(alignment: .leading, spacing: 8) {
          if let lineDiff = file.lineDiff {
            ViewThatFits(in: .horizontal) {
              HStack {
                diffPreviewNotice
                Spacer(minLength: 8)
                fullDiffButton
              }
              VStack(alignment: .leading, spacing: 6) {
                diffPreviewNotice
                fullDiffButton
              }
            }
            if source == .remote {
              diffPreviewBlock(lineDiff: lineDiff)
                .accessibilityLabel("远端 diff 预览")
                .accessibilityValue(file.path)
                .accessibilityIdentifier(
                  "repository-remote-file-\(file.accessibilityIdentifierToken)-diff")
            } else {
              diffPreviewBlock(lineDiff: lineDiff)
                .accessibilityLabel("本地 diff 预览")
                .accessibilityValue(file.path)
                .accessibilityIdentifier(
                  "repository-local-file-\(file.accessibilityIdentifierToken)-diff")
            }
            diffActions()
          } else {
            if isLoadingLineDiff {
              ProgressView("正在读取差异…")
                .controlSize(.small)
                .accessibilityIdentifier(
                  "repository-\(source.rawValue)-file-\(file.accessibilityIdentifierToken)-loading-diff"
                )
            } else {
              Text("没有可显示的文本差异。")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
            }
          }
        }
      }
    }
    .padding(WorkbenchSpacing.tight)
    .background(
      isSelected ? accentColor.opacity(WorkbenchOpacity.selectionBackground) : Color.clear,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
    )
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityValue(isSelected ? "已选择" : "未选择")
    .accessibilityIdentifier(
      "repository-\(source.rawValue)-file-\(file.accessibilityIdentifierToken)"
    )
    .sheet(isPresented: $showsFullDiff) {
      RepositoryFullDiffSheet(
        file: file, profile: profile, source: source, upstreamName: upstreamName
      )
      .id(profile.id)
    }
  }

  private var diffPreviewNotice: some View {
    Text("差异预览（最多 16 行）")
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
  }

  private var fullDiffButton: some View {
    Button("查看完整差异") {
      selectFile()
      showsFullDiff = true
    }
    .buttonStyle(.link)
    .accessibilityIdentifier(
      "repository-\(source.rawValue)-file-\(file.accessibilityIdentifierToken)-full-diff"
    )
  }

  @ViewBuilder
  private var rowActions: some View {
    HStack(spacing: 8) {
      actions()
      Button {
        selectFile()
        isDiffExpanded.toggle()
        if isDiffExpanded, file.lineDiff == nil {
          isLoadingLineDiff = true
          Task {
            await loadLineDiff()
            isLoadingLineDiff = false
          }
        }
      } label: {
        Label(
          isDiffExpanded ? String(localized: "收起差异") : String(localized: "预览差异"),
          systemImage: isDiffExpanded ? "chevron.up" : "chevron.down"
        )
      }
      .buttonStyle(.borderless)
      .accessibilityValue(isDiffExpanded ? "已展开" : "已收起")
      .accessibilityIdentifier(
        "repository-\(source.rawValue)-file-\(file.accessibilityIdentifierToken)-toggle-diff"
      )
    }
  }

  private var identityButton: some View {
    Button(action: selectFile) {
      identity()
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .contentShape(Rectangle())
    .accessibilityLabel("选择\(source.localizedDisplayName)文件")
    .accessibilityValue(isSelected ? "已选择：\(file.displayPath)" : file.displayPath)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier(
      "repository-\(source.rawValue)-file-\(file.accessibilityIdentifierToken)-select"
    )
  }

  private var isSelected: Bool {
    selection == RepositoryChangedFileSelection(source: source, file: file)
  }

  private func selectFile() {
    selection = RepositoryChangedFileSelection(source: source, file: file)
  }

  private func diffPreviewBlock(lineDiff: String) -> some View {
    let previewLines = Array(RepositoryDiffPresentation.parse(lineDiff).lines.prefix(16))
    return VStack(alignment: .leading, spacing: 1) {
      ForEach(previewLines) { line in
        Text(verbatim: line.text.isEmpty ? " " : line.text)
          .font(.workbenchMetadata.monospaced())
          .foregroundStyle(previewDiffForeground(line.kind))
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, WorkbenchSpacing.tight)
          .padding(.vertical, 1)
          .background(previewDiffBackground(line.kind))
      }
    }
    .textSelection(.enabled)
    .padding(WorkbenchSpacing.icon)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
  }

  private func previewDiffForeground(_ kind: RepositoryDiffPresentation.LineKind) -> Color {
    switch kind {
    case .addition: WorkbenchTheme.success
    case .deletion: WorkbenchTheme.risk
    case .hunkHeader: WorkbenchTheme.info
    case .metadata: WorkbenchTheme.secondaryText
    case .context: .primary
    }
  }

  private func previewDiffBackground(_ kind: RepositoryDiffPresentation.LineKind) -> Color {
    switch kind {
    case .addition: WorkbenchTheme.success.opacity(0.08)
    case .deletion: WorkbenchTheme.risk.opacity(0.08)
    case .hunkHeader: WorkbenchTheme.info.opacity(0.08)
    case .metadata, .context: .clear
    }
  }
}
