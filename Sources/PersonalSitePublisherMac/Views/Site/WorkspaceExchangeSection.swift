import PublishingBackupCore
import PublishingWorkbenchCore
import SwiftUI

@MainActor
struct WorkspaceExchangeSection: View {
  let store: WorkbenchStore

  @State private var workspaceExchangePreview: WorkspaceExchangePreview?
  @State private var isExchangingWorkspace = false
  @State private var operationMessage: String?
  @State private var operationError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("站点与草稿交换")
        .font(.workbenchHeadline)
      Text("在设备之间导出或导入站点配置、文章草稿和附件。导入会先预览，确认后作为新草稿写入。")
        .font(.workbenchBody)
        .fixedSize(horizontal: false, vertical: true)

      Text("交换文件使用 v2，保留原始 Front Matter 和自定义字段；另一台设备需要支持此版本。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)

      Text("此处不包含私人笔记。笔记请在资料库的“笔记同步与备份”中管理。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)

      WorkbenchFlowLayout(spacing: WorkbenchSpacing.control, lineSpacing: WorkbenchSpacing.control)
      {
        Button("导出站点与草稿…", systemImage: "square.and.arrow.up") {
          exportWorkspaceExchange()
        }
        Button("导入站点与草稿…", systemImage: "square.and.arrow.down") {
          previewWorkspaceExchangeImport()
        }
      }
      .disabled(isExchangingWorkspace)

      if isExchangingWorkspace {
        ProgressView {
          Text("正在读取或写入跨端交换文件…")
        }
        .controlSize(.small)
      }

      if let operationMessage {
        AccessibleStatusMessage(message: operationMessage, severity: .success)
          .textSelection(.enabled)
      }
      if let operationError {
        AccessibleStatusMessage(message: operationError, severity: .error)
          .textSelection(.enabled)
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .overlay(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .strokeBorder(WorkbenchBorderStyle.hairline, lineWidth: 1)
    )
    .sheet(item: $workspaceExchangePreview) { preview in
      WorkspaceExchangeRestorePreviewSheet(preview: preview, store: store) { count in
        operationMessage = String(localized: "已将 \(count.formatted()) 篇文章作为新草稿导入。")
      }
    }
  }

  private func exportWorkspaceExchange() {
    guard !isExchangingWorkspace else { return }
    isExchangingWorkspace = true
    Task { @MainActor in
      defer { isExchangingWorkspace = false }
      guard let destinationURL = await WorkspaceExchangeFilePanel.chooseExportDestination() else {
        return
      }
      operationMessage = nil
      operationError = nil
      do {
        let data = try await store.makeWorkspaceExchangeData()
        try await Task.detached(priority: .utility) {
          try WorkspaceExchangeFilePanel.writePackageData(data, to: destinationURL)
        }.value
        operationMessage = String(
          localized: "跨端交换文件已写入所选位置：\(destinationURL.lastPathComponent)。"
        )
      } catch {
        operationError = error.localizedDescription
      }
    }
  }

  private func previewWorkspaceExchangeImport() {
    guard !isExchangingWorkspace else { return }
    isExchangingWorkspace = true
    Task { @MainActor in
      defer { isExchangingWorkspace = false }
      guard let sourceURL = await WorkspaceExchangeFilePanel.chooseImportSource() else { return }
      operationMessage = nil
      operationError = nil
      do {
        let data = try await Task.detached(priority: .utility) {
          try WorkspaceExchangeFilePanel.readPackageData(from: sourceURL)
        }.value
        workspaceExchangePreview = try await store.previewWorkspaceExchange(data: data)
      } catch {
        operationError = error.localizedDescription
      }
    }
  }
}

struct ContentMigrationSupportingSections: View {
  let plan: ContentMigrationPlan
  let onCopyRedirects: () -> Void
  let onExportRedirects: () -> Void
  @State private var showsAllImageMappings = false
  @State private var showsAllRedirects = false

  var body: some View {
    imageMappings
    redirects
    warnings
  }

  @ViewBuilder
  private var imageMappings: some View {
    if !plan.imageMappings.isEmpty {
      let visibleMappings =
        showsAllImageMappings ? plan.imageMappings : Array(plan.imageMappings.prefix(5))
      VStack(alignment: .leading, spacing: 8) {
        Text("图片路径映射")
          .font(.workbenchHeadline)
        Text("迁移计划只改写文章中的引用；图片本体仍需复制或下载到目标目录。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        ForEach(visibleMappings) { mapping in
          let pathMapping = "\(mapping.sourcePath)  →  \(mapping.targetPath)"
          Text(pathMapping)
            .font(.workbenchMetadata.monospaced())
            .workbenchTruncatedIdentity(pathMapping)
        }
        if plan.imageMappings.count > 5 {
          HStack(spacing: WorkbenchSpacing.control) {
            if !showsAllImageMappings {
              Text("另有 \(plan.imageMappings.count - 5) 条图片路径映射。")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
            }
            Button(
              showsAllImageMappings
                ? "收起映射列表"
                : "显示全部 \(plan.imageMappings.count) 条映射"
            ) {
              showsAllImageMappings.toggle()
            }
            .buttonStyle(.link)
            .font(.workbenchMetadata)
          }
        }
      }
    }
  }

  @ViewBuilder
  private var redirects: some View {
    if !plan.redirects.isEmpty {
      let visibleRedirects =
        showsAllRedirects ? plan.redirects : Array(plan.redirects.prefix(5))
      VStack(alignment: .leading, spacing: 8) {
        ViewThatFits(in: .horizontal) {
          HStack {
            Text("重定向候选")
              .font(.workbenchHeadline)
            Spacer(minLength: 0)
            redirectActions
          }

          VStack(alignment: .leading, spacing: 8) {
            Text("重定向候选")
              .font(.workbenchHeadline)
            redirectActions
          }
        }
        ForEach(visibleRedirects) { redirect in
          let redirectMapping = "\(redirect.sourcePath)  →  \(redirect.targetPath)"
          Text(redirectMapping)
            .font(.workbenchMetadata.monospaced())
            .workbenchTruncatedIdentity(redirectMapping)
        }
        if plan.redirects.count > 5 {
          HStack(spacing: WorkbenchSpacing.control) {
            if !showsAllRedirects {
              Text("另有 \(plan.redirects.count - 5) 条重定向候选。")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
            }
            Button(
              showsAllRedirects
                ? "收起重定向列表"
                : "显示全部 \(plan.redirects.count) 条重定向"
            ) {
              showsAllRedirects.toggle()
            }
            .buttonStyle(.link)
            .font(.workbenchMetadata)
          }
        }
      }
    }
  }

  private var redirectActions: some View {
    HStack(spacing: 8) {
      Button("复制 CSV", action: onCopyRedirects)
        .controlSize(.small)
      Button("导出 CSV", action: onExportRedirects)
        .controlSize(.small)
    }
  }

  @ViewBuilder
  private var warnings: some View {
    if !plan.warnings.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        Text("注意")
          .font(.workbenchHeadline)
        ForEach(plan.warnings, id: \.self) { warning in
          Label(warning, systemImage: "exclamationmark.triangle")
            .font(.workbenchMetadata)
            .foregroundStyle(WorkbenchTheme.warning)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }
}

extension WorkspaceExchangeRestorePreviewSheet {
  struct ReviewInput: Equatable {
    let previewID: UUID
    let mappings: [UUID: WorkspaceExchangeProfileMapping]
    let slugs: [UUID: String]
    let skipped: Set<UUID>
    let profiles: [SiteProfile]
    let revision: UInt64
  }

  struct PathReview {
    let input: ReviewInput
    let conflicts: [UUID: WorkspaceExchangePublishPathConflict]
    let error: String?

    static func evaluate(
      input: ReviewInput, package: WorkspaceExchangePackage, drafts: [ArticleDraft]
    ) async -> Self? {
      do {
        if !input.slugs.isEmpty { try await Task.sleep(for: .milliseconds(160)) }
        let rows = try await WorkspaceExchangePathConflictService.previewConflicts(
          package: package, profileMappings: input.mappings, slugOverrides: input.slugs,
          skippedDraftIDs: input.skipped, existingProfiles: input.profiles, existingDrafts: drafts)
        return Self(
          input: input,
          conflicts: Dictionary(uniqueKeysWithValues: rows.map { ($0.sourceDraftID, $0) }),
          error: nil)
      } catch {
        guard !Task.isCancelled else { return nil }
        return Self(input: input, conflicts: [:], error: error.localizedDescription)
      }
    }
  }
}
