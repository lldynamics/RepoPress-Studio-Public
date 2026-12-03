import PublishingKnowledgeCore
import SwiftUI

struct RSSAISummaryCardView: View {
  let summary: RSSArticleAISummary?
  let isGenerating: Bool
  let errorMessage: String?
  let onGenerate: () -> Void
  var onGenerateOnDevice: (() -> Void)? = nil
  let onApplySuggestedTags: ([String]) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.control) {
        Label("AI 摘要与要点", systemImage: "sparkles")
          .font(.workbenchHeadline)
        Spacer()
        if let onGenerateOnDevice {
          Button("本机摘要", systemImage: "apple.intelligence", action: onGenerateOnDevice)
            .buttonStyle(.bordered)
            .disabled(isGenerating)
            .help("使用 Apple 本机基础模型离线生成摘要（零 API 费用）")
            .accessibilityIdentifier("rss-ai-summary-generate-apple-foundation")
        }
        Button(summary == nil ? "生成摘要" : "重新生成", systemImage: "wand.and.stars", action: onGenerate)
          .buttonStyle(.bordered)
          .disabled(isGenerating)
          .accessibilityIdentifier("rss-ai-summary-generate")
      }

      if isGenerating {
        HStack(spacing: WorkbenchSpacing.control) {
          ProgressView()
            .controlSize(.small)
          Text("正在分析正文并生成核心论点与要点…")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
      } else if let errorMessage, !errorMessage.isEmpty {
        Label(errorMessage, systemImage: "exclamationmark.triangle")
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.risk)
          .fixedSize(horizontal: false, vertical: true)
      } else if let summary {
        if !summary.thesis.isEmpty {
          Text(summary.thesis)
            .font(.workbenchItemTitle)
            .fixedSize(horizontal: false, vertical: true)
        }
        if !summary.bullets.isEmpty {
          VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
            ForEach(Array(summary.bullets.enumerated()), id: \.offset) { _, bullet in
              HStack(alignment: .top, spacing: WorkbenchSpacing.tight) {
                Text("•")
                  .foregroundStyle(.workbenchSecondary)
                Text(bullet)
                  .font(.workbenchSupporting)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
          }
        }
        if !summary.suggestedTags.isEmpty {
          WorkbenchFlowLayout(spacing: WorkbenchSpacing.tight, lineSpacing: WorkbenchSpacing.tight)
          {
            ForEach(summary.suggestedTags, id: \.self) { tag in
              Text(verbatim: "#\(tag)")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
                .padding(.horizontal, WorkbenchSpacing.tight)
                .padding(.vertical, 2)
                .background(WorkbenchBackgroundStyle.subtle, in: Capsule())
            }
          }
        }
        WorkbenchFlowLayout(spacing: WorkbenchSpacing.control, lineSpacing: WorkbenchSpacing.tight)
        {
          if !summary.suggestedTags.isEmpty {
            Button("应用建议标签") {
              onApplySuggestedTags(summary.suggestedTags)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("rss-ai-summary-apply-tags")
          }
          Text("\(summary.providerName) · \(summary.model)")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
      } else {
        Text("提炼这篇文章的核心论点、关键要点与建议标签。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .padding(WorkbenchSpacing.card)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .strokeBorder(.separator.opacity(0.45))
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-ai-summary-card")
  }
}
