import PublishingWorkbenchCore
import SwiftUI

@MainActor
struct SettingsAITabFactory {
  static func make(context: SettingsContext) -> some View {
    AIConnectionManagerView(context: context)
  }

  static func makeEditor(
    context: SettingsContext, connectionID: UUID, selection: Binding<UUID>
  ) -> some View {
    let connection =
      context.store.aiConnectionProfile(for: connectionID)
      ?? context.store.activeAIConnectionProfile
    return AISettingsView(
      activeProfileBinding: context.activeProfileBinding,
      connectionProfiles: context.store.aiConnectionProfiles,
      referencingSiteProfiles: context.store.profiles,
      activeConnectionProfileID: connectionID,
      selectedConnectionProfileID: selection,
      updateConnectionProfile: { profile in
        context.store.updateAIConnectionProfile(profile)
      },
      renameConnectionProfile: { id, name in
        guard let current = context.store.aiConnectionProfile(for: id),
          let renamed = AIConnectionManagementPresentation.renamed(current, to: name)
        else { return false }
        return context.store.updateAIConnectionProfile(renamed)
      },
      reconfigureConnectionProfile: {
        connectionID, expectedConfig, proposedConfig, referencingSites in
        context.store.reconfigureAIConnectionProfile(
          connectionID,
          expectedConfig: expectedConfig,
          proposedConfig: proposedConfig,
          expectedReferencingSites: referencingSites
        )
      },
      createConnectionProfile: { name, preset in
        context.store.createAIConnectionProfile(named: name, preset: preset)
      },
      connectionConfigurationStates: {
        AIConnectionConfigurationPresentation.states(for: context.store.aiConnectionProfiles) {
          context.store.ai.keyAvailability(forConnectionProfileID: $0)
        }
      },
      currentActionMessage: {
        context.store.ai.actionMessage
      },
      deleteConnectionProfile: { profileID in
        context.store.deleteAIConnectionProfile(profileID)
      },
      deletableConnectionProfiles: context.store.aiConnectionProfiles.filter {
        context.store.canDeleteAIConnectionProfile($0.id)
      },
      credentialStorageMode: context.store.ai.credentialStorageMode(
        forConnectionProfileID: connectionID
      ),
      tokenAvailability: connectionID == context.store.activeAIConnectionProfile.id
        ? context.store.ai.tokenAvailability
        : context.store.ai.keyAvailability(forConnectionProfileID: connectionID),
      isActionRunning: context.store.ai.isActionRunning,
      actionMessage: context.store.ai.actionMessage,
      dataSharingConsent: context.store.ai.dataSharingConsent(for: connection.config),
      shouldFocusAPIKey: context.healthDestination == .aiKey,
      healthNavigationRequestID: context.healthNavigationRequestID,
      navigationDestination: context.navigationDestination,
      navigationRequestID: context.navigationRequestID,
      selectedSubsection: context.selectedSubsection,
      saveAPIKey: { token in
        context.store.ai.saveAPIKey(token, connectionProfileID: connectionID)
      },
      deleteAPIKey: {
        context.store.ai.deleteAPIKey(connectionProfileID: connectionID)
      },
      refreshKeyAvailability: {
        context.store.ai.refreshKeyAvailability(forConnectionProfileID: connectionID)
      },
      setCredentialStorageMode: { mode in
        context.store.ai.setCredentialStorageMode(mode, connectionProfileID: connectionID)
      },
      testConnection: { probeCapabilities in
        await context.store.ai.testConnection(
          connectionProfileID: connectionID, probeCapabilities: probeCapabilities
        )
      },
      discoverModels: { connectionProfileID, config in
        try await context.store.ai.discoverModels(
          for: connectionProfileID,
          config: config
        )
      },
      setRemoteAIEnabled: { enabled in
        context.store.ai.setRemoteAIEnabled(enabled)
      },
      grantDataSharingConsent: {
        guard let config = context.store.aiConnectionProfile(for: connectionID)?.config else {
          return
        }
        context.store.ai.grantDataSharingConsent(for: config, enablingRemoteAI: false)
      },
      revokeDataSharingConsent: {
        context.store.ai.revokeDataSharingConsent(connectionProfileID: connectionID)
      },
      siteSections: makeSiteSections(context: context),
      connectionDeletionRestriction: AIConnectionManagementPresentation.deletionRestriction(
        isRetired: connection.config.isRetiredAccountConnection,
        connectionCount: context.store.aiConnectionProfiles.count,
        siteNames: context.store.profiles.filter { $0.aiConnectionProfileID == connectionID }.map(
          \.name),
        conversationCount: context.store.aiConversations.filter {
          $0.scope == .general && $0.connectionProfileID == connectionID
        }.count)
    )
  }

  private static func makeSiteSections(context: SettingsContext) -> some View {
    Group {
      Section("站点独立偏好") {
        Picker(
          "配置站点",
          selection: Binding(
            get: { context.store.activeProfileID }, set: { context.store.selectProfile($0) }
          )
        ) {
          ForEach(context.store.publishingProfiles) { profile in
            Text(profile.name).tag(profile.id)
          }
        }
        .accessibilityIdentifier("settings-ai-site-preferences-picker")
        Text("所有站点都可使用上方的共享连接。这里只为所选站点选择连接和写作偏好，不会改动其他站点。")
          .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
      }
      AISiteSettingsView(
        activeProfileBinding: context.activeProfileBinding,
        connectionProfiles: context.store.aiConnectionProfiles,
        selectedConnectionProfileID: Binding(
          get: { context.store.activeAIConnectionProfile.id },
          set: { _ = context.store.selectAIConnectionProfile($0) }
        ),
        currentActionMessage: {
          context.store.ai.actionMessage
        },
        writingStyleArticles: context.store.drafts.filter { draft in
          draft.belongs(toSiteProfileID: context.store.activeProfileID)
            && !draft.isPrivate
            && !draft.bodyMarkdown.trimmedForPublishing.isEmpty
        },
        writingStylePreview: context.store.aiWritingStylePreview,
        isWritingStyleExtractionRunning: context.store.isAIWritingStyleExtractionRunning,
        generateWritingStylePreview: { articleIDs in
          await context.store.generateAIWritingStyleProfile(exemplarArticleIDs: Array(articleIDs))
        },
        applyWritingStylePreview: { preview in
          context.store.applyAIWritingStyleProfile(preview)
        },
        discardWritingStylePreview: {
          context.store.discardAIWritingStyleProfilePreview()
        },
        siteProfiles: context.store.publishingProfiles.map { (id: $0.id, name: $0.name) },
        selectSite: { context.store.selectProfile($0) }
      )
      AIUsageSummarySection(
        conversations: context.store.aiConversations,
        connections: context.store.aiConnectionProfiles,
        ledgerFileURL: context.store.aiUsageLedgerFileURL
      )
    }
  }
}

/// Editing selection belongs to this settings surface, not to the current site.
private struct AIConnectionManagerView: View {
  let context: SettingsContext
  @State private var selectedConnectionID: UUID?

  private var connectionID: UUID {
    if let selectedConnectionID,
      context.store.aiConnectionProfile(for: selectedConnectionID) != nil
    {
      return selectedConnectionID
    }
    return context.store.activeAIConnectionProfile.id
  }

  var body: some View {
    SettingsAITabFactory.makeEditor(
      context: context,
      connectionID: connectionID,
      selection: Binding(
        get: { connectionID },
        set: { selectedConnectionID = $0 }
      )
    )
    .id(connectionID)
    .onChange(of: context.navigationRequestID) { _, _ in
      selectedConnectionID = context.store.activeAIConnectionProfile.id
    }
    .onChange(of: context.healthNavigationRequestID) { _, _ in
      if context.healthDestination == .aiKey {
        selectedConnectionID = context.store.activeAIConnectionProfile.id
      }
    }
  }
}

struct AIUsageSummarySection: View {
  let conversations: [AIConversation]
  var connections: [AIConnectionProfile] = []
  let ledgerFileURL: URL

  @State private var additionalRecords: [AIUsageRecord] = []
  @State private var ledgerPendingRemoval: URL?
  @State private var statusMessage: String?

  private var summary: AIUsageDashboardSummary {
    AIUsageLedgerService().summarize(
      conversations: conversations,
      additionalRecords: additionalRecords, connections: connections
    )
  }

  var body: some View {
    Section {
      bucketRow(title: String(localized: "今日"), bucket: summary.today)
      bucketRow(title: String(localized: "近 30 天"), bucket: summary.last30Days)
      bucketRow(title: String(localized: "累计（已保存会话与账本）"), bucket: summary.allTime)

      if !summary.byModel.isEmpty {
        DisclosureGroup(String(localized: "按模型分布（\(summary.byModel.count)）")) {
          ForEach(summary.byModel.prefix(8)) { item in
            HStack(spacing: WorkbenchSpacing.control) {
              Text(verbatim: item.modelID)
                .font(.workbenchMetadata.monospaced())
                .lineLimit(1)
              Spacer()
              Text(
                String(
                  format: String(localized: "%lld 次 · %@ tokens · %@"),
                  Int64(item.requestCount),
                  item.totalTokens.formatted(),
                  formattedUSD(item.estimatedCostUSD)
                )
              )
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .monospacedDigit()
            }
          }
        }
      }

      if !additionalRecords.isEmpty {
        Button(String(localized: "清除附加账本记录"), role: .destructive) {
          ledgerPendingRemoval = ledgerFileURL
        }
        .buttonStyle(.bordered)
        .confirmationDialog(
          String(localized: "清除附加账本记录"),
          isPresented: Binding(
            get: { ledgerPendingRemoval != nil },
            set: { if !$0 { ledgerPendingRemoval = nil } }
          ),
          titleVisibility: .visible, presenting: ledgerPendingRemoval
        ) { pendingURL in
          Button(String(localized: "清除附加账本记录"), role: .destructive) {
            guard pendingURL == ledgerFileURL else { return }
            clearLedger()
          }
          Button(String(localized: "取消"), role: .cancel) {}
        } message: { _ in
          Text(String(localized: "清除后无法恢复。已保存的对话及其用量记录会保留。"))
        }
      }

      Text(
        String(
          localized:
            "统计完全在本地根据已保存对话的 token 用量与模型单价估算，仅供参考，以服务商实际账单为准。"
        )
      )
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
      .fixedSize(horizontal: false, vertical: true)

      if let statusMessage {
        Text(statusMessage)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    } header: {
      Text(String(localized: "本地 AI 用量与费用估算"))
    }
    .onAppear { reloadLedger() }
  }

  private func bucketRow(title: String, bucket: AIUsageBucketSummary) -> some View {
    LabeledContent(title) {
      Text(
        String(
          format: String(localized: "%lld 次 · %@ tokens（约 %@）"),
          Int64(bucket.requestCount),
          bucket.totalTokens.formatted(),
          formattedUSD(bucket.estimatedCostUSD)
        )
      )
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
      .monospacedDigit()
    }
  }

  private func formattedUSD(_ amount: Double) -> String {
    if amount <= 0 { return "$0.00" }
    if amount < 0.01 { return String(format: "$%.4f", amount) }
    return String(format: "$%.2f", amount)
  }

  private func reloadLedger() {
    additionalRecords = AIUsageLedgerService().loadRecords(from: ledgerFileURL)
  }

  private func clearLedger() {
    do {
      try AIUsageLedgerService().clearRecords(at: ledgerFileURL)
      additionalRecords = []
      statusMessage = String(localized: "已清除附加 AI 用量账本记录。")
    } catch {
      statusMessage = error.localizedDescription
    }
  }
}
