import PublishingWorkbenchCore
import SwiftUI

struct AIChatAutomationPlanCard: View {
  let message: AIPublishingChatMessage
  let plan: WorkbenchAutomationPlan
  let conversationID: UUID?
  let currentDraft: ArticleDraft
  let isChatRunning: Bool
  let isAutomationRunning: Bool
  let latestRunRecord: WorkbenchAutomationRunRecord?
  let actions: AIChatContextInspectorActions

  @State private var draftPreview: AutomationDraftPreviewItem?
  @State private var externalConfirmationStep: WorkbenchAutomationStep?

  @ViewBuilder
  var body: some View {
    if message.isRetiredAgentRecord {
      VStack(alignment: .leading, spacing: 10) {
        Label("历史操作记录", systemImage: "clock.arrow.circlepath")
          .font(.workbenchHeadline)
        Text(AIAgentRetirement.message)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Text(plan.goal)
        ForEach(plan.steps) { step in
          VStack(alignment: .leading, spacing: 4) {
            Text(
              WorkbenchAutomationRegistry.descriptor(for: step.command)?.title
                ?? step.command.rawValue)
            if let result = step.resultMessage, !result.isEmpty {
              Text(result).font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
            }
          }
        }
      }
      .textSelection(.enabled)
      .padding(WorkbenchSpacing.card)
      .accessibilityIdentifier("ai-retired-agent-history")
    } else {
      activePlanContent
    }
  }

  private var activePlanContent: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Label("应用内操作计划", systemImage: "checklist.checked")
          .font(.workbenchBody.weight(.semibold))
          .foregroundStyle(.workbenchSecondary)
        Spacer(minLength: 8)
        statusLabel
      }

      Text(plan.goal)
        .font(.workbenchBody.weight(.medium))
        .fixedSize(horizontal: false, vertical: true)

      VStack(spacing: 0) {
        ForEach(Array(plan.steps.enumerated()), id: \.element.id) { index, step in
          automationStepRow(index: index, step: step)
          if step.id != plan.steps.last?.id {
            Divider()
              .padding(.leading, WorkbenchSpacing.spacious + WorkbenchSpacing.control)
          }
        }
      }
      .background(
        .background.opacity(0.52), in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
      .overlay {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .stroke(.separator.opacity(0.7), lineWidth: 1)
      }

      if showsPlanActions {
        HStack(spacing: 8) {
          if hasExecutableSafeSteps {
            Button {
              guard let conversationID else { return }
              actions.executeAutomationPlan(conversationID, message.id)
            } label: {
              Label("执行安全步骤", systemImage: "play.fill")
            }
            .workbenchProminentActionStyle()
            .disabled(isBusy || conversationID == nil)
          }

          Button(role: .cancel) {
            guard let conversationID else { return }
            actions.cancelAutomationPlan(conversationID, message.id)
          } label: {
            Text("取消计划")
          }
          .disabled(isBusy || conversationID == nil)

          Spacer(minLength: 0)
        }
        .controlSize(.small)
      }

      if let latestRunRecord, latestRunRecord.hasRollback {
        Button {
          actions.rollbackAutomationRun(latestRunRecord.id)
        } label: {
          Label("撤销本次本地修改", systemImage: "arrow.uturn.backward")
        }
        .disabled(isBusy)
      }
    }
    .padding(WorkbenchSpacing.card)
    .background(
      WorkbenchSurface.groupedCard,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
    }
    .sheet(item: $draftPreview) { item in
      AIChatDraftDiffPreviewSheet(
        preview: AIChatDraftDiffPreview(
          originalDraft: item.preview.originalDraft,
          updatedDraft: item.preview.updatedDraft,
          citations: []
        ),
        onApply: {
          guard !isBusy, let conversationID else { return }
          actions.executeAutomationStep(conversationID, message.id, item.stepID)
        }
      )
    }
    .confirmationDialog(
      externalConfirmationTitle,
      isPresented: Binding(
        get: { externalConfirmationStep != nil },
        set: { if !$0 { externalConfirmationStep = nil } }
      ),
      titleVisibility: .visible
    ) {
      if let step = externalConfirmationStep,
        let descriptor = WorkbenchAutomationRegistry.descriptor(for: step.command)
      {
        Button(
          descriptor.title,
          role: descriptor.risk == .externalEffect ? .destructive : nil
        ) {
          externalConfirmationStep = nil
          guard !isBusy, let conversationID else { return }
          actions.executeAutomationStep(conversationID, message.id, step.id)
        }
      }
      Button("取消", role: .cancel) {
        externalConfirmationStep = nil
      }
    } message: {
      if let step = externalConfirmationStep,
        let descriptor = WorkbenchAutomationRegistry.descriptor(for: step.command)
      {
        Text(externalConfirmationMessage(for: step, descriptor: descriptor))
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("应用内操作计划")
  }

  private var statusLabel: some View {
    Label(statusTitle, systemImage: statusSystemImage)
      .font(.workbenchMetadata.weight(.semibold))
      .foregroundStyle(statusColor)
  }

  @ViewBuilder
  private func automationStepRow(index: Int, step: WorkbenchAutomationStep) -> some View {
    let descriptor = WorkbenchAutomationRegistry.descriptor(for: step.command)
    let isRunning = step.status == .running
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .top, spacing: 9) {
        automationStepLeading(index: index, step: step, descriptor: descriptor)
        Spacer(minLength: 8)
        automationStepConfirmButton(step: step, descriptor: descriptor)
      }
      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        automationStepLeading(index: index, step: step, descriptor: descriptor)
        HStack {
          Spacer(minLength: 0)
          automationStepConfirmButton(step: step, descriptor: descriptor)
        }
      }
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.control)
    .background(
      isRunning
        ? WorkbenchTheme.progress.opacity(0.08)
        : Color.clear,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
    .overlay(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .stroke(
          isRunning ? WorkbenchTheme.progress.opacity(0.28) : Color.clear,
          lineWidth: 1
        )
    )
  }

  private func automationStepLeading(
    index: Int,
    step: WorkbenchAutomationStep,
    descriptor: WorkbenchAutomationCommandDescriptor?
  ) -> some View {
    HStack(alignment: .top, spacing: 9) {
      AutomationStepStatusIndicator(status: step.status)

      VStack(alignment: .leading, spacing: 3) {
        WorkbenchFlowLayout(spacing: 6, lineSpacing: 4) {
          Text("\(index + 1). \(descriptor?.title ?? step.command.rawValue)")
            .font(.workbenchBody.weight(.medium))
          if let descriptor {
            Text(descriptor.risk.localizedDisplayName)
              .font(.workbenchMetadata)
              .foregroundStyle(riskColor(descriptor.risk))
              .padding(.horizontal, WorkbenchSpacing.tight)
              .padding(.vertical, 2)
              .background(riskColor(descriptor.risk).opacity(0.10), in: Capsule())
          }
        }

        Text(step.resultMessage?.nilIfEmpty ?? descriptor?.detail ?? "")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)

        if let authorization = step.publishAuthorization {
          publishAuthorizationScope(authorization)
        }
      }
    }
  }

  @ViewBuilder
  private func automationStepConfirmButton(
    step: WorkbenchAutomationStep,
    descriptor: WorkbenchAutomationCommandDescriptor?
  ) -> some View {
    if shouldOfferConfirmation(for: step), let descriptor {
      Button {
        handleConfirmation(for: step, risk: descriptor.risk)
      } label: {
        Text(confirmationButtonTitle(for: step, risk: descriptor.risk))
      }
      .controlSize(.small)
      .fixedSize()
      .disabled(isBusy || conversationID == nil)
    }
  }

  private func handleConfirmation(
    for step: WorkbenchAutomationStep,
    risk: WorkbenchAutomationRisk
  ) {
    guard !isBusy, let conversationID else { return }
    if step.command == .publishOnline,
      step.publishAuthorization == nil
    {
      actions.executeAutomationStep(conversationID, message.id, step.id)
    } else if risk == .contentChange {
      guard
        let preview = actions.previewAutomationStep(
          conversationID,
          message.id,
          step.id
        )
      else { return }
      draftPreview = AutomationDraftPreviewItem(
        stepID: step.id,
        preview: preview,
      )
    } else {
      externalConfirmationStep = step
    }
  }

  private func shouldOfferConfirmation(for step: WorkbenchAutomationStep) -> Bool {
    guard step.status == .proposed || step.status == .awaitingConfirmation else { return false }
    return plan.requiresConfirmation(for: step)
  }

  private var hasExecutableSafeSteps: Bool {
    return plan.steps.contains { step in
      guard step.status == .proposed,
        WorkbenchAutomationRegistry.descriptor(for: step.command) != nil
      else { return false }
      return !plan.requiresConfirmation(for: step)
    }
  }

  private var isBusy: Bool {
    isChatRunning || isAutomationRunning
  }

  private var showsPlanActions: Bool {
    plan.steps.contains { !$0.status.isTerminal }
  }

  private var statusTitle: LocalizedStringKey {
    return switch plan.status {
    case .proposed: "待执行"
    case .running: "执行中"
    case .awaitingConfirmation: "等待确认"
    case .succeeded: "已完成"
    case .partiallySucceeded: "部分完成"
    case .failed: "已停止"
    case .cancelled: "已取消"
    }
  }

  private var statusSystemImage: String {
    return switch plan.status {
    case .proposed: "clock"
    case .running: "hourglass"
    case .awaitingConfirmation: "hand.raised"
    case .succeeded: "checkmark.circle.fill"
    case .partiallySucceeded: "circle.lefthalf.filled"
    case .failed: "xmark.octagon.fill"
    case .cancelled: "slash.circle"
    }
  }

  private var statusColor: Color {
    return switch plan.status {
    case .succeeded: WorkbenchTheme.success
    case .failed: WorkbenchTheme.risk
    case .awaitingConfirmation, .partiallySucceeded: WorkbenchTheme.warning
    case .proposed, .running: WorkbenchTheme.progress
    case .cancelled: WorkbenchTheme.secondaryText
    }
  }

  private func stepStatusSystemImage(_ status: WorkbenchAutomationStepStatus) -> String {
    switch status {
    case .proposed: "circle"
    case .running: "hourglass"
    case .awaitingConfirmation: "hand.raised.fill"
    case .succeeded: "checkmark"
    case .failed: "xmark"
    case .cancelled: "slash"
    }
  }

  private func stepStatusColor(_ status: WorkbenchAutomationStepStatus) -> Color {
    switch status {
    case .succeeded: WorkbenchTheme.success
    case .failed: WorkbenchTheme.risk
    case .awaitingConfirmation: WorkbenchTheme.warning
    case .running, .proposed: WorkbenchTheme.progress
    case .cancelled: WorkbenchTheme.secondaryText
    }
  }

  private func riskColor(_ risk: WorkbenchAutomationRisk) -> Color {
    switch risk {
    case .readOnly: WorkbenchTheme.info
    case .reversible: WorkbenchTheme.success
    case .contentChange: WorkbenchTheme.warning
    case .externalEffect: WorkbenchTheme.risk
    }
  }

  private var externalConfirmationTitle: String {
    guard let step = externalConfirmationStep,
      let descriptor = WorkbenchAutomationRegistry.descriptor(for: step.command)
    else {
      return String(localized: "确认外部操作")
    }
    return String(
      format: String(localized: "确认“%@”？"),
      locale: .autoupdatingCurrent,
      descriptor.title
    )
  }

  private func confirmationTargetTitle(for step: WorkbenchAutomationStep) -> String {
    guard step.arguments.draftID == currentDraft.id else {
      return step.arguments.draftID?.uuidString ?? String(localized: "未知目标")
    }
    return currentDraft.title.nilIfEmpty ?? String(localized: "未命名文章")
  }

  private func externalConfirmationMessage(
    for step: WorkbenchAutomationStep,
    descriptor: WorkbenchAutomationCommandDescriptor
  ) -> String {
    if step.command == .publishOnline,
      let authorization = step.publishAuthorization
    {
      let scope = authorization.scope
      let files = scope.files.map { "- \($0.path)" }.joined(separator: "\n")
      return """
        站点：\(scope.siteName)
        仓库：\(scope.repositoryProviderDisplayName) · \(scope.repositoryDisplayName)
        目标分支：\(scope.targetBranch)
        发布模式：\(scope.publishModeDisplayName)
        完整文件范围（\(scope.files.count)）：
        \(files)

        执行前将重新计算并比对目标、路径、内容摘要和 Git 基线。任何变化都会拒绝发布并要求重新确认。
        """
    }
    return String(
      format: String(localized: "“%@”将作用于文章“%@”。软件只执行这一项，不会自动确认后续步骤。"),
      locale: .autoupdatingCurrent,
      descriptor.title,
      confirmationTargetTitle(for: step)
    )
  }

  private func confirmationButtonTitle(
    for step: WorkbenchAutomationStep,
    risk: WorkbenchAutomationRisk
  ) -> LocalizedStringKey {
    if step.command == .publishOnline,
      step.publishAuthorization == nil
    {
      return "审阅发布"
    }
    return risk == .contentChange ? "预览修改" : "确认执行"
  }

  @ViewBuilder
  private func publishAuthorizationScope(
    _ authorization: AIPublishAuthorizationSnapshot
  ) -> some View {
    let scope = authorization.scope
    VStack(alignment: .leading, spacing: 3) {
      Text(verbatim: "站点：\(scope.siteName)")
      Text(
        verbatim:
          "目标：\(scope.repositoryProviderDisplayName) · \(scope.repositoryDisplayName) · \(scope.targetBranch)"
      )
      Text(verbatim: "模式：\(scope.publishModeDisplayName)")
      Text(verbatim: "完整文件范围（\(scope.files.count)）")
        .fontWeight(.semibold)
      ForEach(scope.files, id: \.path) { file in
        Text(verbatim: "• \(file.path)")
          .textSelection(.enabled)
      }
      Text(
        verbatim: "授权有效至：\(authorization.expiresAt.formatted(date: .abbreviated, time: .standard))")
    }
    .font(.workbenchMetadata)
    .foregroundStyle(.workbenchSecondary)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.top, WorkbenchSpacing.tight)
  }
}

private struct AutomationDraftPreviewItem: Identifiable {
  var id: UUID { stepID }
  let stepID: UUID
  let preview: WorkbenchAutomationDraftPreview
}

private struct AutomationStepStatusIndicator: View {
  let status: WorkbenchAutomationStepStatus

  var body: some View {
    ZStack {
      Circle()
        .fill(stepStatusColor.opacity(status == .running ? 0.22 : 0.14))

      Image(systemName: stepStatusSystemImage)
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(stepStatusColor)
    }
    .frame(width: 25, height: 25)
  }

  private var stepStatusSystemImage: String {
    switch status {
    case .proposed: "circle"
    case .running: "hourglass"
    case .awaitingConfirmation: "hand.raised.fill"
    case .succeeded: "checkmark"
    case .failed: "xmark"
    case .cancelled: "slash"
    }
  }

  private var stepStatusColor: Color {
    switch status {
    case .succeeded: WorkbenchTheme.success
    case .failed: WorkbenchTheme.risk
    case .awaitingConfirmation: WorkbenchTheme.warning
    case .running, .proposed: WorkbenchTheme.progress
    case .cancelled: WorkbenchTheme.secondaryText
    }
  }
}
