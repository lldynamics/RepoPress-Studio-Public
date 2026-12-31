import Foundation

extension AICredentialStore {
  public func initializeStorageModesAndBindEndpoints(
    for connections: [AIConnectionProfile],
    limit: Int = 64
  ) {
    let active = connections.prefix(limit).filter { !$0.config.isRetiredAccountConnection }
    initializeStorageModes(forConnectionProfileIDs: active.map(\.id))
    for connection in active {
      _ = verifyOrBindEndpoint(
        connection.config.dataSharingConsentIdentifier,
        forConnectionProfileID: connection.id
      )
    }
  }

  public func boundEndpoint(forConnectionProfileID id: UUID) -> String? {
    synchronized {
      connectionEndpointIdentifiers()[id.uuidString.lowercased()]?.nilIfEmpty
    }
  }

  public func bindEndpoint(_ identifier: String, forConnectionProfileID id: UUID) {
    synchronized {
      setBoundEndpoint(identifier, forConnectionProfileID: id)
    }
  }

  /// Binds an endpoint identifier when a connection profile has none recorded yet.
  /// If a different endpoint identifier was previously bound without going through
  /// UI credential invalidation (for example via an out-of-band snapshot change or
  /// restore), returns `false` and leaves the original binding intact so reads fail closed.
  @discardableResult
  public func verifyOrBindEndpoint(_ identifier: String, forConnectionProfileID id: UUID) -> Bool {
    synchronized {
      guard let normalized = identifier.trimmedForPublishing.nilIfEmpty else { return false }
      let key = id.uuidString.lowercased()
      var endpoints = connectionEndpointIdentifiers()
      if let existing = endpoints[key]?.trimmedForPublishing.nilIfEmpty {
        return existing == normalized
      }
      endpoints[key] = normalized
      setConnectionEndpointIdentifiers(endpoints)
      return true
    }
  }

  func endpointMatches(_ identifier: String?, forConnectionProfileID id: UUID) -> Bool {
    guard let identifier else { return true }
    guard let expected = identifier.trimmedForPublishing.nilIfEmpty else { return false }
    let map = connectionEndpointIdentifiers()
    guard let existing = map[id.uuidString.lowercased()]?.trimmedForPublishing.nilIfEmpty else {
      return false
    }
    return existing == expected
  }

  func storedCredentialEndpointMatches(
    _ storedEndpoint: String?,
    expected identifier: String?
  ) -> Bool {
    guard let identifier else { return true }
    guard let expected = identifier.trimmedForPublishing.nilIfEmpty else { return false }
    return storedEndpoint?.trimmedForPublishing.nilIfEmpty == expected
  }

  func setBoundEndpoint(_ identifier: String, forConnectionProfileID id: UUID) {
    guard let normalized = identifier.trimmedForPublishing.nilIfEmpty else { return }
    var endpoints = connectionEndpointIdentifiers()
    endpoints[id.uuidString.lowercased()] = normalized
    setConnectionEndpointIdentifiers(endpoints)
  }

  func clearBoundEndpoint(forConnectionProfileID id: UUID) {
    var endpoints = connectionEndpointIdentifiers()
    endpoints.removeValue(forKey: id.uuidString.lowercased())
    setConnectionEndpointIdentifiers(endpoints)
  }

  private func connectionEndpointIdentifiers() -> [String: String] {
    userDefaults?.dictionary(forKey: preferenceKey + ".endpoints") as? [String: String]
      ?? transientConnectionEndpoints
  }

  private func setConnectionEndpointIdentifiers(_ endpoints: [String: String]) {
    if let userDefaults {
      userDefaults.set(endpoints, forKey: preferenceKey + ".endpoints")
    } else {
      transientConnectionEndpoints = endpoints
    }
  }
}
