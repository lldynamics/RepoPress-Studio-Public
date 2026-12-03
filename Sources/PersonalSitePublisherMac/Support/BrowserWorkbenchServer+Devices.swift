import Foundation
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts

struct BrowserWorkbenchDevice: Identifiable, Equatable {
  let id: String
  let isOnline: Bool
  let isRemembered: Bool
  let isLocal: Bool
  let profile: BrowserWorkbenchDeviceProfile
}

private enum BrowserWorkbenchDeviceCredential {
  case session(String)
  case remembered(String)
}

extension BrowserWorkbenchDeviceProfile {
  var browserFields: [String: String] {
    ["id": shortID, "name": name ?? ""]
  }
}

extension BrowserWorkbenchServer {
  var devices: [BrowserWorkbenchDevice] {
    let saved = BrowserWorkbenchTrustedLAN.load(defaults)
    let remembered = saved?.deviceIDs ?? []
    let activeIDs = saved?.scope == deviceScope ? remembered : []
    var rows: [String: BrowserWorkbenchDevice] = [:]
    for id in remembered {
      guard let profile = saved?.deviceProfile(id: id) else { continue }
      rows[id] = BrowserWorkbenchDevice(
        id: id, isOnline: false, isRemembered: true, isLocal: false, profile: profile)
    }
    for client in authorizedSSEClients {
      let id: String
      let profile: BrowserWorkbenchDeviceProfile?
      switch deviceCredential(
        authorization: client.authorization, proof: client.proof, remembered: activeIDs)
      {
      case .remembered(let deviceID):
        id = deviceID
        profile = rows[id]?.profile
      case .session(let authorization):
        id = BrowserWorkbenchAccess.credentialID(authorization)
        profile = access?.sessionDeviceProfile(authorization: authorization)
      case nil:
        continue
      }
      guard let profile else { continue }
      rows[id] = BrowserWorkbenchDevice(
        id: id, isOnline: true, isRemembered: remembered.contains(id),
        isLocal: client.audience.origin == access?.localOrigin, profile: profile)
    }
    return rows.values.sorted { $0.id < $1.id }
  }

  private func deviceCredential(
    authorization: String?, proof: String?, remembered: Set<String>
  ) -> BrowserWorkbenchDeviceCredential? {
    if let authorization {
      if let id = rememberedSessionIDs[authorization], remembered.contains(id) {
        return .remembered(id)
      }
      return .session(authorization)
    }
    return proof.map { .remembered(BrowserWorkbenchAccess.credentialID($0)) }
  }

  func browserDeviceProfile(
    headers: [String: String], kind: BrowserWorkbenchConnectionKind, rename: String? = nil
  ) throws -> BrowserWorkbenchDeviceProfile? {
    var grants = BrowserWorkbenchTrustedLAN.load(defaults)
    if grants?.scope != deviceScope { grants = nil }
    switch deviceCredential(
      authorization: headers["authorization"],
      proof: BrowserWorkbenchTrustedLAN.proof(in: headers, via: kind),
      remembered: grants?.deviceIDs ?? [])
    {
    case .session(let authorization):
      if let rename {
        access?.renameSession(
          authorization: authorization,
          name: try BrowserWorkbenchDeviceProfile.validatedName(rename))
        onDevicesChanged?()
      }
      return access?.sessionDeviceProfile(authorization: authorization)
    case .remembered(let id):
      guard grants?.deviceIDs.contains(id) == true else { return nil }
      if let rename {
        try grants?.renameDevice(
          id: id, name: BrowserWorkbenchDeviceProfile.validatedName(rename), defaults: defaults)
        onDevicesChanged?()
      }
      return grants?.deviceProfile(id: id)
    case nil:
      return nil
    }
  }

  func rememberBrowser(
    headers: [String: String], authorization: String, kind: BrowserWorkbenchConnectionKind,
    scope: BrowserWorkbenchTrustedLAN.Scope, clientID: UUID
  ) throws -> BrowserWorkbenchHTTPResponse {
    let saved = BrowserWorkbenchTrustedLAN.load(defaults)
    var grants =
      saved.flatMap { $0.scope == scope ? $0 : nil } ?? BrowserWorkbenchTrustedLAN(scope: scope)
    let oldProof = BrowserWorkbenchTrustedLAN.proof(in: headers, via: kind)
    let formerID = rememberedSessionIDs[authorization]
    let oldID = oldProof.map(BrowserWorkbenchAccess.credentialID)
    let sessionProfile = access?.sessionDeviceProfile(authorization: authorization)
    let formerProfile = formerID.flatMap(grants.deviceProfile)
    var profile = formerProfile ?? oldID.flatMap(grants.deviceProfile) ?? sessionProfile
    if formerProfile == nil, profile?.name == nil { profile?.name = sessionProfile?.name }
    let proof: String
    var fields: [String: Any] = [:]
    var cookie: String?
    if kind == .directHTTP {
      let key = BrowserWorkbenchAccess.randomSecret()
      proof = "http:" + key
      try grants.register(
        proof, replacing: oldProof, replacingDeviceID: formerID,
        lifetime: BrowserWorkbenchTrustedLAN.directHTTPLifetime,
        profile: profile, defaults: defaults)
      fields["deviceKey"] = key
    } else {
      let key = headers["x-repopress-device"] ?? ""
      let secret = try grants.enroll(
        browserKey: key, replacing: BrowserWorkbenchTrustedLAN.token(in: headers),
        replacingDeviceID: formerID, profile: profile,
        defaults: defaults)
      proof = secret + ":" + key
      fields["ok"] = true
      cookie = BrowserWorkbenchTrustedLAN.cookie(secret, age: BrowserWorkbenchTrustedLAN.lifetime)
    }
    let id = BrowserWorkbenchAccess.credentialID(proof)
    fields["device"] = grants.deviceProfile(id: id)?.browserFields
    var reply = try BrowserWorkbenchHTTPResponse.json(fields)
    reply.cookie = cookie
    let active = rememberedSessionIDs.filter {
      access?.isAuthorized(authorization: $0.key, origin: scope.origin) == true
    }
    rememberedSessionIDs = active.mapValues { $0 == oldID || $0 == formerID ? id : $0 }
    rememberedSessionIDs[authorization] = id
    if let oldProof {
      closeBrowserConnections(excluding: clientID) { _, candidate, candidateKind in
        candidateKind == kind && candidate == oldProof
      }
    }
    onDevicesChanged?()
    return reply
  }

  func signOutBrowser(
    headers: [String: String], kind: BrowserWorkbenchConnectionKind, direct: Bool, clientID: UUID
  ) throws -> BrowserWorkbenchHTTPResponse {
    if direct, let proof = BrowserWorkbenchTrustedLAN.proof(in: headers, via: kind),
      BrowserWorkbenchTrustedLAN.load(defaults)?.scope == deviceScope
    {
      try revokeDevice(id: BrowserWorkbenchAccess.credentialID(proof), excluding: clientID)
    }
    if let authorization = headers["authorization"] {
      access?.signOut(authorization: authorization)
      rememberedSessionIDs.removeValue(forKey: authorization)
      closeBrowserConnections(excluding: clientID) { candidate, _, _ in
        candidate == authorization
      }
    }
    var reply = try BrowserWorkbenchHTTPResponse.json(["ok": true])
    if kind == .directTLS && direct {
      reply.cookie = BrowserWorkbenchTrustedLAN.cookie("", age: 0)
    }
    return reply
  }

  func revokeDevice(id: String, excluding requestID: UUID? = nil) throws {
    if var grants = BrowserWorkbenchTrustedLAN.load(defaults), grants.deviceIDs.contains(id) {
      try grants.forgetDevice(id: id, defaults: defaults)
    }
    let linked = Set(rememberedSessionIDs.compactMap { $0.value == id ? $0.key : nil })
    for authorization in linked {
      access?.signOut(authorization: authorization)
      rememberedSessionIDs.removeValue(forKey: authorization)
    }
    access?.revokeSession(id: id)
    closeBrowserConnections(excluding: requestID) { authorization, proof, _ in
      if let authorization {
        return linked.contains(authorization)
          || BrowserWorkbenchAccess.credentialID(authorization) == id
      }
      return proof.map(BrowserWorkbenchAccess.credentialID) == id
    }
    onDevicesChanged?()
  }

  func renameDevice(id: String, name: String) throws {
    let validated = try BrowserWorkbenchDeviceProfile.validatedName(name)
    if var grants = BrowserWorkbenchTrustedLAN.load(defaults), grants.deviceIDs.contains(id) {
      try grants.renameDevice(id: id, name: validated, defaults: defaults)
    }
    let linked = Set(rememberedSessionIDs.compactMap { $0.value == id ? $0.key : nil })
    for authorization in linked {
      access?.renameSession(authorization: authorization, name: validated)
    }
    access?.renameSession(id: id, name: validated)
    onDevicesChanged?()
  }
}
