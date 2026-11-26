import PublishingAICore
import SwiftUI

enum AIChatQuickSwitchPresentation {
  /// A tier is not a distinct choice when this endpoint resolves it to the same model.
  static func distinctCandidates(
    _ candidates: [AIChatInspectorModelGradeCandidate]
  ) -> [AIChatInspectorModelGradeCandidate] {
    var result: [AIChatInspectorModelGradeCandidate] = []
    for candidate in candidates where !candidate.model.isEmpty {
      if let index = result.firstIndex(where: { $0.model == candidate.model }) {
        if candidate.grade == .standard { result[index] = candidate }
      } else {
        result.append(candidate)
      }
    }
    if result.count == 1, let candidate = result.first {
      return [
        .init(grade: candidate.grade, title: String(localized: "默认模型"), model: candidate.model)
      ]
    }
    return result
  }

  static func matchesCustomModel(_ query: String, selectedModel: String) -> Bool {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return query.isEmpty || String(localized: "自定义模型").localizedCaseInsensitiveContains(query)
      || "custom".localizedCaseInsensitiveContains(query)
      || (!selectedModel.isEmpty && selectedModel.localizedCaseInsensitiveContains(query))
  }
}

extension AIChatModelQuickSwitchSheet {
  var connectionStatusCard: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
        Image(systemName: "point.3.connected.trianglepath.dotted")
          .foregroundStyle(WorkbenchTheme.primary)
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text(String(localized: "当前使用"))
            .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
          Text(currentConnection?.name ?? String(localized: "未选择连接"))
            .font(.workbenchBody.weight(.semibold))
            .textSelection(.enabled)
          Text(currentSelection?.activeModel ?? String(localized: "未配置模型"))
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: WorkbenchSpacing.control)
        Label(
          connectionStatusTitle,
          systemImage: currentReadiness.isReady && !hasConnectionTestFailure
            ? "checkmark.circle" : "exclamationmark.circle"
        )
        .font(.workbenchMetadata)
        .foregroundStyle(connectionStatusColor)
      }
      Text(connectionReport?.detailText ?? connectionDetail)
        .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        .lineLimit(3).textSelection(.enabled)
      Divider()
      Text(selectionScopeDetail)
        .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(WorkbenchSpacing.card)
    .background(
      WorkbenchBackgroundStyle.subtle,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
    )
    .overlay(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
        .stroke(Color.primary.opacity(0.09), lineWidth: 1)
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ai-quick-switch-current-selection")
  }

  var selectionScopeDetail: String {
    if ai.isChatRunning || ai.isAutomationRunning {
      return String(localized: "请先停止当前 AI 任务，再切换连接或模型。")
    }
    if !canChangeSelection {
      return String(localized: "当前对话已不可用，请关闭后重新选择对话。")
    }
    if isGeneralMode {
      return String(localized: "选择立即用于当前对话，不改变其他对话或站点的连接。")
    }
    return String(localized: "连接切换应用于这篇文章所属的站点；模型只用于当前文章对话。")
  }

  var connectionDetail: String {
    if hasConnectionTestFailure {
      return String(localized: "请在 AI 设置中检查发送授权、API Key 和连接状态后重试。")
    }
    guard let currentConnection else {
      return String(localized: "当前对话的连接档案不可用，请选择有效档案。")
    }
    return currentConnection.config.normalizedBaseURL.isEmpty
      ? String(localized: "当前连接档案没有 Base URL，点击下方档案即可快速切换到已配置服务。")
      : String(localized: "Endpoint：") + currentConnection.config.normalizedBaseURL
  }

  var connectionProfilesSection: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      HStack {
        Text(String(localized: "选择连接"))
          .font(.workbenchMetadata.weight(.semibold)).foregroundStyle(.workbenchSecondary)
        Spacer()
        Text(verbatim: "\(filteredProfiles.count)")
          .font(.workbenchMetadata.monospacedDigit()).foregroundStyle(.workbenchSecondary)
      }
      ForEach(filteredProfiles) { profile in
        let isSelected = currentConnection?.id == profile.id
        Button {
          selectConnection(profile.id)
        } label: {
          HStack(spacing: WorkbenchSpacing.control) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
              .foregroundStyle(isSelected ? WorkbenchTheme.primary : WorkbenchTheme.secondaryText)
            VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
              Text(profile.name).font(.workbenchBody.weight(.medium))
              Text(profile.summary)
                .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
                .lineLimit(2).truncationMode(.middle).help(profile.summary)
            }
            Spacer(minLength: WorkbenchSpacing.control)
          }
          .quickSwitchSelectionRow(isSelected: isSelected)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("ai-quick-switch-connection-\(profile.id.uuidString)")
      }
    }
  }
}

extension View {
  func quickSwitchSelectionRow(isSelected: Bool) -> some View {
    self
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.control)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        isSelected ? WorkbenchTheme.primary.opacity(0.09) : Color.primary.opacity(0.025),
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
      .overlay(
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .stroke(isSelected ? WorkbenchTheme.primary.opacity(0.35) : Color.clear, lineWidth: 1)
      )
      .contentShape(Rectangle())
  }
}
