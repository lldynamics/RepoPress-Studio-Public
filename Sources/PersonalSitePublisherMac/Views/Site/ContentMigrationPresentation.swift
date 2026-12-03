import SwiftUI

enum ContentMigrationNotice {
  case analyzing
  case ready
  case completed(inserted: Int, updated: Int)
  case unsupportedSource
  case unreadableSource(String)
  case invalidExport(String)
  case profileChanged
  case fileTooLarge
  case tooManyMarkdownFiles
  case copiedRedirectCSV
  case exportedRedirectCSV(String)
  case copyFailed
  case exportFailed(String)
  case failure(String)

  var isError: Bool {
    switch self {
    case .unsupportedSource, .unreadableSource, .invalidExport, .profileChanged,
      .fileTooLarge, .tooManyMarkdownFiles, .copyFailed, .exportFailed, .failure:
      true
    default:
      false
    }
  }

  var message: String {
    switch self {
    case .analyzing:
      String(localized: "正在分析导出内容…")
    case .ready:
      String(localized: "已生成转换预览，可检查文章、图片路径和重定向后再导入。")
    case .completed(let inserted, let updated):
      String(localized: "导入完成：新增 \(inserted) 篇，更新 \(updated) 篇。")
    case .unsupportedSource:
      String(localized: "请选择 WordPress WXR、RSS/Atom、JSON 导出文件或 Markdown 文件夹。")
    case .unreadableSource(let path):
      String(localized: "无法读取导入来源：\(path)")
    case .invalidExport(let details):
      String(localized: "无法识别导出内容：\(details)")
    case .profileChanged:
      String(localized: "迁移计划属于另一个站点配置，请重新生成预览后再导入。")
    case .fileTooLarge:
      String(localized: "导出文件超过 100 MB，请拆分后分批导入。")
    case .tooManyMarkdownFiles:
      String(localized: "Markdown 文件超过 10,000 个，请拆分文件夹后分批导入。")
    case .copiedRedirectCSV:
      String(localized: "已复制重定向 CSV。")
    case .exportedRedirectCSV(let filename):
      String(localized: "已导出重定向 CSV：\(filename)")
    case .copyFailed:
      String(localized: "复制失败，请重试。")
    case .exportFailed(let details):
      String(localized: "无法导出重定向 CSV：\(details)")
    case .failure(let details):
      String(localized: "操作失败：\(details)")
    }
  }
}

enum ContentMigrationReviewFilter: String, CaseIterable, Identifiable, Sendable {
  case all
  case importable
  case conflicts
  case unchanged

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all:
      String(localized: "全部")
    case .importable:
      String(localized: "可导入")
    case .conflicts:
      String(localized: "冲突")
    case .unchanged:
      String(localized: "相同")
    }
  }
}

enum ContentMigrationLayout {
  static let metricMinimumWidth: CGFloat = 132
  static let emptyStateMinimumHeight: CGFloat = 220
}
