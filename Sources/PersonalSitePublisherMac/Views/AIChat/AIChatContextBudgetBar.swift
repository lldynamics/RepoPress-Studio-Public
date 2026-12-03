import Foundation
import PublishingAICore
import PublishingWorkbenchCore
import SwiftUI

extension AIChatContextInspectorView {
  var currentContextInspectionParameters: AIChatContextInspectionParameters {
    let draft = ai.chatContextMode == .general ? nil : inspectorDraft
    let conversationID =
      ai.chatContextMode == .general
      ? displayedGeneralConversation?.id
      : state.conversation?.conversationID
    return AIChatContextInspectionParameters(
      mode: ai.chatContextMode,
      draft: draft,
      conversationID: conversationID,
      connectionProfileID: currentChatConnectionProfile?.id,
      providerConfig: currentAIProviderConfig,
      activeModel: currentAIModel,
      selectedReferences: selectedContextReferences,
      knowledgePolicy: knowledgePolicyBinding.wrappedValue,
      composerText: inputText,
      selectedImageCount: selectedChatImageAttachments.count,
      windowID: workspaceWindowSession?.windowID
    )
  }

  var currentContextBudgetEstimate: AIChatContextBudgetEstimate {
    ai.estimateChatContextBudget(currentContextInspectionParameters)
  }

  @ViewBuilder
  var contextBudgetFooterBar: some View {
    if ai.chatContextMode == .general || inspectorDraft != nil {
      let parameters = currentContextInspectionParameters
      let estimate = ai.estimateChatContextBudget(parameters)
      AIChatContextBudgetBar(
        estimate: estimate,
        loadPreview: {
          await ai.previewChatInjectedContext(parameters)
        }
      )
    }
  }
}

struct AIChatContextBudgetBar: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let estimate: AIChatContextBudgetEstimate
  let loadPreview: @Sendable () async -> AIChatContextInjectionPreview

  @State private var isPreviewPresented = false

  private var meterColor: Color {
    if estimate.usageFraction >= 0.92 {
      return WorkbenchTheme.risk
    }
    if estimate.isTruncated || estimate.usageFraction >= 0.75 {
      return WorkbenchTheme.warning
    }
    return workbenchAccentColor
  }

  private var truncationLabel: String? {
    guard let first = estimate.truncationBadges.first else {
      return estimate.isTruncated ? String(localized: "已裁剪") : nil
    }
    let extra = estimate.truncationBadges.count - 1
    return extra > 0 ? "\(first) +\(extra)" : first
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: WorkbenchSpacing.icon) {
        usageGauge
        usageText
        truncationBadgeView
        Spacer(minLength: WorkbenchSpacing.tight)
        previewTriggerButton(iconOnly: false)
      }
      HStack(spacing: WorkbenchSpacing.tight) {
        usageGauge
        usageText
        truncationBadgeView
        Spacer(minLength: WorkbenchSpacing.tight)
        previewTriggerButton(iconOnly: true)
      }
    }
    .padding(.horizontal, WorkbenchSpacing.tight)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(String(localized: "AI 上下文体积与裁剪状态"))
    .accessibilityIdentifier("ai-assistant-context-budget-bar")
    .popover(isPresented: $isPreviewPresented, arrowEdge: .top) {
      AIChatContextInjectionPreviewPopover(
        initialEstimate: estimate,
        loadPreview: loadPreview
      )
    }
  }

  private var usageText: some View {
    Text("上下文 ~\(estimate.formattedUsageText)")
      .font(.workbenchMetadata.monospacedDigit())
      .foregroundStyle(.workbenchSecondary)
      .lineLimit(1)
      .accessibilityIdentifier("ai-assistant-context-budget-usage")
  }

  @ViewBuilder
  private var truncationBadgeView: some View {
    if let truncationLabel {
      HStack(spacing: WorkbenchSpacing.tight) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.workbenchMetadata)
        Text(truncationLabel)
          .font(.workbenchMetadata.weight(.medium))
          .lineLimit(1)
      }
      .foregroundStyle(WorkbenchTheme.warning)
      .padding(.horizontal, WorkbenchSpacing.icon)
      .padding(.vertical, 2)
      .background(
        WorkbenchTheme.warning.opacity(0.12),
        in: Capsule()
      )
      .help(String(localized: "部分长上下文可能按预算节选或截断，点击右侧查看估算预览"))
      .accessibilityIdentifier("ai-assistant-context-budget-truncated-badge")
    }
  }

  private func previewTriggerButton(iconOnly: Bool) -> some View {
    Button {
      isPreviewPresented.toggle()
    } label: {
      Label("查看估算片段", systemImage: "doc.text.magnifyingglass")
        .workbenchAdaptiveLabelStyle(iconOnly: iconOnly)
        .font(.workbenchMetadata)
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
    .foregroundStyle(
      estimate.isTruncated ? WorkbenchTheme.warning : WorkbenchTheme.secondaryText
    )
    .help(String(localized: "查看上下文估算预览；最终发送内容以发送前确认为准"))
    .accessibilityLabel(String(localized: "查看估算片段"))
    .accessibilityIdentifier("ai-assistant-context-preview-trigger")
  }

  private var usageGauge: some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color.primary.opacity(0.10))
        Capsule()
          .fill(meterColor)
          .frame(width: max(3, proxy.size.width * CGFloat(estimate.usageFraction)))
      }
    }
    .frame(width: 34, height: 5)
    .accessibilityHidden(true)
  }
}

struct AIChatContextInjectionPreviewPopover: View {
  let initialEstimate: AIChatContextBudgetEstimate
  let loadPreview: @Sendable () async -> AIChatContextInjectionPreview

  @State private var preview: AIChatContextInjectionPreview?
  @State private var isLoading = true
  @State private var expandedSegmentIDs: Set<String> = []
  @State private var copiedSegmentID: String?

  private var displayedEstimate: AIChatContextBudgetEstimate {
    preview?.estimate ?? initialEstimate
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      popoverHeader
      Divider()
      popoverContent
    }
    .frame(width: 440, height: 460)
    .task {
      isLoading = true
      let loaded = await loadPreview()
      preview = loaded
      let autoExpanded = loaded.segments
        .filter(\.isTruncated)
        .map(\.id)
      if !autoExpanded.isEmpty {
        expandedSegmentIDs = Set(autoExpanded)
      } else if let firstID = loaded.segments.first?.id {
        expandedSegmentIDs = [firstID]
      }
      isLoading = false
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(String(localized: "上下文估算预览"))
    .accessibilityIdentifier("ai-assistant-context-preview-popover")
  }

  private var popoverHeader: some View {
    let estimate = displayedEstimate
    let windowText = AIChatRequestTokenBudget.formatTokenCount(estimate.contextWindow)
    let reserveText = AIChatRequestTokenBudget.formatTokenCount(estimate.outputTokenReserve)
    return VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
      HStack {
        Label("上下文估算片段", systemImage: "doc.text.magnifyingglass")
          .font(.workbenchHeadline)
        Spacer()
        if !estimate.modelName.isEmpty {
          Text(estimate.modelName)
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, WorkbenchSpacing.icon)
            .padding(.vertical, 2)
            .background(WorkbenchBackgroundStyle.control, in: Capsule())
        }
      }

      Text(
        "预计输入 ~\(estimate.formattedUsageText) tokens · 模型窗口 \(windowText) · 预留输出 \(reserveText)"
      )
      .font(.workbenchMetadata.monospacedDigit())
      .foregroundStyle(.workbenchSecondary)

      if estimate.isTruncated {
        Label(
          "下方为脱敏后的估算预览，历史消息仅显示摘要。最终裁剪和发送内容以发送前确认为准，本地原稿不受影响。",
          systemImage: "exclamationmark.triangle.fill"
        )
        .font(.workbenchMetadata)
        .foregroundStyle(WorkbenchTheme.warning)
        .fixedSize(horizontal: false, vertical: true)
      } else {
        Label(
          "预计上下文可装入预算窗口。此处不是完整发送内容，最终内容以发送前确认为准。",
          systemImage: "checkmark.circle"
        )
        .font(.workbenchMetadata)
        .foregroundStyle(WorkbenchTheme.success)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(WorkbenchSpacing.card)
  }

  @ViewBuilder
  private var popoverContent: some View {
    if isLoading, preview == nil {
      VStack(spacing: WorkbenchSpacing.control) {
        ProgressView()
        Text("正在生成上下文估算预览…")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if let preview, !preview.segments.isEmpty {
      ScrollView {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          ForEach(preview.segments) { segment in
            segmentCard(segment)
          }
        }
        .padding(WorkbenchSpacing.card)
      }
    } else {
      EmptyStateView(
        title: "暂无额外上下文片段",
        message: "暂无可预览的额外片段；可通过 @ 添加引用。最终发送内容以发送前确认为准。",
        systemImage: "sparkles",
        density: .compactPane
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func segmentCard(_ segment: AIChatInjectedContextSegment) -> some View {
    let isExpanded = expandedSegmentIDs.contains(segment.id)
    let tokenText = AIChatRequestTokenBudget.formatTokenCount(segment.estimatedTokens)
    return VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
      Button {
        if isExpanded {
          expandedSegmentIDs.remove(segment.id)
        } else {
          expandedSegmentIDs.insert(segment.id)
        }
      } label: {
        HStack(spacing: WorkbenchSpacing.icon) {
          Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
            .frame(width: WorkbenchIconSize.inline)
          Image(systemName: segment.kind.systemImage)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          Text(segment.title)
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)

          Spacer(minLength: WorkbenchSpacing.tight)

          if segment.isTruncated {
            Text("\(segment.sourceCharacterCount) → \(segment.injectedCharacterCount) 字")
              .font(.workbenchMetadata.monospacedDigit())
              .foregroundStyle(WorkbenchTheme.warning)
            Text("已截断")
              .font(.workbenchMetadata.weight(.semibold))
              .foregroundStyle(WorkbenchTheme.warning)
              .padding(.horizontal, WorkbenchSpacing.tight)
              .padding(.vertical, 2)
              .background(WorkbenchTheme.warning.opacity(0.14), in: Capsule())
          } else {
            Text("\(segment.injectedCharacterCount) 字 · ~\(tokenText)")
              .font(.workbenchMetadata.monospacedDigit())
              .foregroundStyle(.workbenchSecondary)
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
      .accessibilityIdentifier("ai-context-segment-toggle-\(segment.id)")

      if let note = segment.truncationNote {
        Text(note)
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.warning)
          .fixedSize(horizontal: false, vertical: true)
      }

      if isExpanded {
        VStack(alignment: .trailing, spacing: WorkbenchSpacing.tight) {
          ScrollView {
            Text(verbatim: segment.previewSnippet)
              .font(.workbenchMetadata.monospaced())
              .foregroundStyle(.primary)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxHeight: 160)
          .padding(WorkbenchSpacing.control)
          .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          )

          HStack {
            if copiedSegmentID == segment.id {
              Text("已复制片段")
                .font(.workbenchMetadata)
                .foregroundStyle(WorkbenchTheme.success)
            }
            Spacer()
            Button {
              ClipboardWriter.copy(segment.previewSnippet, successMessage: "") { _ in
                copiedSegmentID = segment.id
              }
            } label: {
              Label("复制片段", systemImage: "doc.on.doc")
                .font(.workbenchMetadata)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.workbenchSecondary)
          }
        }
      }
    }
    .padding(WorkbenchSpacing.control)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .strokeBorder(
          segment.isTruncated
            ? WorkbenchTheme.warning.opacity(0.45)
            : Color(nsColor: .separatorColor).opacity(0.45),
          lineWidth: 1
        )
    }
  }
}
