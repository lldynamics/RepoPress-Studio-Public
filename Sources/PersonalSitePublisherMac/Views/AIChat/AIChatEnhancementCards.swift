import PublishingAICore
import PublishingWorkbenchCore
import SwiftUI

extension AIStructuredEditCategory {
  /// Raw values stay as the provider JSON contract; the UI shows reviewed copy.
  var localizedDisplayName: String {
    switch self {
    case .spelling: String(localized: "拼写")
    case .grammar: String(localized: "语法")
    case .punctuation: String(localized: "标点")
    case .clarity: String(localized: "清晰度")
    case .concision: String(localized: "简洁")
    case .style: String(localized: "风格")
    case .structure: String(localized: "结构")
    case .formatting: String(localized: "格式")
    case .terminology: String(localized: "术语")
    case .factualCaution: String(localized: "事实存疑")
    }
  }
}

enum AIChatContextReferencePresentation {
  static func label(for reference: AIContextReference) -> String {
    reference.workbenchResourceName.isEmpty
      ? reference.kind.localizedDisplayName
      : "\(reference.kind.localizedDisplayName)：\(reference.workbenchResourceName)"
  }

  static func summary(for references: [AIContextReference]) -> String {
    let summary = AIContextTransmissionSummaryService.make(references: references)
    guard !summary.items.isEmpty else {
      return String(localized: "本次不发送额外上下文。")
    }
    let details = references.map { reference in
      String(
        format: String(localized: "%@（约 %lld 字）"),
        label(for: reference),
        Int64(reference.characterCount)
      )
    }.joined(separator: "、")
    return String(
      format: String(localized: "将发送 %lld 项上下文，共约 %lld 字：%@"),
      Int64(summary.items.count),
      Int64(summary.totalCharacterCount),
      details
    )
  }
}

struct AIChatStructuredEditReviewCard: View {
  let message: AIPublishingChatMessage
  let payload: AIPublishingChatStructuredEditPayload
  let preview: (AIStructuredEditReview) -> Void
  let recordDecision: (AILocalEditFeedbackDecision, AIStructuredEditProposal, String?) -> Void

  @State private var review: AIStructuredEditReview
  @State private var conflictMessage: String?

  init(
    message: AIPublishingChatMessage,
    payload: AIPublishingChatStructuredEditPayload,
    preview: @escaping (AIStructuredEditReview) -> Void,
    recordDecision:
      @escaping (AILocalEditFeedbackDecision, AIStructuredEditProposal, String?) -> Void
  ) {
    self.message = message
    self.payload = payload
    self.preview = preview
    self.recordDecision = recordDecision
    _review = State(
      initialValue: AIStructuredEditReviewService.initialReview(
        for: payload.document
      )
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Label(payload.goal, systemImage: "checklist.checked")
          .font(.workbenchCardTitle)
        Spacer()
        Text("\(payload.document.changes.count) 项")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      ForEach(payload.document.changes) { proposal in
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text(proposal.category.localizedDisplayName)
              .font(.workbenchMetadata.weight(.medium))
              .foregroundStyle(.workbenchSecondary)
            Spacer()
            Text("\(Int((proposal.confidence * 100).rounded()))%")
              .font(.workbenchMetadata.monospacedDigit())
              .foregroundStyle(.workbenchSecondary)
          }
          AIChangeComparisonView(
            before: proposal.originalText,
            after: proposal.replacementText
          )
          .reviewingAIRewrite(
            AIRewriteReview(before: proposal.originalText, after: proposal.replacementText)
          )
          Text(proposal.reason)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)

          HStack {
            decisionButton(
              title: "选择应用",
              systemImage: "checkmark",
              decision: .accepted,
              proposal: proposal
            )
            decisionButton(
              title: "取消选择",
              systemImage: "xmark",
              decision: .rejected,
              proposal: proposal
            )
          }
          .controlSize(.small)
        }
        .padding(WorkbenchSpacing.control)
        .background(
          Color.primary.opacity(0.045),
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
      }

      if let conflictMessage {
        Label(conflictMessage, systemImage: "exclamationmark.triangle")
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.warning)
      }

      WorkbenchFlowLayout(spacing: WorkbenchSpacing.control, lineSpacing: WorkbenchSpacing.tight) {
        Button("选择全部修改") {
          conflictMessage = nil
          for proposal in payload.document.changes {
            recordDecision(.accepted, proposal, message.model)
          }
          review = AIStructuredEditReviewService.acceptingAll(in: review)
        }
        .fixedSize()
        Button("取消全部选择") {
          conflictMessage = nil
          for proposal in payload.document.changes {
            recordDecision(.rejected, proposal, message.model)
          }
          review = AIStructuredEditReviewService.rejectingAll(in: review)
        }
        .fixedSize()
        Button {
          preview(review)
        } label: {
          Label("预览所选修改", systemImage: "rectangle.split.2x1")
        }
        .workbenchProminentActionStyle()
        .fixedSize()
        .disabled(acceptedCount == 0)
      }
      .controlSize(.small)
    }
    .padding(WorkbenchSpacing.control)
    .background(
      WorkbenchSurface.groupedCard,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
    )
  }

  private var acceptedCount: Int {
    payload.document.changes.filter {
      review.decision(for: $0.id) == .accepted
    }.count
  }

  private func decisionButton(
    title: String,
    systemImage: String,
    decision: AIStructuredEditDecision,
    proposal: AIStructuredEditProposal
  ) -> some View {
    let isSelected = review.decision(for: proposal.id) == decision
    return Button {
      do {
        conflictMessage = nil
        switch decision {
        case .accepted:
          review = try AIStructuredEditReviewService.accepting(
            proposal.id,
            in: review
          )
          recordDecision(.accepted, proposal, message.model)
        case .rejected:
          review = try AIStructuredEditReviewService.rejecting(
            proposal.id,
            in: review
          )
          recordDecision(.rejected, proposal, message.model)
        case .pending:
          break
        }
      } catch {
        conflictMessage = String(localized: "该修改与已选的其他修改区间重叠，请先取消冲突项。")
      }
    } label: {
      Label(title, systemImage: systemImage)
    }
    .buttonStyle(.bordered)
    .tint(
      isSelected
        ? (decision == .accepted ? WorkbenchTheme.success : WorkbenchTheme.secondaryText)
        : nil
    )
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

struct AIChatTranslationDraftCard: View {
  let plan: AITranslationDraftPlan
  let create: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Label("关联翻译草稿", systemImage: "character.book.closed")
        .font(.workbenchCardTitle)
      Text(plan.translatedDraft.title)
        .font(.workbenchItemTitle)
      Text("目标语言：\(plan.targetLanguageCode) · 新草稿默认保持未发布")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      Button(action: create) {
        Label("创建并打开新草稿", systemImage: "plus.square.on.square")
      }
      .controlSize(.small)
    }
    .padding(WorkbenchSpacing.control)
    .background(
      Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel))
  }
}
