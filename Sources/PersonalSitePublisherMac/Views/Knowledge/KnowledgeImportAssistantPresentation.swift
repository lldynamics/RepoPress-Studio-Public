import Foundation
import PublishingKnowledgeCore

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
