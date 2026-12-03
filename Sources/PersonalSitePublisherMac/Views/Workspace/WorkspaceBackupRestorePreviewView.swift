import PublishingBackupCore
import PublishingWorkbenchCore
import SwiftUI

struct WorkspaceBackupArticleSelectionView: View {
  @ObservedObject var dataManagement: WorkbenchDataManagementFeatureFacade
  let backupPreview: WorkspaceBackupPreview
  let requiresCompatibilityConfirmation: Bool
  let compatibilityMessage: String

  @Environment(\.dismiss) private var dismiss
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @State private var selectionPreview: WorkspaceBackupArticleSelectionPreview?
  @State private var selectedDraftIDs = Set<UUID>()
  @State private var searchText = ""
  @State private var isLoading = false
  @State private var isRestoring = false
  @State private var errorMessage: String?
  @State private var successMessage: String?
  @State private var isCompatibilityConfirmationPresented = false
  @State private var restoreTask: Task<Void, Never>?

  private var backupURL: URL { backupPreview.backupURL }

  private var filteredArticles: [WorkspaceBackupArticleSummary] {
    guard let articles = selectionPreview?.articles else { return [] }
    guard !searchText.isEmpty else { return articles }
    return articles.filter { $0.title.localizedCaseInsensitiveContains(searchText) }
  }

  private var allVisibleIDs: Set<UUID> { Set(filteredArticles.map(\.id)) }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text("选择文章恢复")
            .font(.workbenchTitle2.weight(.semibold))
          Text(backupURL.lastPathComponent)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .textSelection(.enabled)
        }
        Spacer()
        if isLoading || isRestoring { ProgressView().controlSize(.small) }
      }

      if let selectionPreview {
        Text("只会读取所选文章的当前版本，并将其恢复为新建的仅本地草稿；现有文章、设置和历史记录不会改变。缺失附件会保留元数据。")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)

        HStack(spacing: 12) {
          Text(String(format: String(localized: "已选择 %@ 篇文章"), selectedDraftIDs.count.formatted()))
          Spacer()
          Button("全选") { selectedDraftIDs = allVisibleIDs }
            .disabled(filteredArticles.isEmpty || isRestoring || successMessage != nil)
          Button("清空") { selectedDraftIDs.removeAll() }
            .disabled(selectedDraftIDs.isEmpty || isRestoring || successMessage != nil)
        }
        .font(.workbenchBody)

        if selectionPreview.articles.isEmpty {
          EmptyStateView(
            title: "备份中没有可恢复的文章",
            systemImage: "doc.text.magnifyingglass",
            density: .compactPane
          )
        } else {
          TextField("搜索文章", text: $searchText)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("搜索文章")
            .disabled(isRestoring || successMessage != nil)
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
              ForEach(filteredArticles) { article in
                Button {
                  toggle(article.id)
                } label: {
                  HStack(alignment: .top, spacing: 10) {
                    Image(
                      systemName: selectedDraftIDs.contains(article.id)
                        ? "checkmark.circle.fill" : "circle"
                    )
                    .foregroundStyle(
                      selectedDraftIDs.contains(article.id)
                        ? workbenchAccentColor : WorkbenchTheme.secondaryText)
                    VStack(alignment: .leading, spacing: 3) {
                      Text(article.title).frame(maxWidth: .infinity, alignment: .leading)
                      Text(attachmentSummary(for: article))
                        .font(.workbenchMetadata)
                        .foregroundStyle(
                          article.unresolvedAttachmentCount > 0
                            ? WorkbenchTheme.warning : WorkbenchTheme.secondaryText)
                    }
                  }
                  .contentShape(Rectangle())
                }
                .buttonStyle(
                  WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control)
                )
                .disabled(isRestoring || successMessage != nil)
                .padding(.vertical, WorkbenchSpacing.tight)
                .accessibilityValue(selectedDraftIDs.contains(article.id) ? "已选择" : "未选择")
              }
            }
          }
          .frame(maxHeight: 300)
        }
      } else if isLoading {
        ProgressView("正在读取备份文章…")
      }

      if let errorMessage {
        AccessibleStatusMessage(message: errorMessage, severity: .error)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let successMessage {
        AccessibleStatusMessage(
          message: successMessage, severity: .success, announcesNonUrgentStatus: true
        )
        .fixedSize(horizontal: false, vertical: true)
      }
      if !dataManagement.canRestoreBackupArticles {
        AccessibleStatusMessage(
          message: String(localized: "当前工作台暂不可写入，无法恢复文章。"), severity: .warning)
      }

      HStack {
        Spacer()
        Button(isRestoring ? "取消恢复" : "取消") {
          if isRestoring {
            restoreTask?.cancel()
          }
          dismiss()
        }
        .keyboardShortcut(.cancelAction)
        .disabled(false)
        if successMessage != nil {
          Button("完成") { dismiss() }
            .keyboardShortcut(.defaultAction)
        } else {
          Button("恢复所选文章") { requestRestore() }
            .keyboardShortcut(.defaultAction)
            .disabled(
              selectedDraftIDs.isEmpty || isRestoring || isLoading
                || !dataManagement.canRestoreBackupArticles)
        }
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(width: 620)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace-backup-article-selection")
    .task { await loadPreview() }
    .onDisappear { restoreTask?.cancel() }
    .onChange(of: dataManagement.canRestoreBackupArticles) { _, canRestore in
      if !canRestore {
        selectionPreview = nil
        selectedDraftIDs.removeAll()
        dismiss()
      }
    }
    .alert(String(localized: "版本兼容性提示"), isPresented: $isCompatibilityConfirmationPresented) {
      Button("仍然恢复") { restoreSelectedArticles() }
      Button("取消", role: .cancel) {}
    } message: {
      Text(compatibilityMessage)
    }
  }

  private func toggle(_ id: UUID) {
    if selectedDraftIDs.contains(id) {
      selectedDraftIDs.remove(id)
    } else {
      selectedDraftIDs.insert(id)
    }
  }

  private func attachmentSummary(for article: WorkspaceBackupArticleSummary) -> String {
    if article.unresolvedAttachmentCount > 0 {
      return String(
        format: String(localized: "%@ 个附件；%@ 个本地附件缺失，将仅保留元数据"), article.attachmentCount.formatted(),
        article.unresolvedAttachmentCount.formatted())
    }
    return String(format: String(localized: "%@ 个附件"), article.attachmentCount.formatted())
  }

  private func loadPreview() async {
    guard dataManagement.canRestoreBackupArticles else { return }
    isLoading = true
    defer { isLoading = false }
    do {
      let loaded = try await dataManagement.workspaceBackupArticleSelectionPreview(
        from: backupURL)
      guard loaded.backupPreview == backupPreview else {
        throw WorkspaceBackupArticleRestoreError.backupChanged
      }
      selectionPreview = loaded
    } catch {
      errorMessage = localizedError(error)
    }
  }

  private func requestRestore() {
    if requiresCompatibilityConfirmation {
      isCompatibilityConfirmationPresented = true
    } else {
      restoreSelectedArticles()
    }
  }

  private func restoreSelectedArticles() {
    guard let selectionPreview, !selectedDraftIDs.isEmpty else { return }
    let selectedIDs = selectedDraftIDs
    isRestoring = true
    errorMessage = nil
    restoreTask = Task {
      do {
        let count = try await dataManagement.restoreWorkspaceBackupArticles(
          preview: selectionPreview, selectedDraftIDs: selectedIDs)
        guard !Task.isCancelled else { return }
        successMessage = String(format: String(localized: "已恢复 %@ 篇文章为新建仅本地草稿。"), count.formatted())
      } catch {
        if !Task.isCancelled { errorMessage = localizedError(error) }
      }
      isRestoring = false
    }
  }

  private func localizedError(_ error: Error) -> String {
    guard let restoreError = error as? WorkspaceBackupArticleRestoreError else {
      return error.localizedDescription
    }
    switch restoreError {
    case .invalidSelection: return String(localized: "所选文章无效，请重新选择。")
    case .backupChanged: return String(localized: "备份内容已变化，请关闭此预览后重新读取。")
    case .unavailable: return String(localized: "当前工作台暂不可用，无法恢复文章。")
    case .persistenceFailed:
      return String(localized: "未能确认草稿保存结果。请检查存储空间，并重新打开工作区核对后再试。")
    }
  }
}

struct WorkspaceExchangeRestorePreviewSheet: View {
  let preview: WorkspaceExchangePreview
  @ObservedObject var store: WorkbenchStore
  let onImported: (Int) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @State private var choices: [UUID: ProfileChoice] = [:]
  @State private var slugOverrides: [UUID: String] = [:]
  @State private var skippedDraftIDs = Set<UUID>()
  @State private var isImporting = false
  @State private var errorMessage: String?

  private enum ProfileChoice: Hashable {
    case choose, importAsNew
    case existing(UUID)
  }

  private var sourceProfileIDs: [UUID] {
    var ids = preview.package.payload.drafts.compactMap { draft in
      draft.scope == "site" ? draft.sourceProfileID : nil
    }
    ids += preview.package.payload.profiles.map(\.id)
    return Array(Set(ids)).sorted { $0.uuidString < $1.uuidString }
  }

  private var profileByID: [UUID: WorkspaceExchangeProfile] {
    Dictionary(uniqueKeysWithValues: preview.package.payload.profiles.map { ($0.id, $0) })
  }

  private var mappingsAreComplete: Bool {
    sourceProfileIDs.allSatisfy { id in
      guard let choice = choices[id] else { return false }
      switch choice {
      case .choose: return false
      case .importAsNew: return profileByID[id] != nil
      case .existing(let destinationID): return store.profiles.contains { $0.id == destinationID }
      }
    }
  }

  private var selectedMappings: [UUID: WorkspaceExchangeProfileMapping] {
    Dictionary(
      uniqueKeysWithValues: choices.compactMap {
        sourceID, choice -> (UUID, WorkspaceExchangeProfileMapping)? in
        switch choice {
        case .choose: nil
        case .importAsNew: (sourceID, .importAsNewProfile)
        case .existing(let destinationID): (sourceID, .existing(destinationID))
        }
      })
  }

  private var pathValidation: (conflicts: [WorkspaceExchangePublishPathConflict], error: String?) {
    guard mappingsAreComplete else { return ([], nil) }
    do {
      var selectedPackage = preview.package
      selectedPackage.payload.drafts.removeAll { skippedDraftIDs.contains($0.id) }
      return (
        try WorkspaceExchangePathConflictService.conflicts(
          package: selectedPackage,
          profileMappings: selectedMappings,
          slugOverrides: slugOverrides.filter { !skippedDraftIDs.contains($0.key) },
          existingProfiles: store.profiles,
          existingDrafts: store.drafts
        ), nil
      )
    } catch {
      return ([], error.localizedDescription)
    }
  }

  var body: some View {
    let validation = pathValidation
    return VStack(alignment: .leading, spacing: 16) {
      Text("跨端交换文件预览")
        .font(.workbenchTitle2.weight(.semibold))
      Text("默认保留新副本。可核对同源草稿的差异并明确跳过；现有内容不会被覆盖。")
        .foregroundStyle(.workbenchSecondary)

      Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
        metric("站点配置", value: preview.package.payload.profiles.count)
        metric("草稿", value: preview.package.payload.drafts.count)
        metric("附件", value: preview.package.manifest.itemCounts.attachments)
        metric("文件大小", detail: preview.estimatedSizeBytes.formatted(.byteCount(style: .file)))
      }

      if !preview.conflictingProfileNames.isEmpty {
        warning(
          "同名站点配置：\(preview.conflictingProfileNames.joined(separator: "、"))。导入后仍会创建或映射到你选择的目标。")
      }
      if preview.unmappedSiteDraftCount > 0 {
        warning("\(preview.unmappedSiteDraftCount) 篇站点文章需要显式映射来源站点配置。")
      }
      if preview.attachmentAccessibilityMetadataCount > 0 {
        warning(
          String(
            format: String(localized: "有 %lld 个附件包含替代文字或说明；旧版 iOS 再次导出时仍可能丢失。"),
            Int64(preview.attachmentAccessibilityMetadataCount)))
      }
      warning("Markdown 正文中的附件链接保持原样；导入会保留相对发布路径，不会改写正文链接。")

      if !sourceProfileIDs.isEmpty {
        Text("为每个来源配置选择处理方式")
          .font(.workbenchHeadline)
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(sourceProfileIDs, id: \.self) { sourceID in
              profileMappingRow(sourceID)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 260)
      }

      comparisonSection

      let conflictsByDraftID = Dictionary(
        uniqueKeysWithValues: validation.conflicts.map { ($0.sourceDraftID, $0) })
      let editableDrafts = preview.package.payload.drafts.filter { draft in
        !skippedDraftIDs.contains(draft.id)
          && (conflictsByDraftID[draft.id] != nil || slugOverrides[draft.id] != nil)
      }
      if !editableDrafts.isEmpty {
        Text("调整重复的发布路径")
          .font(.workbenchHeadline)
        Text("以下草稿在所选目标站点生成了相同发布路径。请修改 Slug，直到冲突消失；原有文章不会被覆盖。")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(editableDrafts, id: \.id) { draft in
              let conflict = conflictsByDraftID[draft.id]
              VStack(alignment: .leading, spacing: 4) {
                Text(draft.title.isEmpty ? String(localized: "未命名文章") : draft.title)
                  .font(.workbenchMetadata.weight(.semibold))
                if let conflict {
                  Text("\(conflict.destinationProfileName) · \(conflict.path)")
                    .font(.workbenchMetadata.monospaced())
                    .foregroundStyle(WorkbenchTheme.warning)
                    .textSelection(.enabled)
                } else {
                  Text("发布路径冲突已解决")
                    .font(.workbenchMetadata)
                    .foregroundStyle(.workbenchSecondary)
                }
                TextField("新 Slug", text: slugBinding(for: draft))
                  .textFieldStyle(.roundedBorder)
                  .accessibilityLabel("\(draft.title) 的新 Slug")
                if slugOverrides[draft.id] != nil {
                  Button("恢复原 Slug") { slugOverrides.removeValue(forKey: draft.id) }
                    .buttonStyle(.link)
                }
              }
              .padding(WorkbenchSpacing.card)
              .background(
                WorkbenchBackgroundStyle.control,
                in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
            }
          }
        }
        .frame(maxHeight: 220)
      }

      if let validationError = validation.error {
        AccessibleStatusMessage(message: validationError, severity: .error)
          .textSelection(.enabled)
      }

      if let errorMessage {
        AccessibleStatusMessage(message: errorMessage, severity: .error)
          .textSelection(.enabled)
      }

      HStack {
        Button("取消") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Spacer()
        Button {
          importPackage()
        } label: {
          if isImporting {
            ProgressView().controlSize(.small)
          } else {
            Text("导入为新草稿")
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(
          isImporting || !mappingsAreComplete || !validation.conflicts.isEmpty
            || validation.error != nil)
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(minWidth: 620, minHeight: 480)
  }

  private var comparisonSection: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 8) {
        ForEach(preview.comparisonRows) { row in
          VStack(alignment: .leading, spacing: 4) {
            Text(row.title).font(.workbenchHeadline)
            Text(comparisonTitle(isComparisonMasked(row) ? .unknown : row.match))
              .font(.workbenchMetadata.weight(.semibold))
            Text(isComparisonMasked(row) ? String(localized: "私密内容已遮挡，无法完成版本核对。") : row.reason)
              .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
            if !isComparisonMasked(row) && !row.changedFields.isEmpty {
              Text(row.changedFields.joined(separator: "、")).font(.workbenchMetadata)
              DisclosureGroup("查看版本差异") {
                HStack(alignment: .top) {
                  differenceText("本机版本", body: row.localBody, frontMatter: row.localFrontMatter)
                  differenceText(
                    "导入版本", body: row.incomingBody, frontMatter: row.incomingFrontMatter)
                }
              }
            }
            Toggle(
              "跳过这篇草稿",
              isOn: Binding(
                get: { skippedDraftIDs.contains(row.id) },
                set: {
                  if $0 { skippedDraftIDs.insert(row.id) } else { skippedDraftIDs.remove(row.id) }
                }
              )
            )
            .disabled(isImporting || isComparisonMasked(row) || row.localEvidenceSHA256 == nil)
          }
          Divider()
        }
      }
    }
    .frame(maxHeight: 200)
  }

  private func isComparisonMasked(_ row: WorkspaceExchangeComparisonRow) -> Bool {
    store.privacySettings.masksPrivateContent && row.containsPrivateContent
  }

  private func comparisonTitle(_ match: WorkspaceExchangeComparisonRow.Match) -> String {
    switch match {
    case .sameOriginIdentical: String(localized: "同源 · 内容相同")
    case .sameOriginDifferent: String(localized: "同源 · 内容不同")
    case .possible: String(localized: "可能匹配")
    case .unknown: String(localized: "无法核对")
    }
  }

  private func differenceText(_ title: LocalizedStringKey, body: String?, frontMatter: String?)
    -> some View
  {
    VStack(alignment: .leading) {
      Text(title).font(.workbenchMetadata.weight(.semibold))
      ScrollView {
        Text([frontMatter, body].compactMap { $0 }.joined(separator: "\n\n"))
          .font(.workbenchMetadata.monospaced()).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 140)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func metric(_ title: LocalizedStringKey, value: Int) -> some View {
    GridRow {
      Text(title).foregroundStyle(.workbenchSecondary)
      Text(value.formatted()).monospacedDigit()
    }
  }

  private func metric(_ title: LocalizedStringKey, detail: String) -> some View {
    GridRow {
      Text(title).foregroundStyle(.workbenchSecondary)
      Text(detail).monospacedDigit()
    }
  }

  @ViewBuilder
  private func profileMappingRow(_ sourceID: UUID) -> some View {
    let source = profileByID[sourceID]
    VStack(alignment: .leading, spacing: 5) {
      Text(source?.name ?? "包中未包含来源配置")
        .font(.workbenchMetadata.weight(.semibold))
      if let source {
        Text("\(source.siteKind) · \(source.repoOwner)/\(source.repoName) · \(source.branch)")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      } else {
        Text(sourceID.uuidString)
          .font(.workbenchMetadata.monospaced())
          .foregroundStyle(.workbenchSecondary)
      }
      Picker("目标配置", selection: choiceBinding(for: sourceID)) {
        Text("请选择…").tag(ProfileChoice.choose)
        if source != nil {
          Text("作为新的本地配置导入").tag(ProfileChoice.importAsNew)
        }
        ForEach(store.profiles) { profile in
          Text("映射到：\(profile.name)").tag(ProfileChoice.existing(profile.id))
        }
      }
      .labelsHidden()
    }
    .padding(WorkbenchSpacing.card)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
  }

  private func choiceBinding(for sourceID: UUID) -> Binding<ProfileChoice> {
    Binding(
      get: { choices[sourceID] ?? .choose },
      set: { choices[sourceID] = $0 }
    )
  }

  private func slugBinding(for draft: WorkspaceExchangeDraft) -> Binding<String> {
    Binding(
      get: { slugOverrides[draft.id] ?? draft.slug },
      set: { slugOverrides[draft.id] = $0 }
    )
  }

  private func warning(_ message: String) -> some View {
    Label(message, systemImage: "info.circle")
      .font(.workbenchBody)
      .foregroundStyle(.workbenchSecondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func importPackage() {
    guard mappingsAreComplete else { return }
    let validation = pathValidation
    guard validation.conflicts.isEmpty, validation.error == nil else { return }
    isImporting = true
    errorMessage = nil
    let mappings = selectedMappings
    Task {
      defer { isImporting = false }
      do {
        let count = try await store.importWorkspaceExchange(
          preview,
          profileMappings: mappings,
          slugOverrides: slugOverrides,
          skippedDraftIDs: skippedDraftIDs
        )
        onImported(count)
        dismiss()
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }
}
