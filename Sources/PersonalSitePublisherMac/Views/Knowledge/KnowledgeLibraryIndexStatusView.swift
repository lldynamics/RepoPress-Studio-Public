import PublishingKnowledgeCore
import SwiftUI

struct KnowledgeLibraryIndexStatusView: View {
  @ObservedObject var knowledge: KnowledgeStore
  let document: KnowledgeDocument

  @State private var status: KnowledgeDocumentIndexStatus?
  @State private var errorMessage: String?

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      Label("当前版本存储与索引", systemImage: "externaldrive")
        .font(.workbenchBody.weight(.semibold))

      Group {
        if let errorMessage {
          Label("读取状态失败：\(errorMessage)", systemImage: "exclamationmark.triangle")
            .foregroundStyle(.workbenchSecondary)
        } else if let status = displayedStatus, !status.isCurrentRevision {
          Label("所选版本已更新，请重新选择资料以刷新状态。", systemImage: "arrow.triangle.2.circlepath")
            .foregroundStyle(.workbenchSecondary)
        } else if let status = displayedStatus {
          Text(status.hasStoredText ? "已保存正文文件" : "未找到可读取的正文文件")
          if status.chunkCount == 0 {
            Text("已存储片段：0；当前版本无法进行全文检索")
          } else {
            Text("已存储片段：\(status.chunkCount)")
          }
          if status.allowsLocalSemanticIndex {
            Text("已存储语义索引向量记录：\(status.embeddingCount)")
          } else {
            Text("本地语义索引已关闭")
          }
          Text("旧资料没有保留完整 OCR 处理结果；已有正文也不能确认文字识别是否完整。")
            .font(.workbenchSupporting)
            .foregroundStyle(.workbenchSecondary)
        } else {
          ProgressView("正在读取当前版本状态…")
            .controlSize(.small)
        }
      }
      .font(.workbenchSupporting)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("knowledge-library-index-status")
    .task(id: TaskID(document: document, isBusy: knowledge.isBusy)) {
      status = nil
      errorMessage = nil
      do {
        let loaded = try await knowledge.documentIndexStatus(
          documentID: document.id,
          revisionID: document.currentRevisionID
        )
        guard !Task.isCancelled,
          knowledge.selectedDocumentID == document.id,
          knowledge.selectedDocument?.currentRevisionID == document.currentRevisionID
        else { return }
        status = loaded
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled,
          knowledge.selectedDocumentID == document.id,
          knowledge.selectedDocument?.currentRevisionID == document.currentRevisionID
        else { return }
        errorMessage = error.localizedDescription
      }
    }
  }

  private var displayedStatus: KnowledgeDocumentIndexStatus? {
    guard let status,
      status.documentID == document.id,
      status.revisionID == document.currentRevisionID
    else { return nil }
    return status
  }

  private struct TaskID: Hashable {
    let documentID: UUID
    let revisionID: UUID
    let allowsLocalSemanticIndex: Bool
    let updatedAt: Date
    let isBusy: Bool

    init(document: KnowledgeDocument, isBusy: Bool) {
      self.isBusy = isBusy
      documentID = document.id
      revisionID = document.currentRevisionID
      allowsLocalSemanticIndex = document.allowsLocalSemanticIndex
      updatedAt = document.updatedAt
    }
  }
}
