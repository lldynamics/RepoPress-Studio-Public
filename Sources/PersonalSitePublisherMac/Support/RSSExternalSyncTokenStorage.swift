import Foundation
import LocalAuthentication
import PublishingKnowledgeCore
import Security

actor RSSExternalSyncTokenStorage {
  static let shared = RSSExternalSyncTokenStorage(
    copyMatching: SecItemCopyMatching, update: SecItemUpdate, add: SecItemAdd, delete: SecItemDelete
  )
  typealias Read = @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
  typealias Update = @Sendable (CFDictionary, CFDictionary) -> OSStatus
  typealias Delete = @Sendable (CFDictionary) -> OSStatus
  private let copyMatching: Read
  private let update: Update
  private let add: Read
  private let delete: Delete

  init(
    copyMatching: @escaping Read,
    update: @escaping Update,
    add: @escaping Read,
    delete: @escaping Delete
  ) {
    self.copyMatching = copyMatching
    self.update = update
    self.add = add
    self.delete = delete
  }

  private func context() -> LAContext {
    let context = LAContext()
    context.interactionNotAllowed = true
    return context
  }

  func status(for configuration: RSSExternalSyncConfiguration) -> (stored: Bool, matching: Bool) {
    (hasToken(), loadToken(for: configuration) != nil)
  }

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
      kSecUseAuthenticationContext: context(),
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
      kSecUseAuthenticationContext: context(),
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
      kSecUseAuthenticationContext: context(),
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    let updateStatus = update(
      baseQuery as CFDictionary, [kSecValueData: data] as CFDictionary)
    if updateStatus == errSecSuccess { return true }
    guard updateStatus == errSecItemNotFound else { return false }
    var addQuery = baseQuery
    addQuery[kSecValueData] = data
    return add(addQuery as CFDictionary, nil) == errSecSuccess
  }

  func deleteToken() -> Bool {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecUseAuthenticationContext: context(),
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    let status = delete(query as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }
}
