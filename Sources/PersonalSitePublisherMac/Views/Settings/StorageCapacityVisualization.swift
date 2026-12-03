import SwiftUI

struct StorageCapacityVisualization: View {
  let totalByteCount: Int64
  let knowledgeLibraryByteCount: Int64
  let rssReaderByteCount: Int64
  let managedAttachmentsByteCount: Int64
  let automaticBackupsByteCount: Int64
  let otherByteCount: Int64

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      storageVisualCapacityBar
      storageLegend
    }
  }

  private var storageVisualCapacityBar: some View {
    let total = max(1, Double(totalByteCount))
    let knowledgeFrac = Double(knowledgeLibraryByteCount) / total
    let rssFrac = Double(rssReaderByteCount) / total
    let attachFrac = Double(managedAttachmentsByteCount) / total
    let backupFrac = Double(automaticBackupsByteCount) / total
    let otherFrac = Double(otherByteCount) / total

    return GeometryReader { geo in
      HStack(spacing: 2) {
        if knowledgeFrac > 0.005 {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
            .fill(WorkbenchTheme.info)
            .frame(width: max(4, geo.size.width * CGFloat(knowledgeFrac)))
        }
        if rssFrac > 0.005 {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
            .fill(WorkbenchTheme.warning)
            .frame(width: max(4, geo.size.width * CGFloat(rssFrac)))
        }
        if attachFrac > 0.005 {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
            .fill(WorkbenchTheme.inventoryForeground)
            .frame(width: max(4, geo.size.width * CGFloat(attachFrac)))
        }
        if backupFrac > 0.005 {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
            .fill(WorkbenchTheme.success)
            .frame(width: max(4, geo.size.width * CGFloat(backupFrac)))
        }
        if otherFrac > 0.005 {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
            .fill(WorkbenchTheme.secondaryText.opacity(0.5))
            .frame(width: max(4, geo.size.width * CGFloat(otherFrac)))
        }
      }
    }
    .frame(height: 10)
    .background(
      Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(String(localized: "存储空间占用比例图"))
  }

  private var storageLegend: some View {
    WorkbenchFlowLayout(spacing: WorkbenchSpacing.card, lineSpacing: WorkbenchSpacing.tight) {
      legendItem(title: String(localized: "资料库"), color: WorkbenchTheme.info)
      legendItem(title: String(localized: "RSS"), color: WorkbenchTheme.warning)
      legendItem(title: String(localized: "附件"), color: WorkbenchTheme.inventoryForeground)
      legendItem(title: String(localized: "备份"), color: WorkbenchTheme.success)
      legendItem(title: String(localized: "其他"), color: WorkbenchTheme.secondaryText)
    }
    .font(.workbenchMetadata)
    .foregroundStyle(.workbenchSecondary)
  }

  private func legendItem(title: String, color: Color) -> some View {
    HStack(spacing: 4) {
      Circle()
        .fill(color)
        .frame(width: 6, height: 6)
      Text(title)
    }
  }

}
