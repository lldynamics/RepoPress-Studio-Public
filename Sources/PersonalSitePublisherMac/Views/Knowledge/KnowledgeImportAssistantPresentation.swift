import Foundation
import PublishingKnowledgeCore
import SwiftUI

enum KnowledgeImportCandidatePresentation {
  static func detail(_ candidate: KnowledgeImportCandidate) -> String {
    var parts = [candidate.kind.localizedDisplayName]
    if let image = candidate.imageMetadata {
      parts.append("\(image.pixelWidth) × \(image.pixelHeight)")
      parts.append("识别 \(image.recognizedRegionCount) 个区域")
      parts.append(
        image.wasPrivacySanitized
          ? String(localized: "已通过隐私清理") : String(localized: "保留原文件")
      )
      return parts.joined(separator: " · ")
    }
    if !candidate.authors.isEmpty {
      parts.append(candidate.authors.joined(separator: "、"))
    }
    parts.append(
      String(
        format: String(localized: "%@ 个章节/页面"),
        "\(candidate.sections.count)"
      )
    )
    parts.append(
      String(
        format: String(localized: "%@ 字符"),
        "\(candidate.normalizedText.count)"
      )
    )
    return parts.joined(separator: " · ")
  }
}

enum KnowledgeImportAnalysisPresentation {
  static func detail(progress: KnowledgeImportProgress?, isCancelling: Bool) -> String {
    if isCancelling { return String(localized: "正在取消分析，等待当前处理返回…") }
    switch progress {
    case .readingSource(let sourceName):
      return String(format: String(localized: "正在读取 %@…"), sourceName)
    case .recognizingPDFPage(let sourceName, let pageNumber, let pageCount, let isRetry):
      let format =
        isRetry
        ? String(localized: "正在重试 %@：第 %@/%@ 页…")
        : String(localized: "正在识别 %@：第 %@/%@ 页…")
      return String(format: format, sourceName, "\(pageNumber)", "\(pageCount)")
    case nil:
      return String(localized: "正在提取正文并检查重复内容…")
    }
  }
}

enum KnowledgeImportSelectionPresentation {
  static let initialCandidateLimit = 50
  static let initialWarningLimit = 12

  static func selectedPreview(
    from preview: KnowledgeImportPreview,
    selectedCandidateIDs: Set<UUID>
  ) -> KnowledgeImportPreview {
    KnowledgeImportPreview(
      sourceName: preview.sourceName,
      candidates: preview.candidates.filter { selectedCandidateIDs.contains($0.id) },
      warnings: preview.warnings
    )
  }
}

enum KnowledgeImportWebURLHelper {
  static func normalizedHTTPSCandidate(for rawText: String) -> String? {
    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let existing = URL(string: trimmed),
      existing.scheme?.lowercased() == "https",
      let host = existing.host, !host.isEmpty
    {
      return nil
    }
    let candidateString: String?
    if trimmed.lowercased().hasPrefix("http://") {
      candidateString = "https://" + trimmed.dropFirst(7)
    } else if !trimmed.contains("://"), trimmed.contains("."), !trimmed.contains(" ") {
      candidateString = "https://" + trimmed
    } else {
      candidateString = nil
    }
    guard let candidateString,
      let url = URL(string: candidateString),
      url.scheme?.lowercased() == "https",
      let host = url.host, host.contains(".")
    else {
      return nil
    }
    return url.absoluteString
  }

  static func validationHint(for rawText: String) -> String? {
    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let url = URL(string: trimmed),
      url.scheme?.lowercased() == "https",
      let host = url.host, !host.isEmpty
    {
      return nil
    }
    if normalizedHTTPSCandidate(for: trimmed) != nil {
      return String(localized: "网页导入仅支持 HTTPS 地址，可点击右侧按钮补全为 HTTPS。")
    }
    return String(localized: "请输入有效的 HTTPS 网页地址（例如 https://example.com/article）。")
  }
}

struct KnowledgeImportSummaryMetric: View {
  let title: String
  let value: String
  let image: String

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: image)
        .foregroundStyle(.workbenchSecondary)
      VStack(alignment: .leading, spacing: 1) {
        Text(value)
          .font(.workbenchHeadline)
        Text(title)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      Spacer(minLength: 0)
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
  }
}

struct KnowledgeImportWarningSection: View {
  let warnings: [String]
  @Binding var showsRemainingWarnings: Bool

  var body: some View {
    if !warnings.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        Text("注意")
          .font(.workbenchHeadline)
        ForEach(
          Array(
            warnings.prefix(KnowledgeImportSelectionPresentation.initialWarningLimit).enumerated()
          ),
          id: \.offset
        ) { _, warning in
          Label(warning, systemImage: "exclamationmark.triangle")
            .font(.workbenchMetadata)
            .foregroundStyle(WorkbenchTheme.warning)
        }
        let remainingWarnings = warnings.dropFirst(
          KnowledgeImportSelectionPresentation.initialWarningLimit
        )
        if !remainingWarnings.isEmpty {
          DisclosureGroup(isExpanded: $showsRemainingWarnings) {
            VStack(alignment: .leading, spacing: 6) {
              ForEach(Array(remainingWarnings.enumerated()), id: \.offset) { _, warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                  .font(.workbenchMetadata)
                  .foregroundStyle(WorkbenchTheme.warning)
              }
            }
            .padding(.top, WorkbenchSpacing.icon)
          } label: {
            Text("查看其余 \(remainingWarnings.count) 条提醒")
              .font(.workbenchMetadata.weight(.medium))
          }
        }
      }
    }
  }
}

struct KnowledgeImportCandidateRow: View {
  let candidate: KnowledgeImportCandidate
  @Binding var isSelected: Bool
  let isDisabled: Bool

  var body: some View {
    Toggle(isOn: $isSelected) {
      HStack(alignment: .top, spacing: 12) {
        if candidate.kind == .image, let data = candidate.originalData {
          KnowledgeImageDataThumbnailView(data: data, requestID: candidate.id)
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
        } else {
          Image(systemName: candidate.kind.systemImage)
            .frame(width: 18)
            .foregroundStyle(.workbenchSecondary)
        }
        VStack(alignment: .leading, spacing: 3) {
          Text(candidate.title)
            .font(.workbenchBody.weight(.medium))
            .workbenchTruncatedTitle(candidate.title)
          Text(KnowledgeImportCandidatePresentation.detail(candidate))
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(2)
        }
        Spacer()
        Text(candidate.disposition.localizedDisplayNameKey)
          .font(.workbenchMetadata.weight(.medium))
          .foregroundStyle(
            candidate.disposition == .duplicate
              ? WorkbenchTheme.secondaryText
              : candidate.disposition == .update ? WorkbenchTheme.info : WorkbenchTheme.success)
      }
    }
    .toggleStyle(.checkbox)
    .disabled(isDisabled)
    .padding(WorkbenchSpacing.card)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .accessibilityHint(
      isSelected
        ? String(localized: "取消勾选后不会保存这条资料")
        : String(localized: "勾选后会在确认导入时保存这条资料")
    )
  }
}

struct KnowledgeImportDestinationPicker: View {
  let folders: [KnowledgeFolder]
  @Binding var destination: KnowledgeImportDestination
  let isDisabled: Bool

  var body: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Label("导入到文件夹", systemImage: "folder")
        .font(.workbenchBody.weight(.medium))
      Spacer()
      Picker("导入到文件夹", selection: $destination) {
        Text("保持原位置 / 未分类").tag(KnowledgeImportDestination.preserveExisting)
        Text("未分类").tag(KnowledgeImportDestination.unfiled)
        ForEach(KnowledgeFolder.flattenedTree(from: folders)) { entry in
          Text(String(repeating: "　", count: entry.depth) + entry.folder.name)
            .tag(KnowledgeImportDestination.folder(entry.folder.id))
        }
      }
      .labelsHidden()
      .frame(maxWidth: 260)
      .disabled(isDisabled)
      .accessibilityLabel("选择导入目标文件夹")
    }
  }
}

extension KnowledgeImportSelectionPresentation {
  static func previewStatusPresentation(
    for preview: KnowledgeImportPreview,
    selectedCandidateIDs: Set<UUID>
  ) -> WorkbenchStatePresentation {
    let selectedPreview = selectedPreview(from: preview, selectedCandidateIDs: selectedCandidateIDs)
    guard selectedPreview.importableCount > 0 else {
      return WorkbenchStatePresentation(
        kind: .unavailable(reason: String(localized: "当前没有可导入的已选资料。"))
      )
    }
    return WorkbenchStatePresentation(
      kind: .awaitingConfirmation(detail: String(localized: "预览已生成，请检查后确认导入。"))
    )
  }
}

struct KnowledgeImportCompletionSection: View {
  let result: KnowledgeImportResult

  var body: some View {
    let presentation = WorkbenchStatePresentation(
      kind: .success(
        detail: String(
          format: String(localized: "导入完成：新增 %@，更新 %@，跳过 %@。"),
          "\(result.insertedCount)",
          "\(result.updatedCount)",
          "\(result.skippedCount)"
        )
      )
    )
    return WorkbenchStateView(presentation: presentation, density: .compactPane)
      .frame(maxWidth: .infinity, minHeight: 260)
      .accessibilityLabel(Text(verbatim: presentation.announcementText))
      .accessibilityIdentifier("knowledge-import-completion")
  }
}

struct KnowledgeImportSummarySection: View {
  let preview: KnowledgeImportPreview
  let selectedCandidateIDs: Set<UUID>
  let isDisabled: Bool
  let onClearPreview: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("2. 导入概览")
          .font(.workbenchHeadline)
        Spacer()
        Button("清除预览", action: onClearPreview)
          .buttonStyle(.borderless)
          .font(.workbenchMetadata)
          .disabled(isDisabled)
          .accessibilityIdentifier("knowledge-import-clear-preview")
      }
      let selectedCandidates = preview.candidates.filter {
        selectedCandidateIDs.contains($0.id)
      }
      let selectedNewCount = selectedCandidates.filter { $0.disposition == .new }.count
      let selectedUpdateCount = selectedCandidates.filter { $0.disposition == .update }.count
      HStack(spacing: 12) {
        KnowledgeImportSummaryMetric(
          title: String(localized: "已选导入"),
          value: "\(selectedCandidates.count)/\(preview.importableCount)",
          image: "tray.and.arrow.down"
        )
        KnowledgeImportSummaryMetric(
          title: String(localized: "已选新增"),
          value: "\(selectedNewCount)",
          image: "plus.circle"
        )
        KnowledgeImportSummaryMetric(
          title: String(localized: "已选更新"),
          value: "\(selectedUpdateCount)",
          image: "arrow.triangle.2.circlepath"
        )
        KnowledgeImportSummaryMetric(
          title: String(localized: "重复跳过"),
          value: "\(preview.duplicateCount)",
          image: "doc.on.doc"
        )
      }
      let selectedImageCount = selectedCandidates.filter { $0.kind == .image }.count
      let selectedByteCount = selectedCandidates.reduce(into: Int64(0)) { total, candidate in
        total += Int64(candidate.originalData?.count ?? 0)
      }
      if selectedImageCount > 0 {
        let selectedByteText = ByteCountFormatter.string(
          fromByteCount: selectedByteCount,
          countStyle: .file
        )
        Label(
          String(
            format: String(localized: "已选 %lld 张图片 · %@"),
            Int64(selectedImageCount),
            selectedByteText
          ),
          systemImage: "photo.stack"
        )
        .font(.workbenchMetadata.weight(.medium))
        .foregroundStyle(.workbenchSecondary)
      }
      Text("来源：\(preview.sourceName) · 只会保存到本机资料库，不会生成发布草稿。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
  }
}
