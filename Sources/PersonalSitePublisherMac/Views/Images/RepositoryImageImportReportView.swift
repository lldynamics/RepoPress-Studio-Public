import PublishingDomainContracts
import SwiftUI

struct RepositoryImageImportReportView: View {
  let report: RepositoryImageImportReport
  let dismiss: () -> Void

  var body: some View {
    HStack(alignment: .top) {
      DisclosureGroup {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
            ForEach(report.items.indices, id: \.self) { index in
              row(report.items[index])
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .textSelection(.enabled)
        }
        .frame(maxHeight: 148)
      } label: {
        VStack(alignment: .leading, spacing: 3) {
          Text(
            String(
              format: String(localized: "导入成功 %d，跳过 %d，失败 %d。%@"),
              report.imported, report.skipped, report.failed, spaceSummary)
          )
          .fontWeight(.medium)
          if report.needsReview > 0 {
            Label(
              String(
                format: String(localized: "%d 张图片保留了隐私元数据或未能完整检查，发布前请复核。"),
                report.needsReview),
              systemImage: "exclamationmark.triangle"
            )
            .foregroundStyle(WorkbenchTheme.warning)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
      }
      .accessibilityIdentifier("repository-image-import-details")
      Spacer(minLength: 2)
      Button(action: dismiss) {
        Image(systemName: "xmark.circle.fill")
      }
      .buttonStyle(.borderless)
      .accessibilityLabel("关闭导入结果")
    }
    .font(.workbenchSupporting)
  }

  private var spaceSummary: String {
    let size = ByteCountFormatter.string(fromByteCount: abs(report.savedBytes), countStyle: .file)
    if report.savedBytes < 0 {
      return String(format: String(localized: "副本共增加 %@"), size)
    }
    return String(format: String(localized: "共节省 %@"), size)
  }

  private func row(_ item: RepositoryImageImportReport.Item) -> some View {
    let icon: String
    let status: String
    switch item.outcome {
    case .imported(let copy):
      icon = "checkmark.circle"
      let target = item.filename == copy.name ? "" : " → \(copy.name)"
      status = target + " · " + privacyDescription(copy.privacy)
    case .skipped(let reason):
      icon = "arrow.right.circle"
      status = " · " + skipDescription(reason)
    case .failed(let message):
      icon = "exclamationmark.circle"
      status = " · " + String(format: String(localized: "导入失败，%@"), message)
    }
    return Label {
      Text(verbatim: item.filename + status)
        .fixedSize(horizontal: false, vertical: true)
    } icon: {
      Image(systemName: icon)
    }
  }

  private func privacyDescription(_ privacy: RepositoryImageImportReport.Privacy) -> String {
    switch privacy {
    case .noFindings: String(localized: "已导入，未检出常见隐私元数据")
    case .retained(let hasGPS):
      hasGPS
        ? String(localized: "已导入，保留了 GPS 定位信息")
        : String(localized: "已导入，保留了可能含设备或作者信息的元数据")
    case .notFullyChecked: String(localized: "已导入，无法完整检查元数据")
    case .sanitized: String(localized: "已导入，副本已清理并复检")
    }
  }

  private func skipDescription(_ reason: RepositoryImageImportReport.Skip) -> String {
    switch reason {
    case .unsupported: String(localized: "已跳过，仅支持本地非隐藏图片")
    case .duplicate: String(localized: "已跳过，本次已选择同一文件")
    case .alreadyInFolder: String(localized: "已跳过，原图已在目标目录中")
    case .cannotSanitize: String(localized: "已跳过，无法安全清理或完整复检此图片")
    }
  }
}
