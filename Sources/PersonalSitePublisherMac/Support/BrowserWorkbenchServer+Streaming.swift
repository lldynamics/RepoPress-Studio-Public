import CryptoKit
import Foundation
import Network
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts

struct BrowserWorkbenchAudience: Equatable, Sendable {
  let ownerID: String
  let origin: String
  let hasTab: Bool

  init(kind: BrowserWorkbenchConnectionKind, origin: String, credential: String, tab: String?)
    throws
  {
    if let tab {
      guard tab.utf8.count == 64,
        tab.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
      else {
        throw BrowserWorkbenchFailure(status: 400, message: "浏览器设备标识无效。")
      }
    }
    let boundIdentity = [String(describing: kind), origin, credential, tab ?? ""]
      .joined(separator: "\u{0}")
    ownerID = SHA256.hash(data: Data(boundIdentity.utf8))
      .map { String(format: "%02x", $0) }.joined()
    self.origin = origin
    hasTab = tab != nil
  }
}

enum BrowserWorkbenchRequestContext {
  struct Values: Sendable {
    let path: String
    var localBrowser = false
    let isTrustedLANPeer: Bool
    var audience: BrowserWorkbenchAudience? = nil
    var expectedSite: UUID? = nil
    var savingDevice: BrowserWorkbenchDeviceProfile? = nil
  }

  @TaskLocal static var current = Values(path: "", isTrustedLANPeer: false)
}

extension BrowserWorkbenchServer {
  final class SSEClient {
    static let maxPendingSends = 64
    static let maxPendingBytes = 1_048_576

    let connection: NWConnection
    let kind: BrowserWorkbenchConnectionKind
    let authorization: String?
    let proof: String?
    let audience: BrowserWorkbenchAudience
    var pendingSendCount = 0
    var pendingSendBytes = 0

    init(
      connection: NWConnection, kind: BrowserWorkbenchConnectionKind,
      authorization: String?, proof: String?, audience: BrowserWorkbenchAudience
    ) {
      self.connection = connection
      self.kind = kind
      self.authorization = authorization
      self.proof = proof
      self.audience = audience
    }

    func cancel() {
      connection.cancel()
    }
  }

  func upgradeToSSE(
    id: UUID, head: BrowserWorkbenchRequestHead, body: Data, audience: BrowserWorkbenchAudience
  ) throws {
    if head.method == "POST" {
      do {
        guard try JSONSerialization.jsonObject(with: body) is [String: Any] else {
          throw BrowserWorkbenchFailure(status: 400, message: "请求内容必须是 JSON 对象。")
        }
      } catch let failure as BrowserWorkbenchFailure {
        throw failure
      } catch {
        throw BrowserWorkbenchFailure(status: 400, message: "请求内容必须是 JSON 对象。")
      }
    }
    guard sseClients.count < 16 else {
      throw BrowserWorkbenchFailure(status: 429, message: "实时连接过多，请稍后再试。")
    }
    guard let client = clients.removeValue(forKey: id) else { throw CancellationError() }
    client.deadline?.cancel()
    client.operation?.cancel()
    let authorization = head.headers["authorization"]
    let proof = BrowserWorkbenchTrustedLAN.proof(in: head.headers, via: client.kind)
    let sseClient = SSEClient(
      connection: client.connection, kind: client.kind,
      authorization: authorization, proof: proof, audience: audience)
    sseClients[id] = sseClient
    onDevicesChanged?()
    client.connection.stateUpdateHandler = { [weak self] state in
      switch state {
      case .failed, .cancelled:
        Task { @MainActor in self?.closeSSE(id) }
      default:
        break
      }
    }
    var initial = BrowserWorkbenchHTTPResponse.sseHeaders()
    initial.append(Data(": connected\n\n".utf8))
    sendSSEData(initial, to: id)
    receiveSSE(id)
    startSSEHeartbeatIfNeeded()
  }

  func broadcast(event: String, payload: [String: Any] = [:]) {
    guard event != "ai-stream" else { return }
    sendEvent(event, payload: payload, to: Array(sseClients.keys))
  }

  func sendPrivateEvent(
    _ event: String, payload: [String: Any], to audience: BrowserWorkbenchAudience
  ) {
    guard audience.hasTab else { return }
    let destinations = sseClients.compactMap { $0.value.audience == audience ? $0.key : nil }
    sendEvent(event, payload: payload, to: destinations)
  }

  func pruneExpiredSSEClients() {
    let expired = sseClients.compactMap { id, client -> UUID? in
      isSSEClientAuthorized(client) ? nil : id
    }
    for id in expired { closeSSE(id) }
  }

  private func isSSEClientAuthorized(_ client: SSEClient) -> Bool {
    if let authorization = client.authorization {
      return access?.isAuthorized(authorization: authorization, origin: client.audience.origin)
        == true
    }
    guard let proof = client.proof, let scope = deviceScope, scope.origin == client.audience.origin,
      let grants = BrowserWorkbenchTrustedLAN.load(defaults), grants.scope == scope
    else { return false }
    return grants.accepts(proof)
  }

  private func sendEvent(_ event: String, payload: [String: Any], to destinations: [UUID]) {
    pruneExpiredSSEClients()
    let activeDestinations = destinations.filter { sseClients[$0] != nil }
    guard !activeDestinations.isEmpty, JSONSerialization.isValidJSONObject(payload) else { return }
    let data: Data
    do {
      data = try JSONSerialization.data(withJSONObject: payload)
    } catch {
      return
    }
    let safeEvent = event.replacingOccurrences(of: "\r", with: "").replacingOccurrences(
      of: "\n", with: "")
    let json = String(decoding: data, as: UTF8.self)
    let frame = Data("event: \(safeEvent)\ndata: \(json)\n\n".utf8)
    for id in activeDestinations {
      sendSSEData(frame, to: id)
    }
  }

  func closeBrowserConnections(
    excluding requestID: UUID? = nil,
    matching matches: (String?, String?, BrowserWorkbenchConnectionKind) -> Bool
  ) {
    let requests = clients.filter { id, client in
      guard id != requestID, let headers = client.head?.headers else { return false }
      return matches(
        headers["authorization"], BrowserWorkbenchTrustedLAN.proof(in: headers, via: client.kind),
        client.kind)
    }
    for id in requests.keys { close(id) }
    let subscribers = sseClients.filter { _, client in
      matches(client.authorization, client.proof, client.kind)
    }
    for id in subscribers.keys { closeSSE(id) }
  }

  func closeAllSSEClients() {
    sseHeartbeatTask?.cancel()
    sseHeartbeatTask = nil
    let active = sseClients
    sseClients.removeAll()
    for client in active.values { client.cancel() }
  }

  private func closeSSE(_ id: UUID) {
    guard let client = sseClients.removeValue(forKey: id) else { return }
    client.cancel()
    onDevicesChanged?()
    if sseClients.isEmpty {
      sseHeartbeatTask?.cancel()
      sseHeartbeatTask = nil
    }
  }

  var authorizedSSEClients: [SSEClient] {
    sseClients.values.filter(isSSEClientAuthorized)
  }

  func sendSSEData(_ data: Data, to id: UUID) {
    guard let client = sseClients[id] else { return }
    let byteCount = data.count
    guard client.pendingSendCount < SSEClient.maxPendingSends,
      client.pendingSendBytes + byteCount <= SSEClient.maxPendingBytes
    else {
      closeSSE(id)
      return
    }
    client.pendingSendCount += 1
    client.pendingSendBytes += byteCount
    client.connection.send(
      content: data, contentContext: .defaultMessage, isComplete: false,
      completion: .contentProcessed { [weak self] error in
        Task { @MainActor in
          guard let self, let active = self.sseClients[id] else { return }
          active.pendingSendCount = max(0, active.pendingSendCount - 1)
          active.pendingSendBytes = max(0, active.pendingSendBytes - byteCount)
          if error != nil { self.closeSSE(id) }
        }
      }
    )
  }

  private func receiveSSE(_ id: UUID) {
    sseClients[id]?.connection.receive(minimumIncompleteLength: 1, maximumLength: 1_024) {
      [weak self] data, _, complete, error in
      Task { @MainActor in
        guard let self, self.sseClients[id] != nil else { return }
        if error != nil || complete || (data?.isEmpty ?? true) {
          self.closeSSE(id)
        } else {
          self.receiveSSE(id)
        }
      }
    }
  }

  private func startSSEHeartbeatIfNeeded() {
    guard sseHeartbeatTask == nil, !sseClients.isEmpty else { return }
    sseHeartbeatTask = Task { [weak self] in
      let ping = Data(": ping\n\n".utf8)
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(20)) } catch { return }
        guard !Task.isCancelled, let self, !self.sseClients.isEmpty else { return }
        self.pruneExpiredSSEClients()
        for id in Array(self.sseClients.keys) {
          self.sendSSEData(ping, to: id)
        }
      }
    }
  }
}
