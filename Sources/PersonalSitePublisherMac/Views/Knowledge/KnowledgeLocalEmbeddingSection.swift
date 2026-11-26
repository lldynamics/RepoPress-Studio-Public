import PublishingKnowledgeCore
import SwiftUI

struct KnowledgeLocalEmbeddingSection: View {
  let onApply: (KnowledgeLocalEmbeddingConfiguration) async -> Void
  @State private var config: KnowledgeLocalEmbeddingConfiguration
  @State private var statusMessage: String?

  init(
    initialConfiguration: KnowledgeLocalEmbeddingConfiguration = .load(),
    onApply: @escaping (KnowledgeLocalEmbeddingConfiguration) async -> Void
  ) {
    _config = State(initialValue: initialConfiguration)
    self.onApply = onApply
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Label("本地高质量语义向量模型", systemImage: "cpu")
        .font(.workbenchHeadline)
      Text("仅允许本机回环接口（127.0.0.1 / localhost）或本地 .mlmodelc 模型，绝不向远端发送资料库内容。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)

      Toggle("启用本机回环 /v1/embeddings（Ollama / LM Studio / MLX）", isOn: $config.loopbackEnabled)
        .accessibilityIdentifier("knowledge-embedding-loopback-toggle")

      if config.loopbackEnabled {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          TextField("本机地址（例如 http://127.0.0.1:11434/v1）", text: $config.loopbackBaseURL)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("本机向量服务地址")
            .accessibilityIdentifier("knowledge-embedding-loopback-url")
          TextField("向量模型名称（例如 bge-m3 / nomic-embed-text）", text: $config.loopbackModelName)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("本机向量模型名称")
            .accessibilityIdentifier("knowledge-embedding-loopback-model")
          TextField("查询指令前缀（可选，如 BGE 查询提示）", text: $config.loopbackQueryInstruction)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("本机向量查询指令前缀")
            .accessibilityIdentifier("knowledge-embedding-loopback-instruction")
        }
      }

      Toggle("启用本地 CoreML 向量模型（.mlmodelc）", isOn: $config.coreMLEnabled)
        .accessibilityIdentifier("knowledge-embedding-coreml-toggle")

      if config.coreMLEnabled {
        TextField("本地 .mlmodelc 文件夹路径", text: $config.coreMLModelPath)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel("本地 CoreML 向量模型路径")
          .accessibilityIdentifier("knowledge-embedding-coreml-path")
      }

      HStack(spacing: WorkbenchSpacing.control) {
        Button("保存并应用本地向量配置") {
          config.save()
          statusMessage = String(localized: "已应用配置：\(config.activeSummary)")
          let applied = config
          Task { await onApply(applied) }
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("knowledge-embedding-save-button")

        if let statusMessage {
          Text(statusMessage)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
      }
    }
    .padding(WorkbenchSpacing.content)
    .background(
      WorkbenchBackgroundStyle.subtle,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("knowledge-local-embedding-section")
  }
}
