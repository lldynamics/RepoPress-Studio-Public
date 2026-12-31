import AppKit
import PublishingAICore
import PublishingWorkbenchCore
import SwiftUI

struct AIChatConnectionTestRequestIdentity: Hashable {
  let scope: AIChatConnectionTestScope
  let connectionProfileID: UUID
  let config: AIProviderConfig
  let model: String
}

struct AIChatModelQuickSwitchSheet: View {
  let ai: WorkbenchAIFeatureFacade
  @ObservedObject var chatState: WorkbenchAIChatFeatureFacade
  let draft: ArticleDraft?
  var generalConversationID: UUID?

  @Environment(\.dismiss) private var dismiss
  @State private var searchText = ""
  @State private var customModelInput = ""
  @State private var testedConnection:
    (identity: AIChatConnectionTestRequestIdentity, report: AIConnectionTestReport)?
  @State private var failedConnectionTest: AIChatConnectionTestRequestIdentity?
  @State private var testedKeyAvailability: KeychainTokenAvailability?
  @State private var connectionTestRequestState = AIChatConnectionTestRequestState()
  @State private var connectionTestTask: Task<Void, Never>?
  @State private var didCopyActiveModel = false

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label(String(localized: "AI 快捷切换"), systemImage: "cpu")
          .font(.workbenchHeadline)
        Spacer()
        Button {
          dismiss()
        } label: {
          Image(systemName: "xmark")
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .accessibilityLabel(String(localized: "关闭 AI 快捷切换"))
        .keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, WorkbenchSpacing.content)
      .padding(.vertical, WorkbenchSpacing.content)

      Divider()

      connectionStatusCard
        .padding(WorkbenchSpacing.content)
      searchBar

      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if !hasSearchResults {
            noSearchResultsView
          } else {
            if !filteredProfiles.isEmpty {
              connectionProfilesSection
                .disabled(!canChangeSelection)
            }
            modelSection
              .disabled(!canChangeSelection)
          }
        }
        .padding(WorkbenchSpacing.content)
      }

      Divider()

      HStack(spacing: WorkbenchSpacing.control) {
        Button {
          testConnection()
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "network")
              .symbolVariant(isTestingConnection ? .fill : .none)
            Text(
              isTestingConnection
                ? String(localized: "测试中…")
                : String(localized: "测试连接")
            )
          }
        }
        .disabled(
          !canChangeSelection || isTestingConnection || currentConnectionTestIdentity == nil
            || currentConfig.isRetiredAccountConnection
        )

        if let activeModel = currentSelection?.activeModel.nilIfEmpty {
          Button {
            ClipboardWriter.copy(
              activeModel,
              successMessage: String(localized: "已复制模型名称。")
            ) { _ in
              didCopyActiveModel = true
            }
          } label: {
            Label(
              didCopyActiveModel ? "已复制模型名" : "复制模型名",
              systemImage: didCopyActiveModel ? "checkmark" : "doc.on.doc"
            )
          }
          .accessibilityIdentifier("ai-quick-switch-copy-model")
        }

        Spacer()

        Button(String(localized: "完成")) {
          dismiss()
        }
        .keyboardShortcut(.defaultAction)
      }
      .controlSize(.small)
      .padding(.horizontal, WorkbenchSpacing.content)
      .padding(.vertical, WorkbenchSpacing.card)
    }
    .frame(minWidth: 500, idealWidth: 560, minHeight: 620, idealHeight: 720)
    .workbenchGlassContainer(material: .regularMaterial)
    .onExitCommand { dismiss() }
    .onAppear {
      refreshCurrentKeyAvailability()
      synchronizeCustomModelInput()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    {
      _ in refreshCurrentKeyAvailability()
    }
    .onChange(of: currentConnection?.id) { _, _ in
      refreshCurrentKeyAvailability()
    }
    .onChange(of: currentConnectionTestIdentity) { _, _ in
      invalidateConnectionTest()
      synchronizeCustomModelInput()
    }
    .onChange(of: currentSelectedModel) { _, _ in
      didCopyActiveModel = false
      invalidateConnectionTest()
      synchronizeCustomModelInput()
    }
    .onDisappear {
      invalidateConnectionTest()
    }
  }

  var isGeneralMode: Bool {
    ai.chatContextMode == .general || draft == nil
  }

  var displayedGeneralConversation: AIConversation? {
    if let generalConversationID {
      return ai.generalChatConversation(withID: generalConversationID)
    }
    return ai.activeGeneralChatConversation
  }

  var currentConnection: AIConnectionProfile? {
    if isGeneralMode {
      if let conversation = displayedGeneralConversation {
        guard let id = conversation.connectionProfileID else { return nil }
        return chatState.chatConnectionProfiles.first { $0.id == id }
      }
      return generalConversationID == nil ? chatState.activeChatConnectionProfile : nil
    }
    return draft.map(ai.chatConnectionProfile(for:))
  }

  var currentConfig: AIProviderConfig {
    currentConnection?.config ?? AIProviderConfig()
  }

  var currentGrade: AIChatModelGrade {
    if isGeneralMode {
      return displayedGeneralConversation?.modelGrade ?? chatState.chatModelGrade
    }
    return draft.map { ai.chatModelGrade(for: $0) } ?? chatState.chatModelGrade
  }

  var currentSelectedModel: String {
    let selected =
      isGeneralMode
      ? displayedGeneralConversation?.selectedModel ?? chatState.chatSelectedModel
      : draft.map { ai.chatSelectedModel(for: $0) } ?? chatState.chatSelectedModel
    guard selected.nilIfEmpty != nil else { return selected }
    return AIChatModelCatalog.model(for: .custom, config: currentConfig, currentModel: selected)
  }

  var currentSelection: AIChatModelSelectionPresentation? {
    return AIChatModelSelectionPresentationService.presentation(
      grade: currentGrade,
      selectedModel: currentSelectedModel,
      config: currentConfig
    )
  }

  var modelCandidates: [AIChatInspectorModelGradeCandidate] {
    AIChatQuickSwitchPresentation.distinctCandidates(
      AIChatInspectorHeaderPresentation.modelGradeCandidates(
        for: currentConfig, currentModel: currentSelectedModel))
  }

  var connectionStatusColor: Color {
    if hasConnectionTestFailure { return WorkbenchTheme.warning }
    if connectionReport != nil { return WorkbenchTheme.success }
    return currentReadiness.isReady ? WorkbenchTheme.success : WorkbenchTheme.warning
  }

  private var isTestingConnection: Bool {
    connectionTestRequestState.isTesting
  }

  var currentConnectionTestIdentity: AIChatConnectionTestRequestIdentity? {
    guard let currentConnection, let scope = currentConnectionTestScope else { return nil }
    return AIChatConnectionTestRequestIdentity(
      scope: scope,
      connectionProfileID: currentConnection.id,
      config: currentConnection.config,
      model: currentConnection.config.requestModel(resolving: currentSelection?.activeModel)
    )
  }

  private var currentConnectionTestScope: AIChatConnectionTestScope? {
    if isGeneralMode {
      if let conversation = displayedGeneralConversation, !conversation.isArchived {
        return .general(
          conversationID: conversation.id, followsActiveConversation: generalConversationID == nil)
      }
      return generalConversationID == nil && displayedGeneralConversation == nil ? .newGeneral : nil
    }
    return draft.flatMap(ai.chatConnectionTestScope(for:))
  }

  var connectionReport: AIConnectionTestReport? {
    guard currentReadiness.isReady, currentKeyAvailability == testedKeyAvailability,
      let testedConnection,
      testedConnection.identity == currentConnectionTestIdentity
    else {
      return nil
    }
    return testedConnection.report
  }

  var hasConnectionTestFailure: Bool {
    failedConnectionTest != nil && failedConnectionTest == currentConnectionTestIdentity
      && currentKeyAvailability == testedKeyAvailability
  }

  var connectionStatusTitle: String {
    if hasConnectionTestFailure { return String(localized: "连接测试未完成") }
    if let connectionReport { return connectionReport.headline }
    return currentReadiness.title
  }

  var currentReadiness: AIChatConnectionReadiness {
    AIChatConnectionStatusPresentation.readiness(
      for: currentConfig,
      activeModel: currentSelection?.activeModel,
      hasToken: currentKeyAvailability.hasToken,
      hasDraft: draft != nil || isGeneralMode
    )
  }

  private var currentKeyAvailability: KeychainTokenAvailability {
    if !isGeneralMode, let draft { return chatState.keyAvailability(for: draft) }
    return currentConnection.map { chatState.keyAvailability(forConnectionProfileID: $0.id) }
      ?? KeychainTokenAvailability(hasToken: false)
  }

  private func refreshCurrentKeyAvailability() {
    guard let currentConnection else { return }
    ai.refreshKeyAvailability(forConnectionProfileID: currentConnection.id)
  }

  private var searchBar: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      TextField(String(localized: "搜索模型名称或配置档案…"), text: $searchText)
        .textFieldStyle(.plain)
        .font(.workbenchBody)
        .accessibilityLabel(String(localized: "搜索模型名称或配置档案…"))
      if !searchText.isEmpty {
        Button {
          searchText = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .accessibilityLabel(String(localized: "清空搜索"))
      }
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.control)
    .background(
      Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .overlay(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .stroke(Color.primary.opacity(0.09), lineWidth: 1)
    )
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.top, WorkbenchSpacing.card)
    .padding(.bottom, 2)
  }

  private var noSearchResultsView: some View {
    VStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .font(.workbenchTitle2)
        .foregroundStyle(.workbenchSecondary)
      Text(String(localized: "未找到匹配的模型或连接配置"))
        .font(.workbenchBody.weight(.medium))
        .foregroundStyle(.workbenchSecondary)
      Button(String(localized: "清空搜索")) {
        searchText = ""
      }
      .buttonStyle(.borderless)
      .controlSize(.small)
      .padding(.top, WorkbenchSpacing.tight)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, WorkbenchSpacing.spacious)
  }

  var filteredProfiles: [AIConnectionProfile] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let available = chatState.chatConnectionProfiles.filter {
      !$0.config.isRetiredAccountConnection
    }
    guard !query.isEmpty else { return available }
    return available.filter {
      $0.name.lowercased().contains(query) || $0.summary.lowercased().contains(query)
    }
  }

  var filteredModelCandidates: [AIChatInspectorModelGradeCandidate] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !query.isEmpty else { return modelCandidates }
    return modelCandidates.filter {
      $0.title.lowercased().contains(query) || $0.model.lowercased().contains(query)
    }
  }

  var hasSearchResults: Bool {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return true }
    return !filteredProfiles.isEmpty || !filteredModelCandidates.isEmpty || showsCustomModelOption
  }

  var modelSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(String(localized: "选择模型"))
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(.workbenchSecondary)

      if currentConfig.isRetiredAccountConnection {
        Text(AIConnectionEntryPresentation.legacyMessage)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      } else {
        standardModelSection
      }

      if !currentConfig.isRetiredAccountConnection {
        Button {
          guard canChangeSelection else { return }
          selectModelGrade(.standard)
          synchronizeCustomModelInput()
        } label: {
          Label(String(localized: "恢复默认模型"), systemImage: "arrow.counterclockwise")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.top, 2)
      }
    }
  }

  private var standardModelSection: some View {
    Group {
      ForEach(filteredModelCandidates) { candidate in
        Button {
          guard canChangeSelection else { return }
          selectModelGrade(candidate.grade)
        } label: {
          HStack(spacing: 9) {
            Image(
              systemName: isGradeCandidateSelected(candidate)
                ? "checkmark.circle.fill" : "circle"
            )
            .foregroundStyle(
              isGradeCandidateSelected(candidate)
                ? WorkbenchTheme.primary : WorkbenchTheme.secondaryText
            )
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) {
                Text(candidate.title)
                  .font(.workbenchBody.weight(.medium))

              }
              Text(candidate.model)
                .font(.workbenchMetadata.monospaced())
                .foregroundStyle(.workbenchSecondary)
                .lineLimit(2)
                .truncationMode(.tail)
                .help(candidate.model)
            }
            Spacer(minLength: 8)
          }
          .quickSwitchSelectionRow(isSelected: isGradeCandidateSelected(candidate))
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .accessibilityAddTraits(isGradeCandidateSelected(candidate) ? .isSelected : [])
      }

      if showsCustomModelOption {
        Button {
          synchronizeCustomModelInput()
          guard canChangeSelection else { return }
          selectModelGrade(.custom)
        } label: {
          HStack(spacing: 9) {
            Image(
              systemName: currentGrade == .custom
                ? "checkmark.circle.fill" : "circle"
            )
            .foregroundStyle(
              currentGrade == .custom
                ? WorkbenchTheme.primary : WorkbenchTheme.secondaryText
            )
            Text(String(localized: "自定义模型"))
              .font(.workbenchBody.weight(.medium))
            Spacer(minLength: 8)
          }
          .quickSwitchSelectionRow(isSelected: currentGrade == .custom)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .accessibilityAddTraits(currentGrade == .custom ? .isSelected : [])
      }

      if AIChatInspectorHeaderPresentation.showsCustomModelInput(selection: currentSelection) {
        HStack(spacing: WorkbenchSpacing.icon) {
          TextField(String(localized: "输入模型名"), text: $customModelInput)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel(String(localized: "自定义模型名称"))
            .onSubmit(applyCustomModel)

          if !customModelInput.isEmpty {
            Button {
              customModelInput = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.workbenchSecondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(String(localized: "清空自定义模型名"))
            .accessibilityIdentifier("ai-quick-switch-custom-model-clear")
          }

          Button(String(localized: "应用"), action: applyCustomModel)
            .disabled(customModelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
    }
  }

  private func isGradeCandidateSelected(_ candidate: AIChatInspectorModelGradeCandidate) -> Bool {
    currentGrade != .custom && currentSelection?.activeModel == candidate.model
  }

  var canChangeSelection: Bool {
    guard !ai.isChatRunning, !ai.isAutomationRunning else { return false }
    if isGeneralMode {
      return (generalConversationID == nil || displayedGeneralConversation != nil)
        && displayedGeneralConversation?.isArchived != true
    }
    guard let draft, let currentDraft = ai.chatDraft(for: draft.id) else { return false }
    return currentDraft.siteProfileID == draft.siteProfileID
      && currentDraft.isGeneralDraft == draft.isGeneralDraft
  }

  var showsCustomModelOption: Bool {
    AIChatQuickSwitchPresentation.matchesCustomModel(
      searchText, selectedModel: currentSelectedModel)
  }

  func selectConnection(_ profileID: UUID) {
    guard canChangeSelection else { return }
    if isGeneralMode {
      if let conversation = displayedGeneralConversation {
        ai.setGeneralChatConnectionProfile(profileID, conversationID: conversation.id)
      } else if generalConversationID == nil {
        _ = ai.startNewGeneralChatConversation(connectionProfileID: profileID)
      }
    } else if let draft {
      ai.selectChatConnectionProfile(profileID, for: draft)
    }
    synchronizeCustomModelInput()
  }

  func selectModelGrade(_ grade: AIChatModelGrade) {
    guard canChangeSelection else { return }
    if isGeneralMode {
      guard let conversation = generalConversationForSelection() else { return }
      ai.setGeneralChatModelGrade(grade, conversationID: conversation.id)
    } else if let draft {
      ai.setChatModelGrade(grade, for: draft)
    }
  }

  private func generalConversationForSelection() -> AIConversation? {
    if let conversation = displayedGeneralConversation { return conversation }
    guard generalConversationID == nil else { return nil }
    return ai.startNewGeneralChatConversation(connectionProfileID: currentConnection?.id)
  }

  func synchronizeCustomModelInput() {
    customModelInput =
      currentSelectedModel.nilIfEmpty
      ?? currentSelection?.activeModel
      ?? ""
  }

  private func applyCustomModel() {
    let model = customModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard canChangeSelection, !model.isEmpty else { return }
    customModelInput = model
    if isGeneralMode {
      guard let conversation = generalConversationForSelection() else { return }
      ai.setGeneralChatSelectedModel(model, conversationID: conversation.id)
    } else {
      if let draft { ai.setChatCustomModel(model, for: draft) }
    }
  }

  private func testConnection() {
    guard canChangeSelection, let identity = currentConnectionTestIdentity,
      !identity.config.isRetiredAccountConnection
    else { return }
    refreshCurrentKeyAvailability()
    testedKeyAvailability = currentKeyAvailability
    let request = connectionTestRequestState.begin(for: identity)
    testedConnection = nil
    failedConnectionTest = nil
    connectionTestTask?.cancel()
    connectionTestTask = Task {
      let report = await ai.testChatConnection(
        scope: identity.scope,
        connectionProfileID: identity.connectionProfileID,
        model: identity.model,
        expectedConfig: identity.config
      )
      guard !Task.isCancelled, let currentConnectionTestIdentity else { return }
      guard
        connectionTestRequestState.finish(
          request,
          whileCurrentIdentityIs: currentConnectionTestIdentity
        )
      else { return }
      testedConnection = report.map { (identity, $0) }
      failedConnectionTest = report == nil ? identity : nil
    }
  }

  private func invalidateConnectionTest() {
    connectionTestTask?.cancel()
    connectionTestTask = nil
    connectionTestRequestState.invalidate()
    testedConnection = nil
    failedConnectionTest = nil
  }
}
