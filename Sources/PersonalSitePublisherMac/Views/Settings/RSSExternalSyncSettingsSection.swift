import Foundation
import PublishingKnowledgeCore
import Security
import SwiftUI

struct RSSExternalSyncTokenStorage {
  var copyMatching: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus =
    SecItemCopyMatching
  var update: (CFDictionary, CFDictionary) -> OSStatus = SecItemUpdate
  var add: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = SecItemAdd
  var delete: (CFDictionary) -> OSStatus = SecItemDelete

  private let service = "com.jinfang.PersonalSitePublisherMac.rss-sync"
  private let account = "rss-external-sync-primary"
  private let bindingMarker = "RepoPress RSS credential v1\n"

  private struct Binding: Codable {
    let protocolKind: RSSExternalSyncProtocol
    let endpoint: URL
    let token: String
  }

  private func endpoint(for configuration: RSSExternalSyncConfiguration) -> URL? {
    RSSExternalSyncService.validatedBaseURL(
      from: configuration.serverURLString,
      allowsLoopbackHTTP: configuration.allowsLoopbackHTTP
    )
  }

  func hasToken() -> Bool {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
      kSecReturnAttributes: true,
      kSecMatchLimit: kSecMatchLimitOne,
    ]
    return copyMatching(query as CFDictionary, nil) == errSecSuccess
  }

  func loadToken(for configuration: RSSExternalSyncConfiguration) -> String? {
    guard let endpoint = endpoint(for: configuration) else { return nil }
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
      kSecReturnData: true,
      kSecMatchLimit: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    guard copyMatching(query as CFDictionary, &item) == errSecSuccess,
      let data = item as? Data
    else { return nil }
    guard data.starts(with: bindingMarker.utf8),
      let binding = try? JSONDecoder().decode(
        Binding.self, from: Data(data.dropFirst(bindingMarker.utf8.count))
      ),
      binding.protocolKind == configuration.protocolKind,
      binding.endpoint == endpoint
    else { return nil }
    return binding.token
  }

  func saveToken(_ token: String, for configuration: RSSExternalSyncConfiguration) -> Bool {
    guard let endpoint = endpoint(for: configuration),
      let binding = try? JSONEncoder().encode(
        Binding(protocolKind: configuration.protocolKind, endpoint: endpoint, token: token)
      )
    else { return false }
    let data = Data(bindingMarker.utf8) + binding
    let baseQuery: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    let updateStatus = update(
      baseQuery as CFDictionary, [kSecValueData: data] as CFDictionary)
    if updateStatus == errSecSuccess { return true }
    var addQuery = baseQuery
    addQuery[kSecValueData] = data
    return add(addQuery as CFDictionary, nil) == errSecSuccess
  }

  func deleteToken() -> Bool {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    let status = delete(query as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }
}

@MainActor
struct RSSExternalSyncSettingsSection: View {
  @ObservedObject var store: RSSReaderStore
  private let defaults: UserDefaults
  private let tokens: RSSExternalSyncTokenStorage
  @State private var configuration: RSSExternalSyncConfiguration

  init(
    store: RSSReaderStore, defaults: UserDefaults = .standard,
    tokens: RSSExternalSyncTokenStorage = RSSExternalSyncTokenStorage()
  ) {
    self.store = store
    self.defaults = defaults
    self.tokens = tokens
    _configuration = State(initialValue: RSSExternalSyncConfiguration.load(defaults: defaults))
  }

  @State private var tokenInput = ""
  @State private var hasStoredToken = false
  @State private var hasMatchingToken = false
  @State private var revealsToken = false
  @State private var showsClearTokenConfirmation = false
  @State private var isSyncing = false
  @State private var statusMessage: String?
  @State private var statusIsError = false

  var body: some View {
    Section {
      Toggle(String(localized: "启用外部 RSS 同步（Miniflux / FreshRSS）"), isOn: $configuration.isEnabled)
        .toggleStyle(.switch)
        .onChange(of: configuration.isEnabled) { _, _ in persistConfiguration() }
        .accessibilityIdentifier("rss-external-sync-enabled")

      Picker(String(localized: "同步协议"), selection: $configuration.protocolKind) {
        ForEach(RSSExternalSyncProtocol.allCases) { kind in
          Text(verbatim: kind.localizedTitle).tag(kind)
        }
      }
      .onChange(of: configuration.protocolKind) { _, _ in persistConfiguration() }
      .disabled(!configuration.isEnabled)
      .accessibilityIdentifier("rss-external-sync-protocol")

      TextField(
        String(localized: "服务地址"),
        text: $configuration.serverURLString,
        prompt: Text(verbatim: "https://rss.example.com")
      )
      .textFieldStyle(.roundedBorder)
      .disabled(!configuration.isEnabled)
      .onChange(of: configuration.serverURLString) { _, _ in persistConfiguration() }
      .accessibilityLabel(String(localized: "外部 RSS 同步服务地址"))
      .accessibilityIdentifier("rss-external-sync-url")

      Toggle(String(localized: "允许本机 loopback HTTP 调试"), isOn: $configuration.allowsLoopbackHTTP)
        .toggleStyle(.switch)
        .disabled(!configuration.isEnabled)
        .onChange(of: configuration.allowsLoopbackHTTP) { _, _ in persistConfiguration() }

      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        HStack(spacing: WorkbenchSpacing.control) {
          let tokenPrompt = Text(
            hasMatchingToken
              ? String(localized: "已保存在系统钥匙串中（留空保持不变）")
              : String(localized: "输入同步令牌")
          )
          if revealsToken {
            TextField(String(localized: "同步令牌"), text: $tokenInput, prompt: tokenPrompt)
              .textFieldStyle(.roundedBorder)
              .disabled(!configuration.isEnabled)
              .onSubmit(saveToken)
              .accessibilityLabel(String(localized: "外部 RSS 同步 API Token"))
              .accessibilityIdentifier("rss-external-sync-token")
          } else {
            SecureField(String(localized: "同步令牌"), text: $tokenInput, prompt: tokenPrompt)
              .textFieldStyle(.roundedBorder)
              .disabled(!configuration.isEnabled)
              .onSubmit(saveToken)
              .accessibilityLabel(String(localized: "外部 RSS 同步 API Token"))
              .accessibilityIdentifier("rss-external-sync-token")
          }

          Button {
            revealsToken.toggle()
          } label: {
            Image(systemName: revealsToken ? "eye.slash" : "eye")
              .frame(minWidth: 24, minHeight: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle())
          .disabled(!configuration.isEnabled)
          .help(revealsToken ? String(localized: "隐藏令牌输入") : String(localized: "显示令牌输入"))
          .accessibilityLabel(
            revealsToken ? String(localized: "隐藏令牌输入") : String(localized: "显示令牌输入")
          )

          Button(String(localized: "保存令牌")) {
            saveToken()
          }
          .buttonStyle(.bordered)
          .disabled(
            !configuration.isEnabled
              || tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          )

          if hasStoredToken {
            Button(String(localized: "清除"), role: .destructive) {
              showsClearTokenConfirmation = true
            }
            .buttonStyle(.bordered)
          }
        }

        if !tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          Text(String(localized: "待保存修改"))
            .font(.workbenchMetadata.weight(.medium))
            .foregroundStyle(WorkbenchTheme.warning)
        }
      }

      HStack(spacing: WorkbenchSpacing.control) {
        Button {
          syncNow()
        } label: {
          Label(
            isSyncing
              ? String(localized: "正在同步外部服务…")
              : String(localized: "立即拉取订阅与已读状态"),
            systemImage: isSyncing ? "arrow.triangle.2.circlepath" : "arrow.clockwise.icloud"
          )
        }
        .workbenchProminentActionStyle()
        .disabled(!configuration.isEnabled || isSyncing)
        .accessibilityIdentifier("rss-external-sync-now")
      }

      Text(
        String(
          localized:
            "可选同步：令牌仅保存在本机钥匙串，不写入工作区配置或备份。拉取会合并远程订阅，并按文章链接同步已读与星标状态。"
        )
      )
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
      .fixedSize(horizontal: false, vertical: true)

      if let statusMessage {
        AccessibleStatusMessage(
          message: statusMessage,
          severity: statusIsError ? .error : .success,
          announcesNonUrgentStatus: true
        )
        .accessibilityLabel(Text(verbatim: statusMessage))
        .textSelection(.enabled)
      }
    } header: {
      Text(String(localized: "外部 RSS 服务同步"))
    }
    .onAppear {
      configuration = RSSExternalSyncConfiguration.load(defaults: defaults)
      refreshTokenStatus()
    }
    .confirmationDialog(
      String(localized: "清除外部 RSS 同步令牌？"),
      isPresented: $showsClearTokenConfirmation,
      titleVisibility: .visible
    ) {
      Button(String(localized: "清除令牌"), role: .destructive) {
        clearToken()
      }
      Button(String(localized: "取消"), role: .cancel) {}
    } message: {
      Text(String(localized: "清除后需要重新填写令牌才能从外部服务拉取订阅与状态。"))
    }
  }

  private func persistConfiguration() {
    configuration.save(defaults: defaults)
    refreshTokenStatus()
  }

  private func refreshTokenStatus() {
    hasStoredToken = tokens.hasToken()
    hasMatchingToken = tokens.loadToken(for: configuration) != nil
  }

  private func saveToken() {
    let trimmed = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    guard
      RSSExternalSyncService.validatedBaseURL(
        from: configuration.serverURLString, allowsLoopbackHTTP: configuration.allowsLoopbackHTTP
      ) != nil
    else {
      statusMessage = RSSExternalSyncError.invalidServerURL.localizedDescription
      statusIsError = true
      return
    }
    if tokens.saveToken(trimmed, for: configuration) {
      tokenInput = ""
      refreshTokenStatus()
      statusMessage = String(localized: "同步令牌已保存到系统钥匙串。")
      statusIsError = false
    } else {
      statusMessage = String(localized: "无法写入系统钥匙串，请检查权限后重试。")
      statusIsError = true
    }
  }

  private func clearToken() {
    if tokens.deleteToken() {
      tokenInput = ""
      hasStoredToken = false
      hasMatchingToken = false
      statusMessage = String(localized: "已清除外部 RSS 同步令牌。")
      statusIsError = false
    } else {
      statusMessage = String(localized: "无法清除系统钥匙串中的同步令牌。")
      statusIsError = true
    }
  }

  private func syncNow() {
    guard !isSyncing else { return }
    persistConfiguration()
    let activeConfig = configuration
    let inline = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
    if !inline.isEmpty, tokens.saveToken(inline, for: activeConfig) {
      tokenInput = ""
      refreshTokenStatus()
    }
    let resolvedToken =
      inline.isEmpty ? (tokens.loadToken(for: activeConfig) ?? "") : inline

    isSyncing = true
    statusMessage = nil
    statusIsError = false
    Task {
      do {
        let service = RSSExternalSyncService()
        let result = try await service.pull(configuration: activeConfig, token: resolvedToken)
        let summary = RSSExternalSyncService.applyPullResult(result, to: store)
        isSyncing = false
        statusMessage = String(
          format: String(localized: "同步完成：新增 %lld 个订阅，更新 %lld 篇已读状态、%lld 篇星标状态。"),
          Int64(summary.addedFeedsCount),
          Int64(summary.updatedReadCount),
          Int64(summary.updatedStarredCount)
        )
        statusIsError = false
      } catch {
        isSyncing = false
        statusMessage = error.localizedDescription
        statusIsError = true
      }
    }
  }
}
