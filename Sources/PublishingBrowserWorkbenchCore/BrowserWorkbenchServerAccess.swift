import CryptoKit
import Foundation
import PublishingDomainContracts

public enum BrowserWorkbenchConnectionKind: Hashable, Sendable {
  case local
  case reverseProxy
  case directHTTP
  case directTLS
}

/// Pairing codes and bearer sessions belong to exactly one browser origin and one app launch.
public struct BrowserWorkbenchAccess {
  public struct PairingLink: Equatable, Sendable {
    public let url: URL
    public let expiresAt: ContinuousClock.Instant
  }

  public static let defaultPairingLifetime: Duration = .seconds(120)

  private struct Grant {
    let origin: String
    let expiresAt: ContinuousClock.Instant
    var deviceName: String? = nil
  }

  private static let maxFailedPairAttempts = 20
  private static let maxGlobalFailures = 200
  private static let failedPairWindow: Duration = .seconds(60)

  private var codes: [String: Grant] = [:]
  private var sessions: [String: Grant] = [:]
  private var failedPairAttempts: [(time: ContinuousClock.Instant, peer: String)] = []
  private let now: () -> ContinuousClock.Instant
  private let pairingLifetime: Duration
  public let localOrigin: String
  public let remoteOrigin: String?

  public init(
    port: UInt16, remoteOrigin: URL?, directHTTP: Bool = false,
    pairingLifetime: Duration = Self.defaultPairingLifetime,
    now: @escaping () -> ContinuousClock.Instant = { .now }
  )
    throws
  {
    localOrigin = "http://127.0.0.1:\(port)"
    self.remoteOrigin = try remoteOrigin.map {
      try Self.canonicalRemoteOrigin($0, directHTTP: directHTTP)
    }
    self.now = now
    self.pairingLifetime = pairingLifetime
  }

  public static func canonicalRemoteOrigin(_ url: URL, directHTTP: Bool = false) throws -> String {
    let scheme = directHTTP ? "http" : "https"
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.scheme?.lowercased() == scheme, let host = parts.host, !host.isEmpty,
      host.utf8.allSatisfy({ $0 < 128 && $0 > 32 }),
      !host.contains("*"), parts.user == nil, parts.password == nil,
      parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
      parts.query == nil, parts.fragment == nil,
      parts.port.map({ (1...65535).contains($0) }) ?? true,
      !directHTTP || (1024...65535).contains(parts.port ?? 0)
    else {
      throw BrowserWorkbenchFailure(
        status: 400, message: directHTTP ? "请输入带端口的局域网 HTTP 地址。" : "请输入只包含主机和可选端口的 HTTPS 地址。")
    }
    parts.host = host.lowercased()
    parts.scheme = scheme
    parts.path = ""
    if !directHTTP && parts.port == 443 { parts.port = nil }
    guard let origin = parts.string else {
      throw BrowserWorkbenchFailure(status: 400, message: "远程访问地址无效。")
    }
    return origin
  }

  private func host(of origin: String) -> String {
    String(origin.dropFirst(origin.hasPrefix("https://") ? 8 : 7))
  }

  public func checkHost(
    _ headers: [String: String], via kind: BrowserWorkbenchConnectionKind = .reverseProxy
  ) throws {
    guard let incoming = headers["host"]?.lowercased() else {
      throw BrowserWorkbenchFailure(status: 403, message: "访问地址未获允许。")
    }
    let isLocal = incoming == host(of: localOrigin)
    let isRemote = remoteOrigin.map { incoming == host(of: $0) } == true
    let allowed =
      switch kind {
      case .local: isLocal
      case .directTLS, .directHTTP: isRemote
      case .reverseProxy: isLocal || isRemote
      }
    guard allowed else { throw BrowserWorkbenchFailure(status: 403, message: "访问地址未获允许。") }
  }

  public func checkOrigin(
    _ headers: [String: String], via kind: BrowserWorkbenchConnectionKind = .reverseProxy
  ) throws -> String {
    try checkHost(headers, via: kind)
    guard let origin = headers["origin"] else {
      throw BrowserWorkbenchFailure(status: 403, message: "请求来源未获允许。")
    }
    let isLocal = origin == localOrigin && headers["host"]?.lowercased() == host(of: localOrigin)
    let isRemote = origin == remoteOrigin
    let allowed =
      switch kind {
      case .local: isLocal
      case .directTLS, .directHTTP: isRemote
      case .reverseProxy: isLocal || isRemote
      }
    guard allowed else { throw BrowserWorkbenchFailure(status: 403, message: "请求来源未获允许。") }
    return origin
  }

  public mutating func pairingURL(remote: Bool) throws -> URL {
    try makePairingLink(remote: remote).url
  }

  public mutating func makePairingLink(remote: Bool) throws -> PairingLink {
    guard let origin = remote ? remoteOrigin : localOrigin,
      var url = URLComponents(string: origin)
    else { throw BrowserWorkbenchFailure(status: 400, message: "请先配置远程访问地址。") }
    prune()
    guard codes.count < 24 else {
      throw BrowserWorkbenchFailure(status: 429, message: "待使用的配对链接过多，请稍后再试。")
    }
    let code = Self.randomSecret()
    url.path = "/"
    url.fragment = "code=\(code)"
    guard let result = url.url else {
      throw BrowserWorkbenchFailure(status: 500, message: "无法建立配对链接。")
    }
    let expiresAt = now().advanced(by: pairingLifetime)
    codes[code] = Grant(origin: origin, expiresAt: expiresAt)
    return PairingLink(url: result, expiresAt: expiresAt)
  }

  public mutating func pair(
    code: String, origin: String, deviceName: String? = nil, peer: String = "unknown"
  ) throws
    -> String
  {
    prune()
    guard failedPairAttempts.count < Self.maxGlobalFailures,
      failedPairAttempts.lazy.filter({ $0.peer == peer }).count < Self.maxFailedPairAttempts
    else {
      throw BrowserWorkbenchFailure(status: 429, message: "配对失败次数过多，请稍后再试。")
    }
    guard code.utf8.count == 64, let grant = codes[code], grant.origin == origin else {
      failedPairAttempts.append((now(), peer))
      throw BrowserWorkbenchFailure(status: 401, message: "配对链接无效或已过期，请从 Mac 重新打开。")
    }
    guard sessions.count < 32 else {
      throw BrowserWorkbenchFailure(status: 429, message: "已连接的浏览器过多，请在 Mac 上撤销会话。")
    }
    codes.removeValue(forKey: code)
    let token = Self.randomSecret()
    sessions[token] = Grant(
      origin: origin, expiresAt: now().advanced(by: .seconds(8 * 3600)), deviceName: deviceName)
    return token
  }

  public mutating func authenticate(_ headers: [String: String], origin: String) throws {
    prune()
    guard let value = headers["authorization"], isAuthorized(authorization: value, origin: origin)
    else { throw BrowserWorkbenchFailure(status: 401, message: "浏览器会话已失效，请从 Mac 重新配对。") }
  }

  public func isAuthorized(authorization: String, origin: String) -> Bool {
    let instant = now()
    guard authorization.hasPrefix("Bearer "), authorization.utf8.count == 7 + 64,
      let grant = sessions[String(authorization.dropFirst(7))],
      grant.origin == origin,
      grant.expiresAt > instant
    else { return false }
    return true
  }

  public mutating func signOut(authorization: String) {
    sessions.removeValue(forKey: String(authorization.dropFirst("Bearer ".count)))
  }

  public static func credentialID(_ credential: String) -> String {
    SHA256.hash(data: Data(credential.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  public func sessionDeviceProfile(authorization: String) -> BrowserWorkbenchDeviceProfile? {
    guard let entry = sessions[String(authorization.dropFirst("Bearer ".count))],
      entry.expiresAt > now()
    else { return nil }
    return BrowserWorkbenchDeviceProfile(
      credentialID: Self.credentialID(authorization), name: entry.deviceName)
  }

  public mutating func renameSession(authorization: String, name: String?) {
    sessions[String(authorization.dropFirst("Bearer ".count))]?.deviceName = name
  }

  public mutating func renameSession(id: String, name: String?) {
    for token in sessions.keys where Self.credentialID("Bearer " + token) == id {
      sessions[token]?.deviceName = name
    }
  }

  public mutating func revokeSession(id: String) {
    sessions = sessions.filter { Self.credentialID("Bearer " + $0.key) != id }
  }

  public mutating func revokeAll() {
    codes.removeAll()
    sessions.removeAll()
  }

  private mutating func prune() {
    let instant = now()
    codes = codes.filter { $0.value.expiresAt > instant }
    sessions = sessions.filter { $0.value.expiresAt > instant }
    failedPairAttempts.removeAll { $0.time.duration(to: instant) >= Self.failedPairWindow }
  }

  public static func randomSecret() -> String {
    var generator = SystemRandomNumberGenerator()
    let digits = Array("0123456789abcdef".utf8)
    var bytes = [UInt8]()
    bytes.reserveCapacity(64)
    for _ in 0..<32 {
      let byte = UInt8.random(in: .min ... .max, using: &generator)
      bytes.append(digits[Int(byte >> 4)])
      bytes.append(digits[Int(byte & 15)])
    }
    return String(decoding: bytes, as: UTF8.self)
  }
}

/// Only hashes of device secrets are retained on the Mac.
public struct BrowserWorkbenchTrustedLAN: Codable, Sendable {
  public struct Scope: Codable, Equatable, Sendable {
    public let workspace: String
    public let site: UUID
    public let origin: String
    public let identity: String?

    public init(workspace: String, site: UUID, origin: String, identity: String?) {
      self.workspace = workspace
      self.site = site
      self.origin = origin
      self.identity = identity
    }

    public func updatingSite(_ site: UUID) -> Self {
      Self(workspace: workspace, site: site, origin: origin, identity: identity)
    }
  }

  public enum Capability: String, Codable, CaseIterable, Sendable {
    case building
    case updatingSite
  }

  public static let key = "BrowserWorkbenchTrustedLAN.v1"
  public static let autoApproveBuildKey = "BrowserWorkbenchTrustedLANAutoApproveBuild"
  public static let autoApproveSiteSwitchKey = "BrowserWorkbenchTrustedLANAutoApproveSiteSwitch"
  public static let lifetime = 365 * 24 * 3600
  public static let directHTTPLifetime = 14 * 24 * 3600
  public static let cookieName = "__Host-RepoPressDevice"
  public private(set) var scope: Scope
  private var devices: [String: Date] = [:]
  private var profiles: [String: BrowserWorkbenchDeviceProfile]?

  public init(scope: Scope) { self.scope = scope }

  public static func autoApprovalKey(for capability: Capability) -> String {
    switch capability {
    case .building: return autoApproveBuildKey
    case .updatingSite: return autoApproveSiteSwitchKey
    }
  }

  public static func isAutoApproved(_ capability: Capability, defaults: UserDefaults = .standard)
    -> Bool
  {
    defaults.bool(forKey: autoApprovalKey(for: capability))
  }

  public static func setAutoApproved(
    _ capability: Capability, _ enabled: Bool, defaults: UserDefaults = .standard
  ) {
    defaults.set(enabled, forKey: autoApprovalKey(for: capability))
  }

  public mutating func updateSite(_ site: UUID, defaults: UserDefaults) throws {
    scope = scope.updatingSite(site)
    try persist(defaults)
  }

  public static func load(_ defaults: UserDefaults) -> Self? {
    guard let data = defaults.data(forKey: key) else { return nil }
    do { return try JSONDecoder().decode(Self.self, from: data) } catch { return nil }
  }

  public var hasDevices: Bool { devices.values.contains { $0 > Date() } }

  public var deviceIDs: Set<String> {
    let now = Date()
    return Set(devices.compactMap { $0.value > now ? $0.key : nil })
  }

  public func deviceProfile(id: String) -> BrowserWorkbenchDeviceProfile? {
    guard devices[id] != nil else { return nil }
    return profiles?[id] ?? BrowserWorkbenchDeviceProfile(credentialID: id)
  }

  public mutating func renameDevice(id: String, name: String?, defaults: UserDefaults) throws {
    guard var profile = deviceProfile(id: id) else { return }
    profile.name = name
    if profiles == nil { profiles = [:] }
    profiles?[id] = profile
    try persist(defaults)
  }

  public static func token(in headers: [String: String]) -> String? {
    let prefix = cookieName + "="
    let matches = (headers["cookie"] ?? "").components(separatedBy: ";")
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix(prefix) }
    guard matches.count == 1 else { return nil }
    let value = String(matches[0].dropFirst(prefix.count))
    return value.utf8.count == 64 ? value : nil
  }

  public static func httpKey(in headers: [String: String]) -> String? {
    guard let key = headers["x-repopress-lan-device"], key.utf8.count == 64,
      key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else { return nil }
    return key
  }

  public static func proof(in headers: [String: String], via kind: BrowserWorkbenchConnectionKind)
    -> String?
  {
    switch kind {
    case .directHTTP: return httpKey(in: headers).map { "http:" + $0 }
    case .directTLS:
      guard let token = token(in: headers), let key = headers["x-repopress-device"] else {
        return nil
      }
      return token + ":" + key
    default: return nil
    }
  }

  public func accepts(_ proof: String) -> Bool {
    (devices[BrowserWorkbenchAccess.credentialID(proof)] ?? .distantPast) > Date()
  }

  public mutating func enroll(
    browserKey: String, replacing old: String?, replacingDeviceID: String? = nil,
    profile: BrowserWorkbenchDeviceProfile? = nil,
    defaults: UserDefaults
  ) throws -> String {
    guard browserKey.count == 36, UUID(uuidString: browserKey) != nil else {
      throw BrowserWorkbenchFailure(status: 400, message: "浏览器设备标识无效。")
    }
    let token = BrowserWorkbenchAccess.randomSecret()
    try register(
      token + ":" + browserKey, replacing: old.map { $0 + ":" + browserKey },
      replacingDeviceID: replacingDeviceID, profile: profile, defaults: defaults)
    return token
  }

  public mutating func register(
    _ proof: String, replacing old: String?, replacingDeviceID: String? = nil,
    lifetime: Int = BrowserWorkbenchTrustedLAN.lifetime,
    profile: BrowserWorkbenchDeviceProfile? = nil,
    defaults: UserDefaults
  ) throws {
    devices = devices.filter { $0.value > Date() }
    if let old { devices.removeValue(forKey: BrowserWorkbenchAccess.credentialID(old)) }
    if let replacingDeviceID { devices.removeValue(forKey: replacingDeviceID) }
    guard devices.count < 32 else {
      throw BrowserWorkbenchFailure(status: 429, message: "已记住的设备过多，请在 Mac 上撤销连接。")
    }
    devices[BrowserWorkbenchAccess.credentialID(proof)] = Date().addingTimeInterval(
      TimeInterval(lifetime))
    profiles = profiles?.filter { devices[$0.key] != nil }
    if let profile {
      if profiles == nil { profiles = [:] }
      profiles?[BrowserWorkbenchAccess.credentialID(proof)] = profile
    }
    try persist(defaults)
  }

  public mutating func forget(_ proof: String, defaults: UserDefaults) throws {
    try forgetDevice(id: BrowserWorkbenchAccess.credentialID(proof), defaults: defaults)
  }

  public mutating func forgetDevice(id: String, defaults: UserDefaults) throws {
    devices.removeValue(forKey: id)
    profiles?.removeValue(forKey: id)
    try persist(defaults)
  }

  private func persist(_ defaults: UserDefaults) throws {
    if hasDevices {
      defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
    } else {
      defaults.removeObject(forKey: Self.key)
    }
  }

  public static func cookie(_ token: String, age: Int) -> String {
    "\(cookieName)=\(token); Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=\(age)"
  }
}
