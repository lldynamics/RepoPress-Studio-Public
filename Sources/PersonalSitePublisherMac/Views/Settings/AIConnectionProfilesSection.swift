import PublishingWorkbenchCore
import SwiftUI

struct AIConnectionProfilesSection: View {
  enum Presentation {
    case siteSelection
    case sharedEditor
  }

  let profiles: [AIConnectionProfile]
  let referencingSiteProfiles: [SiteProfile]
  let selectedProfileID: Binding<UUID>
  let createProfile: (String, AIProviderPreset) -> AIConnectionProfile?
  let deleteProfile: (UUID) -> Bool
  let deletableProfiles: [AIConnectionProfile]
  let presentation: Presentation
  let currentSiteName: String
  var subsectionAnchor: SettingsSubsection? = nil
  var credentialStorageMode: AICredentialStorageMode = .keychain
  var deletionRestriction: String? = nil
  var configurationStates: [UUID: AIConnectionConfigurationState] = [:]
  @State private var showsIncompleteConnections = false
  @State private var pendingDeletion: AIConnectionDeletionReview?
  @State private var deletionError: String?

  private var selectedProfile: AIConnectionProfile? {
    profiles.first { $0.id == selectedProfileID.wrappedValue }
  }

  private var storageModeTitle: String {
    switch credentialStorageMode {
    case .localFile: return String(localized: "本地配置文件（明文）")
    case .keychain: return String(localized: "系统钥匙串（推荐）")
    case .session: return String(localized: "仅本次会话")
    }
  }

  private var canDeleteSelectedProfile: Bool {
    deletableProfiles.contains { $0.id == selectedProfileID.wrappedValue }
  }

  var body: some View {
    Section {
      switch presentation {
      case .siteSelection: siteSelectionContent
      case .sharedEditor: sharedEditorContent
      }
    } header: {
      Group {
        if presentation == .siteSelection { Text("当前站点的 AI 连接") } else { Text("AI 连接") }
      }
      .settingsSubsectionAnchor(subsectionAnchor)
    } footer: {
      switch presentation {
      case .siteSelection:
        Text("选择会立即应用到当前站点“\(currentSiteName)”。所有站点都可选择已有的共享连接。")
      case .sharedEditor:
        Text("所有站点和对话都可复用这些连接。这里只编辑配置，不会改变任何站点或对话的现有连接。")
      }
    }
    .confirmationDialog(
      "删除 AI 连接档案？",
      isPresented: Binding(
        get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
      titleVisibility: .visible
    ) {
      if let review = pendingDeletion {
        Button("删除“\(review.connection.name)”", role: .destructive) { confirmDeletion(review) }
      }
      Button("取消", role: .cancel) { pendingDeletion = nil }
    } message: {
      if let review = pendingDeletion {
        Text(
          "将删除此连接配置及其在“\(storageModeTitle)”中的 API Key。其他保存位置不会被访问；不会删除站点、文章、历史对话或其他连接。"
        )
        Text("服务地址：\(review.connection.config.baseURL)")
      }
    }
    .onChange(of: selectedProfileID.wrappedValue) { _, _ in
      pendingDeletion = nil
      deletionError = nil
    }
  }

  private var siteSelectionContent: some View {
    Group {
      LabeledContent("当前站点使用") {
        profilePicker(
          title: String(localized: "当前站点使用的 AI 连接档案"),
          identifier: "settings-site-ai-connection-picker")
      }
      if let selectedProfile {
        if selectedProfile.config.isRetiredAccountConnection {
          Text(AIConnectionEntryPresentation.legacyMessage)
            .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
            .accessibilityIdentifier("settings-site-ai-legacy-connection")
        }
        Text(selectedProfile.summary)
          .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
          .lineLimit(2).textSelection(.enabled)
          .accessibilityIdentifier("settings-site-ai-connection-summary")
      }
    }
  }

  private var sharedEditorContent: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      connectionList
      Divider().padding(.vertical, WorkbenchSpacing.tight)
      if let selectedProfile {
        HStack(spacing: WorkbenchSpacing.control) {
          addConnectionButton
          Spacer(minLength: WorkbenchSpacing.control)
          Button("删除此连接…", role: .destructive) {
            deletionError = nil
            pendingDeletion = .init(
              connection: selectedProfile, storageMode: credentialStorageMode.rawValue)
          }
          .disabled(!canDeleteSelectedProfile)
          .accessibilityIdentifier("settings-ai-delete-selected-connection")
        }
        if !canDeleteSelectedProfile {
          Label(
            deletionRestriction ?? String(localized: "此连接正在使用或是最后一个连接，暂时不能删除。"),
            systemImage: "info.circle"
          )
          .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
          .accessibilityIdentifier("settings-ai-delete-restriction")
        }
        let usage = AIConnectionUsagePresentation(
          connectionProfileID: selectedProfile.id, siteProfiles: referencingSiteProfiles)
        if deletionRestriction == nil && !usage.referencedSiteNames.isEmpty {
          Text(usage.referencedSitesDescription)
            .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
            .accessibilityIdentifier("settings-ai-connection-referencing-sites")
        }
      }
      if let deletionError {
        AccessibleStatusMessage(message: deletionError, severity: .error)
          .accessibilityIdentifier("settings-ai-delete-error")
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("settings-ai-visible-connection-management")
    .onChange(of: selectedProfile.map { configurationState(for: $0).isConfigured }) {
      wasConfigured, isConfigured in
      if wasConfigured == false && isConfigured == true { showsIncompleteConnections = false }
    }
  }

  private var addConnectionButton: some View {
    Button {
      guard let created = createProfile(String(localized: "新 AI 连接"), .custom) else { return }
      selectedProfileID.wrappedValue = created.id
    } label: {
      Label("添加 AI 服务", systemImage: "plus").font(.workbenchBody)
    }
    .workbenchProminentActionStyle()
    .accessibilityIdentifier("settings-ai-create-connection")
  }

  private var configuredProfiles: [AIConnectionProfile] {
    profiles.filter { configurationState(for: $0).isConfigured }
  }

  private var incompleteProfiles: [AIConnectionProfile] {
    profiles.filter { !configurationState(for: $0).isConfigured }
  }

  private func configurationState(for profile: AIConnectionProfile)
    -> AIConnectionConfigurationState
  {
    configurationStates[profile.id]
      ?? AIConnectionConfigurationPresentation.state(for: profile.config, availability: nil)
  }

  private var connectionList: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.control) {
        Text(showsIncompleteConnections ? String(localized: "待配置与修复") : String(localized: "已配置连接"))
          .font(.workbenchBody.weight(.semibold))
        Spacer(minLength: WorkbenchSpacing.control)
        if showsIncompleteConnections {
          Button("返回已配置连接") { showsIncompleteConnections = false }
            .accessibilityIdentifier("settings-ai-show-configured-connections")
        } else if !incompleteProfiles.isEmpty {
          Button("管理未完成配置（\(incompleteProfiles.count)）") {
            showsIncompleteConnections = true
          }
          .accessibilityIdentifier("settings-ai-manage-incomplete-connections")
        }
      }
      let displayedProfiles = showsIncompleteConnections ? incompleteProfiles : configuredProfiles
      if displayedProfiles.isEmpty {
        Text(
          showsIncompleteConnections
            ? String(localized: "所有连接均已完成配置。")
            : String(localized: "还没有已配置的连接。点击下方添加服务，完成配置后会显示在这里。")
        )
        .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      } else {
        AIConnectionSelectionGrid(
          profiles: displayedProfiles, selection: selectedProfileID,
          statusMessages: showsIncompleteConnections
            ? Dictionary(
              uniqueKeysWithValues: displayedProfiles.map {
                ($0.id, configurationState(for: $0).title)
              }) : [:])
      }
      if let selectedProfile, !configurationState(for: selectedProfile).isConfigured {
        Label("正在配置：\(selectedProfile.name)", systemImage: "pencil")
          .font(.workbenchBody.weight(.medium))
        Text(configurationState(for: selectedProfile).title)
          .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
      }
      Text("配置完整不代表已验证连通性；发送数据仍需相应授权。")
        .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
    }
  }

  private func confirmDeletion(_ review: AIConnectionDeletionReview) {
    pendingDeletion = nil
    guard
      review.matches(
        selectedID: selectedProfileID.wrappedValue, connection: selectedProfile,
        storageMode: credentialStorageMode.rawValue, canDelete: canDeleteSelectedProfile)
    else {
      deletionError = String(localized: "连接或使用情况已变化，请重新检查后再删除。")
      return
    }
    guard deleteProfile(review.connection.id) else {
      deletionError = String(localized: "连接未删除，请检查使用情况和凭据保存状态后重试。")
      return
    }
    deletionError = nil
  }

  private var selectionProfiles: [AIConnectionProfile] {
    presentation == .siteSelection
      ? AIConnectionEntryPresentation.siteCandidates(
        from: profiles, currentID: selectedProfileID.wrappedValue)
      : profiles
  }

  private func profilePicker(title: String, identifier: String) -> some View {
    WorkbenchScaledMenuPicker(
      title: title,
      selection: Binding(
        get: { selectedProfileID.wrappedValue.uuidString },
        set: { value in
          guard let id = UUID(uuidString: value),
            let profile = profiles.first(where: { $0.id == id }),
            presentation != .siteSelection || AIConnectionEntryPresentation.canBindToSite(profile)
          else { return }
          selectedProfileID.wrappedValue = id
        }),
      options: selectionProfiles.map {
        .init(value: $0.id.uuidString, title: AIConnectionEntryPresentation.profileTitle($0))
      },
      accessibilityIdentifier: identifier)
  }
}
