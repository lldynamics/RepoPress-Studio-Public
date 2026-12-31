import Foundation

enum AssetResourceManagerFilter: String, CaseIterable, Identifiable {
  case all
  case orphaned
  case broken
  case compressible

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all: String(localized: "全部")
    case .orphaned: String(localized: "待确认资源")
    case .broken: String(localized: "失效引用")
    case .compressible: String(localized: "可瘦身")
    }
  }
}

enum AssetResourceManagerPendingAction: String, Identifiable {
  case cleanup
  case compress

  var id: String { rawValue }
}

struct ImageCompressionAchievement: Identifiable, Equatable {
  let id: UUID
  let optimizedCount: Int
  let savedBytes: Int64
  let savedPercentage: Double
  let totalProcessed: Int

  init(
    id: UUID = UUID(),
    optimizedCount: Int,
    savedBytes: Int64,
    savedPercentage: Double,
    totalProcessed: Int
  ) {
    self.id = id
    self.optimizedCount = optimizedCount
    self.savedBytes = savedBytes
    self.savedPercentage = savedPercentage
    self.totalProcessed = totalProcessed
  }
}

/// Pure presentation and summary helpers extracted from `AssetResourceManagerView`
/// so warning composition, outcome classification, and savings calculations are
/// directly unit-testable without instantiating SwiftUI views.
enum AssetResourceManagerPresentation {
  @MainActor
  static func openDirectory(
    repository: String, assetRoot: String, activeRoot: String, open: (URL) -> Bool
  ) -> String? {
    let failure = String(localized: "无法打开当前站点的资源目录。请重新扫描并检查目录权限。")
    guard repository.hasPrefix("/"), activeRoot.hasPrefix("/"),
      !assetRoot.isEmpty, !assetRoot.hasPrefix("/"),
      !assetRoot.split(separator: "/").contains("..")
    else { return failure }
    let root = URL(fileURLWithPath: repository).standardizedFileURL.resolvingSymlinksInPath()
    let current = URL(fileURLWithPath: activeRoot).standardizedFileURL.resolvingSymlinksInPath()
    let url = root.appendingPathComponent(assetRoot, isDirectory: true)
      .standardizedFileURL.resolvingSymlinksInPath()
    var isDirectory: ObjCBool = false
    guard root.path == current.path, url.path.hasPrefix(root.path + "/"),
      FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
      isDirectory.boolValue, open(url)
    else { return failure }
    return nil
  }

  struct CleanupOutcome: Equatable {
    let detail: String
    let isPartialSuccess: Bool
  }

  struct CompressionOutcome: Equatable {
    let detail: String
    let isPartialSuccess: Bool
    let achievement: ImageCompressionAchievement?
  }

  static func incompleteScanWarning(
    skippedMarkdownFileCount: Int,
    scannedSupplementalFileCount: Int?,
    skippedSupplementalFileCount: Int?,
    wasTruncated: Bool
  ) -> String {
    var parts: [String] = []
    if skippedMarkdownFileCount > 0 {
      parts.append(String(localized: "有 \(skippedMarkdownFileCount) 个 Markdown 文件过大或无法读取"))
    }
    if let count = skippedSupplementalFileCount, count > 0 {
      parts.append(String(localized: "有 \(count) 个站点文件过大或无法读取"))
    } else if scannedSupplementalFileCount == nil || skippedSupplementalFileCount == nil {
      parts.append(String(localized: "旧扫描结果不包含站点文件检查"))
    }
    if wasTruncated {
      parts.append(String(localized: "扫描达到安全数量或累计读取字节预算"))
    }
    return parts.joined(separator: "；")
      + String(localized: "，结果不完整；不会开放资源清理，请先处理后重新扫描。")
  }

  static func cleanupOutcome(
    movedToTrashCount: Int,
    needsReviewCount: Int,
    failedCount: Int
  ) -> CleanupOutcome {
    var parts = ["已移入废纸篓 \(movedToTrashCount) 个资源"]
    if needsReviewCount > 0 {
      parts.append("\(needsReviewCount) 个已完成但未返回废纸篓位置，需复核")
    }
    if failedCount > 0 {
      parts.append("\(failedCount) 个未处理")
    }
    let detail = parts.joined(separator: "；") + "。"
    return CleanupOutcome(
      detail: detail,
      isPartialSuccess: needsReviewCount > 0 || failedCount > 0
    )
  }

  static func compressionOutcome(
    optimizedCount: Int,
    originalOptimizedBytes: Int64,
    savedBytes: Int64,
    skippedCount: Int,
    failedCount: Int,
    totalProcessed: Int
  ) -> CompressionOutcome {
    var parts: [String] = []
    var achievement: ImageCompressionAchievement?
    if optimizedCount > 0 {
      let pct =
        originalOptimizedBytes > 0
        ? (Double(savedBytes) / Double(originalOptimizedBytes) * 100.0)
        : 0.0
      achievement = ImageCompressionAchievement(
        optimizedCount: optimizedCount,
        savedBytes: savedBytes,
        savedPercentage: pct,
        totalProcessed: totalProcessed
      )
      parts.append(
        "已瘦身 \(optimizedCount) 张图片，减少 \(ByteCountFormatter.string(fromByteCount: savedBytes, countStyle: .file))"
      )
    } else {
      parts.append("没有图片在优化后变得更小")
    }
    if skippedCount > 0 { parts.append("\(skippedCount) 张保留原文件") }
    if failedCount > 0 { parts.append("\(failedCount) 张处理失败") }
    let detail = parts.joined(separator: "；") + "。"
    return CompressionOutcome(
      detail: detail,
      isPartialSuccess: skippedCount > 0 || failedCount > 0,
      achievement: achievement
    )
  }
}
