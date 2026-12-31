import Foundation
import PublishingAICore

public enum AICredentialStorageMode: String, CaseIterable, Codable, Hashable, Identifiable, Sendable
{
  case localFile
  case keychain
  case session

  public var id: String { rawValue }
}

/// Stores AI credentials independently from repository and deployment tokens.
///
/// Production builds default to macOS Keychain. A previously persisted
/// `.localFile` choice remains honored, but an existing legacy file is never
/// imported automatically. Keychain, local-file, and session sources stay
/// isolated unless the user explicitly selects a source.
public final class AICredentialStore: @unchecked Sendable {
  public static let storageModePreferenceKey = "ai.credentialStorageMode"

  struct ResolvedToken: Equatable {
    enum Source: Equatable {
      case connection(AICredentialStorageMode)
      case legacySite(UUID)
    }

    let value: String
    let source: Source

    static func == (left: Self, right: Self) -> Bool {
      left.source == right.source && left.value.utf8.elementsEqual(right.value.utf8)
    }
  }

  private struct StoredCredential: Codable {
    var token: String
    var updatedAt: Date
    var endpointIdentifier: String?
  }

  private struct LocalCredentialDocument: Codable {
    static let currentVersion = 1

    var version: Int = currentVersion
    var credentials: [String: StoredCredential] = [:]
  }

  private let keychainTokenStore: KeychainTokenStore
  private let localFileURL: URL
  let userDefaults: UserDefaults?
  let preferenceKey: String
  private let defaultMode: AICredentialStorageMode
  private let fileManager: FileManager
  private let backupExclusionHandler: (URL) throws -> Void
  private let lock = NSRecursiveLock()
  private var transientMode: AICredentialStorageMode?
  private var transientConnectionModes: [String: String] = [:]
  var transientConnectionEndpoints: [String: String] = [:]
  private var sessionCredentials: [UUID: StoredCredential] = [:]
  private var transientGenerations: [String: Int] = [:]

  public convenience init(keychainTokenStore: KeychainTokenStore) {
    if keychainTokenStore.usesInMemoryBackend {
      let dirName = "PersonalSitePublisherMac-InMemoryAICredentials-\(UUID().uuidString)"
      let isolatedFileURL = FileManager.default.temporaryDirectory
        .appendingPathComponent(dirName)
        .appendingPathComponent("credentials.json", isDirectory: false)
      self.init(
        keychainTokenStore: keychainTokenStore,
        localFileURL: isolatedFileURL,
        userDefaults: nil,
        defaultMode: .keychain
      )
    } else {
      self.init(
        keychainTokenStore: keychainTokenStore,
        localFileURL: Self.defaultLocalFileURL(),
        userDefaults: .standard,
        defaultMode: .keychain
      )
    }
  }

  public convenience init(
    keychainTokenStore: KeychainTokenStore,
    localFileURL: URL,
    userDefaults: UserDefaults? = nil,
    preferenceKey: String = AICredentialStore.storageModePreferenceKey,
    defaultMode: AICredentialStorageMode = .keychain,
    fileManager: FileManager = .default
  ) {
    self.init(
      keychainTokenStore: keychainTokenStore,
      localFileURL: localFileURL,
      userDefaults: userDefaults,
      preferenceKey: preferenceKey,
      defaultMode: defaultMode,
      fileManager: fileManager,
      backupExclusionHandler: Self.applyBackupExclusion
    )
  }

  init(
    keychainTokenStore: KeychainTokenStore,
    localFileURL: URL,
    userDefaults: UserDefaults?,
    preferenceKey: String = AICredentialStore.storageModePreferenceKey,
    defaultMode: AICredentialStorageMode,
    fileManager: FileManager,
    backupExclusionHandler: @escaping (URL) throws -> Void
  ) {
    self.keychainTokenStore = keychainTokenStore
    self.localFileURL = localFileURL
    self.userDefaults = userDefaults
    self.preferenceKey = preferenceKey
    self.defaultMode = defaultMode
    self.fileManager = fileManager
    self.backupExclusionHandler = backupExclusionHandler
  }

  /// Default for newly registered connections. Existing connection choices
  /// are frozen independently and never changed by this preference.
  public var storageMode: AICredentialStorageMode {
    lock.lock()
    defer { lock.unlock() }
    return resolvedStorageMode()
  }

  /// Changes the active source without reading, copying, or deleting a secret.
  /// This keeps switching to or from Keychain an explicit, prompt-free setting
  /// operation. The user can then save or delete the key in the selected source.
  public func setStorageMode(_ mode: AICredentialStorageMode) {
    lock.lock()
    defer { lock.unlock() }
    if let userDefaults {
      userDefaults.set(mode.rawValue, forKey: preferenceKey)
    } else {
      transientMode = mode
    }
  }

  public func storageMode(forConnectionProfileID id: UUID) -> AICredentialStorageMode {
    synchronized { resolvedStorageMode(for: id) }
  }

  public func setStorageMode(_ mode: AICredentialStorageMode, forConnectionProfileID id: UUID) {
    synchronized {
      var modes = connectionStorageModes()
      modes[id.uuidString.lowercased()] = mode.rawValue
      setConnectionStorageModes(modes)
    }
  }

  /// Freeze legacy global choices before a default preference can change.
  /// This migration reads preference metadata only, never any credential.
  public func initializeStorageModes(forConnectionProfileIDs ids: [UUID]) {
    synchronized {
      for id in ids { _ = resolvedStorageMode(for: id, persistIfMissing: true) }
    }
  }

  public func removeStorageMode(forConnectionProfileID id: UUID) {
    synchronized {
      var modes = connectionStorageModes()
      modes.removeValue(forKey: id.uuidString.lowercased())
      setConnectionStorageModes(modes)
      clearBoundEndpoint(forConnectionProfileID: id)
    }
  }

  public func token(
    forConnectionProfileID id: UUID,
    legacyProfile: SiteProfile? = nil,
    endpointIdentifier: String? = nil
  ) throws -> String? {
    try resolvedToken(
      forConnectionProfileID: id,
      legacyProfile: legacyProfile,
      endpointIdentifier: endpointIdentifier
    )?.value
  }

  func resolvedToken(
    forConnectionProfileID id: UUID,
    legacyProfile: SiteProfile? = nil,
    endpointIdentifier: String? = nil
  ) throws -> ResolvedToken? {
    try synchronized {
      let mode = resolvedStorageMode(for: id)
      // A generation or endpoint mismatch blocks stale Keychain, file, and session credentials.
      guard selectedModeHasCurrentGeneration(for: id),
        endpointMatches(endpointIdentifier, forConnectionProfileID: id)
      else { return nil }
      let token: String?
      switch mode {
      case .localFile:
        guard let credential = try localDocument().credentials[id.uuidString],
          storedCredentialEndpointMatches(
            credential.endpointIdentifier, expected: endpointIdentifier)
        else { return nil }
        token = credential.token.nilIfEmpty
      case .keychain:
        token = try keychainTokenStore.aiToken(forConnectionProfileID: id)?.nilIfEmpty
        if token == nil, var legacyProfile {
          // Read only the origin-bound item after checking the shared account.
          legacyProfile.aiConnectionProfileID = nil
          if let legacy = try keychainTokenStore.aiToken(for: legacyProfile)?.nilIfEmpty {
            return ResolvedToken(value: legacy, source: .legacySite(legacyProfile.id))
          }
        }
      case .session:
        guard let credential = sessionCredentials[id],
          storedCredentialEndpointMatches(
            credential.endpointIdentifier, expected: endpointIdentifier)
        else { return nil }
        token = credential.token.nilIfEmpty
      }
      return token.map { ResolvedToken(value: $0, source: .connection(mode)) }
    }
  }

  public func availability(
    forConnectionProfileID id: UUID,
    legacyProfile: SiteProfile? = nil,
    endpointIdentifier: String? = nil
  ) throws -> KeychainTokenAvailability {
    try synchronized {
      switch resolvedStorageMode(for: id) {
      case .localFile:
        guard selectedModeHasCurrentGeneration(for: id),
          endpointMatches(endpointIdentifier, forConnectionProfileID: id)
        else {
          return KeychainTokenAvailability(hasToken: false)
        }
        guard let credential = try localDocument().credentials[id.uuidString],
          storedCredentialEndpointMatches(
            credential.endpointIdentifier, expected: endpointIdentifier),
          credential.token.nilIfEmpty != nil
        else {
          return KeychainTokenAvailability(hasToken: false)
        }
        return KeychainTokenAvailability(hasToken: true, updatedAt: credential.updatedAt)
      case .keychain:
        // Match token() and fail closed before consulting any legacy source.
        guard selectedModeHasCurrentGeneration(for: id),
          endpointMatches(endpointIdentifier, forConnectionProfileID: id)
        else {
          return KeychainTokenAvailability(hasToken: false)
        }
        let shared = try keychainTokenStore.aiTokenAvailability(
          forConnectionProfileID: id
        )
        if shared.hasToken || shared.accessFailureMessage != nil {
          return shared
        }
        guard var legacyProfile else {
          return KeychainTokenAvailability(hasToken: false)
        }
        legacyProfile.aiConnectionProfileID = nil
        return try keychainTokenStore.aiTokenAvailability(for: legacyProfile)
      case .session:
        guard selectedModeHasCurrentGeneration(for: id),
          endpointMatches(endpointIdentifier, forConnectionProfileID: id)
        else {
          return KeychainTokenAvailability(hasToken: false)
        }
        guard let credential = sessionCredentials[id],
          storedCredentialEndpointMatches(
            credential.endpointIdentifier, expected: endpointIdentifier),
          credential.token.nilIfEmpty != nil
        else {
          return KeychainTokenAvailability(hasToken: false)
        }
        return KeychainTokenAvailability(hasToken: true, updatedAt: credential.updatedAt)
      }
    }
  }

  @discardableResult
  public func saveToken(
    _ token: String,
    forConnectionProfileID id: UUID,
    legacyProfile: SiteProfile? = nil,
    endpointIdentifier: String? = nil
  ) throws -> KeychainTokenMutationReport {
    try synchronized {
      var report = KeychainTokenMutationReport()
      let normalizedToken = token.trimmedForPublishing
      guard !normalizedToken.isEmpty else {
        throw AICredentialStoreError.emptyToken
      }
      let resolvedEndpoint =
        endpointIdentifier?.trimmedForPublishing.nilIfEmpty
        ?? legacyProfile?.aiProviderConfig.dataSharingConsentIdentifier.nilIfEmpty
      let credential = StoredCredential(
        token: normalizedToken,
        updatedAt: Date(),
        endpointIdentifier: resolvedEndpoint
      )
      switch resolvedStorageMode(for: id, persistIfMissing: true) {
      case .localFile:
        var document = try localDocument()
        document.credentials[id.uuidString] = credential
        try writeLocalDocument(document)
      case .keychain:
        try keychainTokenStore.saveAIToken(
          normalizedToken,
          forConnectionProfileID: id
        )
        if let legacyProfile {
          do {
            try keychainTokenStore.deleteLegacyAIToken(for: legacyProfile)
          } catch {
            report.cleanupIssues.append(
              .init(credential: "legacy AI", message: error.localizedDescription))
          }
        }
      case .session:
        sessionCredentials[id] = credential
      }
      if let resolvedEndpoint {
        setBoundEndpoint(resolvedEndpoint, forConnectionProfileID: id)
      }
      markSelectedModeCurrent(for: id)
      return report
    }
  }

  public func deleteToken(
    forConnectionProfileID id: UUID,
    legacyProfiles: [SiteProfile] = []
  ) throws {
    try synchronized {
      switch resolvedStorageMode(for: id) {
      case .localFile:
        guard fileManager.fileExists(atPath: localFileURL.path) else { return }
        var document = try localDocument()
        document.credentials.removeValue(forKey: id.uuidString)
        try writeLocalDocument(document)
      case .keychain:
        // Clear origin-bound legacy items first. If Keychain rejects that
        // cleanup, leave the shared credential untouched so callers can abort
        // an endpoint edit without losing the key for the existing endpoint.
        for profile in legacyProfiles {
          try keychainTokenStore.deleteLegacyAIToken(for: profile)
        }
        try keychainTokenStore.deleteAIToken(forConnectionProfileID: id)
      case .session:
        sessionCredentials.removeValue(forKey: id)
      }
    }
  }

  /// Legacy Keychain cleanup is deliberately disabled outside Keychain mode.
  public func deleteLegacyTokenIfKeychainIsSelected(
    for profile: SiteProfile, connectionProfileID id: UUID
  ) throws {
    try synchronized {
      guard resolvedStorageMode(for: id) == .keychain else { return }
      try keychainTokenStore.deleteLegacyAIToken(for: profile)
    }
  }

  /// Invalidates every storage mode without reading or mutating inactive
  /// sources. This prevents an API key saved for an old endpoint from becoming
  /// active again after the user changes the endpoint and later switches modes.
  public func invalidateTokenAcrossStorageModes(
    forConnectionProfileID id: UUID,
    legacyProfiles: [SiteProfile] = []
  ) throws {
    try synchronized {
      if resolvedStorageMode(for: id) == .keychain {
        // Credentialless local HTTP endpoints cannot have
        // HTTPS-origin-bound legacy items. Only their invalid-origin error is
        // treated as absence; shared credential deletion must still succeed.
        for profile in legacyProfiles {
          do {
            try keychainTokenStore.deleteLegacyAIToken(for: profile)
          } catch {
            guard
              let keychainError = error as? KeychainTokenStoreError,
              case .invalidCredentialOrigin = keychainError,
              Self.hasNoLegacyCredentialOrigin(profile)
            else {
              throw error
            }
          }
        }
        try keychainTokenStore.deleteAIToken(forConnectionProfileID: id)
      } else {
        try deleteToken(
          forConnectionProfileID: id,
          legacyProfiles: legacyProfiles
        )
      }
      setCredentialGeneration(credentialGeneration(for: id) + 1, for: id)
      clearBoundEndpoint(forConnectionProfileID: id)
    }
  }

  private static func hasNoLegacyCredentialOrigin(_ profile: SiteProfile) -> Bool {
    let config = profile.aiProviderConfig
    return !config.requiresAPIKey && config.isLocalEndpoint
      && URL(string: config.normalizedBaseURL)?.scheme?.lowercased() == "http"
      && AIConnectionEndpointValidation.validate(config: config).isUsable
  }

  func synchronized<T>(_ operation: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try operation()
  }

  private func resolvedStorageMode() -> AICredentialStorageMode {
    if let userDefaults,
      let rawValue = userDefaults.string(forKey: preferenceKey),
      let mode = AICredentialStorageMode(rawValue: rawValue)
    {
      return mode
    }
    return transientMode ?? defaultMode
  }

  private func resolvedStorageMode(
    for id: UUID,
    persistIfMissing: Bool = false
  ) -> AICredentialStorageMode {
    let key = id.uuidString.lowercased()
    var modes = connectionStorageModes()
    if let rawValue = modes[key], let mode = AICredentialStorageMode(rawValue: rawValue) {
      return mode
    }
    let mode = resolvedStorageMode()
    if persistIfMissing {
      modes[key] = mode.rawValue
      setConnectionStorageModes(modes)
    }
    return mode
  }

  private func connectionStorageModes() -> [String: String] {
    userDefaults?.dictionary(forKey: preferenceKey + ".connections") as? [String: String]
      ?? transientConnectionModes
  }

  private func setConnectionStorageModes(_ modes: [String: String]) {
    if let userDefaults {
      userDefaults.set(modes, forKey: preferenceKey + ".connections")
    } else {
      transientConnectionModes = modes
    }
  }

  private func selectedModeHasCurrentGeneration(for id: UUID) -> Bool {
    modeGeneration(for: resolvedStorageMode(for: id), connectionProfileID: id)
      == credentialGeneration(for: id)
  }

  private func markSelectedModeCurrent(for id: UUID) {
    setModeGeneration(
      credentialGeneration(for: id),
      for: resolvedStorageMode(for: id),
      connectionProfileID: id
    )
  }

  private func credentialGeneration(for id: UUID) -> Int {
    storedInteger(forKey: generationKey(for: id))
  }

  private func setCredentialGeneration(_ generation: Int, for id: UUID) {
    setStoredInteger(generation, forKey: generationKey(for: id))
  }

  private func modeGeneration(
    for mode: AICredentialStorageMode,
    connectionProfileID id: UUID
  ) -> Int {
    storedInteger(forKey: modeGenerationKey(for: mode, connectionProfileID: id))
  }

  private func setModeGeneration(
    _ generation: Int,
    for mode: AICredentialStorageMode,
    connectionProfileID id: UUID
  ) {
    setStoredInteger(
      generation,
      forKey: modeGenerationKey(for: mode, connectionProfileID: id)
    )
  }

  private func storedInteger(forKey key: String) -> Int {
    if let userDefaults {
      return userDefaults.integer(forKey: key)
    }
    return transientGenerations[key] ?? 0
  }

  private func setStoredInteger(_ value: Int, forKey key: String) {
    if let userDefaults {
      userDefaults.set(value, forKey: key)
    } else {
      transientGenerations[key] = value
    }
  }

  private func generationKey(for id: UUID) -> String {
    "ai.credentialGeneration.\(id.uuidString.lowercased())"
  }

  private func modeGenerationKey(
    for mode: AICredentialStorageMode,
    connectionProfileID id: UUID
  ) -> String {
    "ai.credentialGeneration.\(mode.rawValue).\(id.uuidString.lowercased())"
  }

  private func localDocument() throws -> LocalCredentialDocument {
    do {
      guard
        let data = try Self.readRestrictedLocalFile(
          at: localFileURL,
          fileManager: fileManager,
          excludeFromBackup: excludeFromBackup
        )
      else {
        return LocalCredentialDocument()
      }
      let document = try JSONDecoder().decode(LocalCredentialDocument.self, from: data)
      guard document.version == LocalCredentialDocument.currentVersion else {
        throw AICredentialStoreError.unsupportedLocalFileVersion(document.version)
      }
      return document
    } catch let error as AICredentialStoreError {
      throw error
    } catch {
      // Do not retain Foundation's underlying description: malformed input or
      // a file-system error must never echo credential-bearing data.
      throw AICredentialStoreError.unreadableLocalFile("读取失败")
    }
  }

  private func writeLocalDocument(_ document: LocalCredentialDocument) throws {
    do {
      let directoryURL = localFileURL.deletingLastPathComponent()
      try fileManager.createDirectory(
        at: directoryURL,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: NSNumber(value: 0o700)]
      )
      try fileManager.setAttributes(
        [.posixPermissions: NSNumber(value: 0o700)],
        ofItemAtPath: directoryURL.path
      )
      try excludeFromBackup(directoryURL)

      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      let data = try encoder.encode(document)
      try Self.writeRestrictedAtomicFile(data, to: localFileURL) { temporaryURL in
        try excludeFromBackup(temporaryURL)
      }
      try excludeFromBackup(localFileURL)
    } catch let error as AICredentialStoreError {
      throw error
    } catch {
      // Keep the public error useful without exposing paths or secret values
      // that an underlying Foundation error might contain.
      throw AICredentialStoreError.unwritableLocalFile("写入失败")
    }
  }

  private func excludeFromBackup(_ url: URL) throws {
    try backupExclusionHandler(url)
  }

  private static func applyBackupExclusion(_ url: URL) throws {
    var resourceValues = URLResourceValues()
    resourceValues.isExcludedFromBackup = true
    var mutableURL = url
    try mutableURL.setResourceValues(resourceValues)
  }

  private static func defaultLocalFileURL() -> URL {
    let supportURL =
      FileManager.default.urls(
        for: .applicationSupportDirectory,
        in: .userDomainMask
      ).first
      ?? FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support", isDirectory: true)
    return
      supportURL
      .appendingPathComponent("PersonalSitePublisherMac", isDirectory: true)
      .appendingPathComponent("AI", isDirectory: true)
      .appendingPathComponent("credentials.json", isDirectory: false)
  }
}
