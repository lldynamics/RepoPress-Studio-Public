import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Network
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts
import Security
import SystemConfiguration

struct BrowserWorkbenchLANIdentity: Identifiable, Equatable, Sendable {
  let id: String
  let name: String

  static func available() throws -> [Self] {
    let identities = try keychainEntries().map { $0.description }
    return identities.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  private static func keychainEntries() throws -> [(
    description: Self, identity: SecIdentity, certificate: SecCertificate
  )] {
    let context = LAContext()
    context.interactionNotAllowed = true
    let query: [CFString: Any] = [
      kSecClass: kSecClassIdentity,
      kSecReturnRef: true,
      kSecMatchLimit: kSecMatchLimitAll,
      kSecUseAuthenticationContext: context,
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return [] }
    guard status == errSecSuccess, let identities = result as? [SecIdentity] else {
      throw BrowserWorkbenchFailure(status: 503, message: "无法列出钥匙串中的 TLS 身份。")
    }
    return identities.compactMap { identity in
      var cert: SecCertificate?
      guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert else {
        return nil
      }
      let digest = SHA256.hash(data: SecCertificateCopyData(cert) as Data)
      let id = digest.map { String(format: "%02x", $0) }.joined()
      let name = (SecCertificateCopySubjectSummary(cert) as String?) ?? "TLS"
      return (Self(id: id, name: name), identity, cert)
    }
  }

  static func listenParameters(origin: URL, identityID: String?, localPort: UInt16) throws
    -> NWParameters
  {
    let canonical = try BrowserWorkbenchAccess.canonicalRemoteOrigin(
      origin, directHTTP: identityID == nil)
    guard let parts = URLComponents(string: canonical),
      let rawHost = parts.host, let port = parts.port, (1024...65535).contains(port),
      UInt16(port) != localPort
    else {
      throw BrowserWorkbenchFailure(
        status: 400, message: "局域网地址须使用独立端口（1024–65535）。")
    }
    let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    let address = try localAddress(for: host)
    let endpoint = NWEndpoint.hostPort(
      host: NWEndpoint.Host(address), port: NWEndpoint.Port(integerLiteral: UInt16(port)))
    guard let identityID else {
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = endpoint
      return parameters
    }
    guard let chosen = try keychainEntries().first(where: { $0.description.id == identityID })
    else {
      throw BrowserWorkbenchFailure(status: 400, message: "请选择仍可访问并带有私钥的 TLS 证书。")
    }
    var trust: SecTrust?
    guard
      SecTrustCreateWithCertificates(
        chosen.certificate, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess,
      let trust, SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
      SecTrustEvaluateWithError(trust, nil),
      let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate]
    else { throw BrowserWorkbenchFailure(status: 400, message: "证书须与主机名匹配，并由这台 Mac 信任的签发者签发。") }
    // The leaf is carried by the identity itself. Present intermediate certificates to clients.
    return try tlsParameters(
      identity: chosen.identity, intermediates: Array(chain.dropFirst().dropLast()),
      endpoint: endpoint)
  }

  static func tlsParameters(
    identity leaf: SecIdentity, intermediates: [SecCertificate], endpoint: NWEndpoint
  ) throws -> NWParameters {
    let wrapped =
      intermediates.isEmpty
      ? sec_identity_create(leaf)
      : sec_identity_create_with_certificates(leaf, intermediates as CFArray)
    guard let identity = wrapped else {
      throw BrowserWorkbenchFailure(status: 400, message: "无法使用所选 TLS 身份。")
    }
    let tls = NWProtocolTLS.Options()
    sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
    sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
    let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    parameters.requiredLocalEndpoint = endpoint
    return parameters
  }

  /// Resolve once and bind the listener to a numeric address actually assigned to an active LAN interface.
  private static func localAddress(for host: String) throws -> String {
    let failure = BrowserWorkbenchFailure(status: 400, message: "该主机名须解析到这台 Mac 的活动局域网地址。")
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = SOCK_STREAM
    var records: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &records) == 0, let first = records else { throw failure }
    defer { freeaddrinfo(first) }
    var resolved: [String] = []
    for node in sequence(first: first, next: { $0.pointee.ai_next }) {
      if let addr = numericAddress(node.pointee.ai_addr) { resolved.append(addr) }
    }
    var interfaces: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&interfaces) == 0, let start = interfaces else { throw failure }
    defer { freeifaddrs(start) }
    let hardware = (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []).compactMap {
      interface -> String? in
      let type = SCNetworkInterfaceGetInterfaceType(interface) as String?
      guard
        type == kSCNetworkInterfaceTypeIEEE80211 as String
          || type == kSCNetworkInterfaceTypeEthernet as String
      else { return nil }
      return SCNetworkInterfaceGetBSDName(interface) as String?
    }
    var active = Set<String>()
    var physical = Set<String>()
    for item in sequence(first: start, next: { $0.pointee.ifa_next }) {
      let flags = Int32(bitPattern: item.pointee.ifa_flags)
      guard flags & IFF_UP != 0, flags & (IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
        let addr = numericAddress(item.pointee.ifa_addr)
      else { continue }
      active.insert(addr)
      if hardware.contains(String(cString: item.pointee.ifa_name)) { physical.insert(addr) }
    }
    guard let result = preferredLANAddress(resolved: resolved, active: active, physical: physical)
    else {
      throw failure
    }
    return result
  }

  static func preferredLANAddress(resolved: [String], active: Set<String>, physical: Set<String>)
    -> String?
  {
    let candidates = resolved.filter { active.contains($0) && isLANAddress($0) }
    let hardware = candidates.filter(physical.contains)
    return hardware.first(where: { IPv4Address($0) != nil && !$0.hasPrefix("169.254.") })
      ?? hardware.first ?? candidates.first
  }

  private static func numericAddress(_ addr: UnsafePointer<sockaddr>?) -> String? {
    guard let addr, addr.pointee.sa_family == AF_INET || addr.pointee.sa_family == AF_INET6 else {
      return nil
    }
    var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    guard
      getnameinfo(
        addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0,
        NI_NUMERICHOST) == 0
    else { return nil }
    return buffer.withUnsafeBufferPointer { $0.baseAddress.map(String.init(cString:)) }
  }

  static func isLANAddress(_ text: String) -> Bool {
    if let v4 = IPv4Address(text) {
      let bytes = Array(v4.rawValue)
      return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
        || (bytes[0] == 192 && bytes[1] == 168) || (bytes[0] == 169 && bytes[1] == 254)
    }
    if let v6 = IPv6Address(text) {
      return v6.rawValue.first.map { $0 & 0xfe == 0xfc } == true
    }
    return false
  }
}
