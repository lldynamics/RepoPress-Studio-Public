import PublishingKnowledgeCore
import Security
import SwiftUI

private enum RSSExternalSyncKeychainHelper {
  private static let service = "com.jinfang.PersonalSitePublisherMac.rss-sync"
  private static let account = "rss-external-sync-primary"

  static func hasToken() -> Bool {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
      kSecReturnAttributes: true,
      kSecMatchLimit: kSecMatchLimitOne,
    ]
    return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
  }

  static func loadToken() -> String? {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
      kSecReturnData: true,
      kSecMatchLimit: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
      let data = item as? Data
    else { return nil }
    return String(decoding: data, as: UTF8.self)
  }

  static func saveToken(_ token: String) -> Bool {
    let data = Data(token.utf8)
    let baseQuery: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    let updateStatus = SecItemUpdate(
      baseQuery as CFDictionary, [kSecValueData: data] as CFDictionary)
    if updateStatus == errSecSuccess { return true }
    var addQuery = baseQuery
    addQuery[kSecValueData] = data
    return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
  }

  static func deleteToken() -> Bool {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    let status = SecItemDelete(query as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }
}

@MainActor
struct RSSExternalSyncSettingsSection: View {
  @ObservedObject var store: RSSReaderStore
  @State private var configuration = RSSExternalSyncConfiguration.load()
  @State private var tokenInput = ""
  @State private var hasStoredToken = false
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

      HStack(spacing: WorkbenchSpacing.control) {
        SecureField(
          String(localized: "API Token"),
          text: $tokenInput,
          prompt: Text(
            hasStoredToken
              ? String(localized: "已保存在系统钥匙串中（留空保持不变）")
              : String(localized: "输入 API Token")
          )
        )
        .textFieldStyle(.roundedBorder)
        .disabled(!configuration.isEnabled)
        .accessibilityLabel(String(localized: "外部 RSS 同步 API Token"))
        .accessibilityIdentifier("rss-external-sync-token")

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
            clearToken()
          }
          .buttonStyle(.bordered)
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
        .textSelection(.enabled)
      }
    } header: {
      Text(String(localized: "外部 RSS 服务同步"))
    }
    .onAppear {
      configuration = RSSExternalSyncConfiguration.load()
      hasStoredToken = RSSExternalSyncKeychainHelper.hasToken()
    }
  }

  private func persistConfiguration() {
    configuration.save()
  }

  private func saveToken() {
    let trimmed = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    if RSSExternalSyncKeychainHelper.saveToken(trimmed) {
      tokenInput = ""
      hasStoredToken = true
      statusMessage = String(localized: "同步令牌已保存到系统钥匙串。")
      statusIsError = false
    } else {
      statusMessage = String(localized: "无法写入系统钥匙串，请检查权限后重试。")
      statusIsError = true
    }
  }

  private func clearToken() {
    if RSSExternalSyncKeychainHelper.deleteToken() {
      tokenInput = ""
      hasStoredToken = false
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
    let inline = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedToken = inline.isEmpty ? (RSSExternalSyncKeychainHelper.loadToken() ?? "") : inline

    isSyncing = true
    statusMessage = nil
    statusIsError = false
    let activeConfig = configuration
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
