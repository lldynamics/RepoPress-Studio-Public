import Foundation
import PublishingDomainContracts
import SwiftUI

struct RepositoryImageDuplicateReview: View {
  let request: RepositoryImageDuplicateRequest
  let actions: RepositoryImageDuplicateActions
  let onReveal: (String) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var report: RepositoryImageDuplicateReport?
  @State private var failed = false
  @State private var choice: RepositoryImageConsolidationChoice?

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      HStack {
        Text("图片查重").font(.workbenchPageTitle)
        Spacer()
        Text(request.title).lineLimit(1).truncationMode(.middle)
        Text("\(request.visiblePaths.count) 张图片")
      }
      Text("仅查找当前列表中文件内容完全相同的图片。副本大小按每组保留一份计算，实际可释放空间可能不同。")
        .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      if let report {
        results(report)
      } else if failed {
        Label("无法核对图片目录，请重新扫描后重试。", systemImage: "exclamationmark.triangle")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ProgressView("正在比对图片内容…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      Divider()
      HStack {
        Spacer()
        if report == nil && !failed {
          Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        } else {
          Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
        }
      }
    }
    .padding(WorkbenchSpacing.page)
    .frame(minWidth: 540, idealWidth: 680, minHeight: 360, idealHeight: 500)
    .accessibilityIdentifier("repository-image-duplicate-review")
    .task(id: request.id) {
      do {
        let result = try await actions.compare(request)
        try Task.checkCancellation()
        report = result
      } catch is CancellationError {
        if !Task.isCancelled { dismiss() }
      } catch {
        if !Task.isCancelled { failed = true }
      }
    }
    .sheet(item: $choice) { selection in
      RepositoryImageConsolidationReview(actions: actions, request: request, choice: selection)
    }
  }

  @ViewBuilder
  private func results(_ report: RepositoryImageDuplicateReport) -> some View {
    if report.wasTruncated {
      Label("图片或目录过多，当前显示部分扫描结果。", systemImage: "exclamationmark.triangle")
        .font(.workbenchSupporting).foregroundStyle(WorkbenchTheme.warning)
    }
    if report.skippedCount > 0 {
      Label("有 \(report.skippedCount) 个文件无法核对，结果可能不完整。", systemImage: "exclamationmark.triangle")
        .font(.workbenchSupporting).foregroundStyle(WorkbenchTheme.warning)
    }
    if report.groups.isEmpty {
      Text("已核对的图片中没有重复项。")
        .foregroundStyle(.workbenchSecondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      HStack {
        Text("重复组数")
        Text(report.groups.count.formatted())
        Spacer()
        extraSize(report.extraBytes)
      }
      .font(.workbenchCardTitle)
      List {
        ForEach(report.groups) { group in
          Section {
            ForEach(group.files) { file in
              HStack {
                RepositoryImageGalleryRow(asset: file).help(file.repositoryPath)
                if group.files.contains(where: { $0.id != file.id && !$0.references.isEmpty }) {
                  Button("统一引用到此图…") {
                    choice = RepositoryImageConsolidationChoice(group: group, target: file)
                  }
                  .buttonStyle(.borderless)
                  .accessibilityIdentifier(
                    "repository-image-consolidate-\(RepositoryAccessibilityIdentifier.token(for: file.repositoryPath))"
                  )
                }
                Button("在图库中定位") { onReveal(file.repositoryPath) }
                  .buttonStyle(.borderless)
                  .accessibilityIdentifier(
                    "repository-image-duplicate-reveal-\(RepositoryAccessibilityIdentifier.token(for: file.repositoryPath))"
                  )
              }
            }
          } header: {
            HStack {
              Text("\(group.files.count) 张图片")
              Spacer()
              extraSize(group.extraBytes)
            }
          }
        }
      }
      .listStyle(.inset)
    }
  }

  private func extraSize(_ bytes: Int64) -> some View {
    HStack {
      Text("副本大小")
      Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
    }
  }
}
