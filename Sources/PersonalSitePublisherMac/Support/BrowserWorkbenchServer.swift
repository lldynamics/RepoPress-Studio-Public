import CryptoKit
import Foundation
import Network
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts

@MainActor
final class BrowserWorkbenchServer {
  typealias LANParameters = @Sendable (URL, String?, UInt16) throws -> NWParameters
  private let makeLANParameters: LANParameters
  private let pairingLifetime: Duration
  var onPairingAccepted: ((String) -> Void)?
  var onDevicesChanged: (() -> Void)?
  var rememberedSessionIDs: [String: String] = [:]

  enum StartupFailure: LocalizedError {
    case timedOut

    var errorDescription: String? {
      String(localized: "监听端口启动超时，请检查本地网络权限及地址。")
    }
  }

  init(
    defaults: UserDefaults = .standard,
    pairingLifetime: Duration = BrowserWorkbenchAccess.defaultPairingLifetime,
    makeLANParameters: @escaping LANParameters = BrowserWorkbenchLANIdentity.listenParameters
  ) {
    self.defaults = defaults
    self.pairingLifetime = pairingLifetime
    self.makeLANParameters = makeLANParameters
  }

  static func pairingPeer(for endpoint: NWEndpoint?) -> String {
    guard case .hostPort(let host, _) = endpoint else { return "unknown" }
    return String(describing: host)
  }

  typealias Handler = @MainActor (String, [String: Any]) async throws -> [String: Any]

  final class Client {
    let connection: NWConnection
    let kind: BrowserWorkbenchConnectionKind
    var received = Data()
    var head: BrowserWorkbenchRequestHead?
    var deadline: Task<Void, Never>?
    var operation: Task<Void, Never>?
    var requestCount = 0

    init(_ connection: NWConnection, kind: BrowserWorkbenchConnectionKind) {
      self.connection = connection
      self.kind = kind
    }

    func cancel() {
      deadline?.cancel()
      operation?.cancel()
      connection.cancel()
    }
  }

  private(set) var port: UInt16?
  private var localListener: NWListener?
  private var lanListener: NWListener?
  private var listenerID: UUID?
  private var readyListeners: Set<BrowserWorkbenchConnectionKind> = []
  private var startup: CheckedContinuation<Void, Error>?
  private var startupTimeout: Task<Void, Never>?
  var access: BrowserWorkbenchAccess?
  var deviceScope: BrowserWorkbenchTrustedLAN.Scope?
  let defaults: UserDefaults
  private var handler: Handler?
  var clients: [UUID: Client] = [:]
  var sseClients: [UUID: SSEClient] = [:]
  var sseHeartbeatTask: Task<Void, Never>?
  private var assets: [String: BrowserWorkbenchHTTPResponse] = [:]

  func start(
    port requestedPort: UInt16 = 0, remoteOrigin: URL?, lanIdentityID: String? = nil,
    directHTTP: Bool = false, deviceScope: BrowserWorkbenchTrustedLAN.Scope? = nil,
    handler: @escaping Handler
  ) async throws {
    guard listenerID == nil else {
      throw BrowserWorkbenchFailure(status: 409, message: "浏览器服务已启动。")
    }
    guard !directHTTP || (remoteOrigin != nil && lanIdentityID == nil) else {
      throw BrowserWorkbenchFailure(status: 400, message: "局域网 HTTP 配置无效。")
    }
    _ = try remoteOrigin.map {
      try BrowserWorkbenchAccess.canonicalRemoteOrigin($0, directHTTP: directHTTP)
    }
    assets = try Self.bundledAssets()
    self.deviceScope = directHTTP || lanIdentityID != nil ? deviceScope : nil
    let id = UUID()
    listenerID = id
    do {
      let localParams = NWParameters.tcp
      localParams.requiredLocalEndpoint = .hostPort(
        host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: requestedPort) ?? .any)
      let local = try NWListener(using: localParams)
      localListener = local
      if directHTTP || lanIdentityID != nil {
        guard let remoteOrigin else {
          throw BrowserWorkbenchFailure(status: 400, message: "请先设置局域网 HTTPS 地址。")
        }
        let resolve = makeLANParameters
        let lanParams = try await Task.detached(priority: .userInitiated) {
          try resolve(remoteOrigin, lanIdentityID, requestedPort)
        }.value
        guard listenerID == id else { throw CancellationError() }
        lanListener = try NWListener(using: lanParams)
      }
      try Task.checkCancellation()
      self.handler = handler
      let localKind: BrowserWorkbenchConnectionKind = lanListener == nil ? .reverseProxy : .local
      let lanKind: BrowserWorkbenchConnectionKind = directHTTP ? .directHTTP : .directTLS
      let endpoints = [(local, localKind)] + (lanListener.map { [($0, lanKind)] } ?? [])
      let count = endpoints.count
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          startup = continuation
          startupTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard !Task.isCancelled, let self, self.listenerID == id else { return }
            self.finishStartup(error: StartupFailure.timedOut)
            self.stop()
          }
          for (listener, kind) in endpoints {
            prepare(
              listener, kind: kind, generation: id, expectedCount: count, remoteOrigin: remoteOrigin
            )
            listener.start(queue: .global(qos: .userInitiated))
          }
        }
      } onCancel: { [weak self] in
        Task { @MainActor in
          guard self?.listenerID == id else { return }
          self?.stop()
        }
      }
    } catch {
      if listenerID == id { stop() }
      throw error
    }
  }

  private func prepare(
    _ listener: NWListener, kind: BrowserWorkbenchConnectionKind,
    generation: UUID, expectedCount: Int, remoteOrigin: URL?
  ) {
    listener.newConnectionHandler = { [weak self] connection in
      Task { @MainActor in
        guard let self, self.listenerID == generation, self.access != nil else {
          connection.cancel()
          return
        }
        self.accept(connection, kind: kind)
      }
    }
    listener.stateUpdateHandler = { [weak self] state in
      Task { @MainActor in
        guard let self, self.listenerID == generation else { return }
        switch state {
        case .ready:
          self.readyListeners.insert(kind)
          guard self.readyListeners.count == expectedCount, self.port == nil,
            let bound = self.localListener?.port?.rawValue
          else { return }
          do {
            self.access = try BrowserWorkbenchAccess(
              port: bound, remoteOrigin: remoteOrigin,
              directHTTP: self.readyListeners.contains(.directHTTP),
              pairingLifetime: self.pairingLifetime)
            self.port = bound
            self.finishStartup(error: nil)
          } catch {
            self.finishStartup(error: error)
            self.stop()
          }
        case .failed(let error):
          self.finishStartup(error: error)
          self.stop()
        case .cancelled: self.stop()
        default: break
        }
      }
    }
  }

  private func finishStartup(error: Error?) {
    startupTimeout?.cancel()
    startupTimeout = nil
    guard let continuation = startup else { return }
    startup = nil
    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
  }

  func updateDeviceScope(site: UUID) { deviceScope = deviceScope?.updatingSite(site) }

  func revokeAll() {
    access?.revokeAll()
    rememberedSessionIDs.removeAll()
    closeAllSSEClients()
    let inFlight = clients.compactMap {
      $0.value.operation != nil || $0.value.head != nil ? $0.key : nil
    }
    for id in inFlight { close(id) }
    onDevicesChanged?()
  }

  func stop() {
    revokeAll()
    let remaining = clients
    clients.removeAll()
    for client in remaining.values { client.cancel() }
    listenerID = nil
    readyListeners.removeAll()
    localListener?.cancel()
    lanListener?.cancel()
    localListener = nil
    lanListener = nil
    finishStartup(error: CancellationError())
    access = nil
    deviceScope = nil
    handler = nil
    port = nil
    assets.removeAll()
  }

  private static func bundledAssets() throws -> [String: BrowserWorkbenchHTTPResponse] {
    let bundle: Bundle
    if Bundle.main.bundleURL.pathExtension == "app" {
      guard let root = Bundle.main.resourceURL,
        let packaged = Bundle(
          url: root.appendingPathComponent(
            "PersonalSitePublisherMac_PersonalSitePublisherMac.bundle"))
      else { throw BrowserWorkbenchFailure(status: 503, message: "找不到应用内置的浏览器资源包。") }
      bundle = packaged
    } else {
      bundle = .module
    }
    let scripts = [
      "workbench-pairing", "workbench-offline", "workbench-input",
      "workbench-session", "workbench-events", "workbench-blocks", "workbench-versions",
      "workbench-core", "workbench-ui", "workbench-transport", "workbench-recovery",
      "workbench-assets", "workbench-notebook", "workbench-studio", "workbench-tools",
      "workbench-editor", "workbench-flow", "workbench-publish", "workbench-search", "workbench",
      "workbench-writing", "workbench-areas",
      "workbench-library", "workbench-media", "workbench-site", "workbench-ai", "workbench-diagram",
    ]
    let descriptions =
      [
        ("/", "workbench", "html", "text/html; charset=utf-8"),
        ("/workbench-layout.css", "workbench-layout", "css", "text/css; charset=utf-8"),
        ("/workbench.css", "workbench", "css", "text/css; charset=utf-8"),
        ("/mermaid.min.js", "mermaid.min", "js", "application/javascript; charset=utf-8"),
        ("/katex.min.js", "katex.min", "js", "application/javascript; charset=utf-8"),
      ] + scripts.map { ("/" + $0 + ".js", $0, "js", "text/javascript; charset=utf-8") }
    var files: [String: BrowserWorkbenchHTTPResponse] = [:]
    for (route, name, ext, type) in descriptions {
      guard let url = bundle.url(forResource: name, withExtension: ext) else {
        throw BrowserWorkbenchFailure(status: 503, message: "应用缺少浏览器工作台资源。")
      }
      files[route] = assetResponse(type: type, body: try Data(contentsOf: url))
    }
    guard let translations = bundle.url(forResource: "workbench-en", withExtension: "json") else {
      throw BrowserWorkbenchFailure(status: 503, message: "应用缺少浏览器工作台资源。")
    }
    var dictionary = Data("window.RepoPressEnglish = ".utf8)
    dictionary.append(try Data(contentsOf: translations))
    files["/workbench-locale.js"] = assetResponse(
      type: "text/javascript; charset=utf-8", body: dictionary)
    let diagramHTML = """
      <!doctype html><meta charset="utf-8"><meta name="color-scheme" content="light dark"><title>Mermaid</title>
      <style>html,body{margin:0;background:transparent}main{display:flex;justify-content:center;padding:8px}svg{max-width:100%;height:auto}</style>
      <script defer src="/mermaid.min.js"></script><script defer src="/workbench-diagram.js"></script>
      <body><main></main></body>
      """
    var diagram = BrowserWorkbenchHTTPResponse(
      type: "text/html; charset=utf-8", body: Data(diagramHTML.utf8))
    diagram.diagramDocument = true
    files["/diagram.html"] = diagram
    let manifest: [String: String] = [
      "name": "RepoPress Workbench", "short_name": "RepoPress",
      "start_url": "/", "display": "standalone",
      "background_color": "#ffffff", "theme_color": "#ffffff",
    ]
    files["/manifest.webmanifest"] = assetResponse(
      type: "application/manifest+json; charset=utf-8",
      body: try JSONSerialization.data(withJSONObject: manifest))
    return files
  }

  private static func assetResponse(type: String, body: Data) -> BrowserWorkbenchHTTPResponse {
    var response = BrowserWorkbenchHTTPResponse(type: type, body: body)
    let digest = SHA256.hash(data: body).prefix(16).map { String(format: "%02x", $0) }.joined()
    response.etag = "\"\(digest)\""
    if let compressed = BrowserWorkbenchHTTPResponse.gzipCompress(body) {
      response.gzippedBody = compressed
      response.gzipETag = "\"\(digest)-gzip\""
    }
    response.cacheControl = "no-cache"
    return response
  }

  private static func isLoopback(_ kind: BrowserWorkbenchConnectionKind) -> Bool {
    kind == .local || kind == .reverseProxy
  }

  private func accept(_ connection: NWConnection, kind: BrowserWorkbenchConnectionKind) {
    let loopback = Self.isLoopback(kind)
    let activeInPool = clients.values.reduce(0) {
      $0 + (Self.isLoopback($1.kind) == loopback ? 1 : 0)
    }
    guard activeInPool < 16 else {
      connection.cancel()
      return
    }
    let client = Client(connection, kind: kind)
    let id = UUID()
    clients[id] = client
    connection.stateUpdateHandler = { [weak self] state in
      if case .failed = state {
        Task { @MainActor in self?.close(id) }
      } else if case .cancelled = state {
        Task { @MainActor in self?.close(id) }
      }
    }
    connection.start(queue: .global(qos: .userInitiated))
    scheduleDeadline(for: id, seconds: 8)
    receive(id)
  }

  func scheduleDeadline(for id: UUID, seconds: Int) {
    clients[id]?.deadline?.cancel()
    clients[id]?.deadline = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
      guard !Task.isCancelled else { return }
      self?.close(id)
    }
  }

  func close(_ id: UUID) {
    clients.removeValue(forKey: id)?.cancel()
  }

  private func receive(_ id: UUID) {
    clients[id]?.connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1_024) {
      [weak self] data, _, complete, error in
      Task { @MainActor in
        guard let self, let client = self.clients[id] else { return }
        guard error == nil, let data, !data.isEmpty else {
          self.close(id)
          return
        }
        client.received.append(data)
        self.processBuffer(id, complete: complete)
      }
    }
  }

  private func processBuffer(_ id: UUID, complete: Bool) {
    guard let client = clients[id], client.operation == nil else { return }
    do {
      if client.head == nil {
        if let split = client.received.range(of: BrowserWorkbenchRequestHead.separator) {
          let head = try BrowserWorkbenchRequestHead(Data(client.received[..<split.lowerBound]))
          try validate(head, via: client.kind)
          let reserved = clients.values.reduce(0) { $0 + ($1.head?.bodySize ?? 0) }
          guard reserved + head.bodySize <= 32 * 1_024 * 1_024 else {
            throw BrowserWorkbenchFailure(status: 429, message: "正在处理其他请求，请稍后再试。")
          }
          client.received = Data(client.received[split.upperBound...])
          client.head = head
          if head.bodySize > 0, client.received.count < head.bodySize {
            let timeout = BrowserWorkbenchRequestHead.bodyReadTimeoutSeconds(for: head.bodySize)
            scheduleDeadline(for: id, seconds: timeout)
          }
        } else if client.received.count > BrowserWorkbenchRequestHead.maximumHeaderSize {
          throw BrowserWorkbenchFailure(status: 431, message: "请求头过大。")
        }
      }
      if let head = client.head, client.received.count >= head.bodySize {
        guard head.wantsKeepAlive || client.received.count == head.bodySize else {
          throw BrowserWorkbenchFailure(status: 400, message: "请求长度不匹配。")
        }
        let body = Data(client.received.prefix(head.bodySize))
        client.received = Data(client.received.dropFirst(head.bodySize))
        if head.path == "/api/events" {
          guard let audience = try validate(head, via: client.kind) else {
            throw CancellationError()
          }
          try upgradeToSSE(id: id, head: head, body: body, audience: audience)
          return
        }
        let extendedDeadline = [
          "/api/site/preflight", "/api/site/publish-all",
          "/api/site-preview", "/api/reading/transcript",
        ].contains(head.path)
        scheduleDeadline(for: id, seconds: extendedDeadline ? 900 : 180)
        let keepAlive = head.wantsKeepAlive && client.requestCount < 99
        client.operation = Task { [weak self] in
          guard !Task.isCancelled, let self, self.clients[id] != nil else { return }
          do {
            let response = try await self.response(to: head, body: body, clientID: id)
            guard !Task.isCancelled else { return }
            let closeAfter = head.path == "/api/logout"
            self.send(response, to: id, keepAlive: keepAlive && !closeAfter)
          } catch {
            guard !Task.isCancelled else { return }
            self.send(.failure(error), to: id, keepAlive: false)
          }
        }
      } else if complete {
        close(id)
      } else {
        receive(id)
      }
    } catch {
      send(.failure(error), to: id, keepAlive: false)
    }
  }

  private func resolvedOrigin(
    for headers: [String: String], via kind: BrowserWorkbenchConnectionKind,
    allowMissingOrigin: Bool
  ) throws -> String {
    if headers["origin"] != nil || !allowMissingOrigin {
      guard let origin = try access?.checkOrigin(headers, via: kind) else {
        throw CancellationError()
      }
      return origin
    }
    guard let access else { throw CancellationError() }
    let localHost = String(access.localOrigin.dropFirst("http://".count))
    if headers["host"]?.lowercased() == localHost { return access.localOrigin }
    guard let remote = access.remoteOrigin else {
      throw BrowserWorkbenchFailure(status: 403, message: "请求来源未获允许。")
    }
    return remote
  }

  @discardableResult
  private func validate(
    _ head: BrowserWorkbenchRequestHead, via kind: BrowserWorkbenchConnectionKind
  ) throws -> BrowserWorkbenchAudience? {
    guard access != nil else { throw CancellationError() }
    try access?.checkHost(head.headers, via: kind)
    let isEventStream = head.path == "/api/events"
    if head.method == "GET", !isEventStream {
      guard assets[head.path] != nil else {
        throw BrowserWorkbenchFailure(status: 404, message: "页面不存在。")
      }
      return nil
    }
    if head.method == "POST" {
      guard head.path.hasPrefix("/api/"),
        head.headers["content-type"]?.split(separator: ";", maxSplits: 1).first?
          .trimmingCharacters(in: .whitespaces).lowercased() == "application/json"
      else { throw BrowserWorkbenchFailure(status: 415, message: "此接口只接受 JSON 请求。") }
    }
    let origin = try resolvedOrigin(
      for: head.headers, via: kind, allowMissingOrigin: head.method == "GET" && isEventStream)
    guard head.path != "/api/pair" else { return nil }
    let credential: String
    if head.headers["authorization"] == nil,
      deviceScope?.origin == origin, let scope = deviceScope,
      let grants = BrowserWorkbenchTrustedLAN.load(defaults), grants.scope == scope,
      let proof = BrowserWorkbenchTrustedLAN.proof(in: head.headers, via: kind),
      grants.accepts(proof)
    {
      credential = "device:" + proof
    } else {
      try access?.authenticate(head.headers, origin: origin)
      guard let bearer = head.headers["authorization"] else { throw CancellationError() }
      credential = "bearer:" + bearer
    }
    return try BrowserWorkbenchAudience(
      kind: kind, origin: origin, credential: credential, tab: head.headers["x-repopress-tab"])
  }

  private func isTrustedLANRequest(
    _ head: BrowserWorkbenchRequestHead, via kind: BrowserWorkbenchConnectionKind
  ) -> Bool {
    guard kind == .directTLS,
      let origin = head.headers["origin"], let scope = deviceScope, scope.origin == origin,
      let grants = BrowserWorkbenchTrustedLAN.load(defaults), grants.scope == scope,
      let proof = BrowserWorkbenchTrustedLAN.proof(in: head.headers, via: kind)
    else { return false }
    return grants.accepts(proof)
  }

  private static func parseJSONObject(_ body: Data) throws -> [String: Any] {
    do {
      guard let parsed = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
        throw BrowserWorkbenchFailure(status: 400, message: "请求内容必须是 JSON 对象。")
      }
      return parsed
    } catch let failure as BrowserWorkbenchFailure {
      throw failure
    } catch {
      throw BrowserWorkbenchFailure(status: 400, message: "请求内容必须是 JSON 对象。")
    }
  }

  private func response(to head: BrowserWorkbenchRequestHead, body: Data, clientID: UUID)
    async throws -> BrowserWorkbenchHTTPResponse
  {
    if head.method == "GET", let file = assets[head.path] {
      return file.negotiated(for: head)
    }
    guard let kind = clients[clientID]?.kind else { throw CancellationError() }
    let audience = try validate(head, via: kind)
    let fields = try Self.parseJSONObject(body)
    if head.path == "/api/pair" {
      let peer = Self.pairingPeer(for: clients[clientID]?.connection.endpoint)
      return try pairBrowser(
        code: fields["code"] as? String, origin: head.headers["origin"],
        name: fields["name"] as? String, peer: peer)
    }
    if head.path == "/api/device" {
      guard let name = fields["name"] as? String,
        let profile = try browserDeviceProfile(headers: head.headers, kind: kind, rename: name)
      else { throw BrowserWorkbenchFailure(status: 400, message: "请求格式无效。") }
      return try .json(["device": profile.browserFields])
    }
    let direct =
      (kind == .directTLS || kind == .directHTTP) && deviceScope?.origin == head.headers["origin"]
    if head.path == "/api/remember", direct, let scope = deviceScope,
      let authorization = head.headers["authorization"]
    {
      _ = try await handler?("/api/areas", [:])
      guard clients[clientID] != nil, deviceScope == scope else { throw CancellationError() }
      try validate(head, via: kind)
      return try rememberBrowser(
        headers: head.headers, authorization: authorization, kind: kind, scope: scope,
        clientID: clientID)
    }
    if head.path == "/api/logout" {
      return try signOutBrowser(
        headers: head.headers, kind: kind, direct: direct, clientID: clientID)
    }
    guard let handler else { throw CancellationError() }
    let trusted = isTrustedLANRequest(head, via: kind)
    let localBrowser = Self.isLoopback(kind) && head.headers["origin"] == access?.localOrigin
    let expectedSite = head.headers["x-repopress-site"].flatMap(UUID.init(uuidString:))
    guard head.headers["x-repopress-site"] == nil || expectedSite != nil else {
      throw BrowserWorkbenchFailure(status: 400, message: "请求格式无效。")
    }
    let savingDevice =
      head.path == "/api/save"
      ? try browserDeviceProfile(headers: head.headers, kind: kind) : nil
    var result = try await BrowserWorkbenchRequestContext.$current.withValue(
      .init(
        path: head.path, localBrowser: localBrowser, isTrustedLANPeer: trusted, audience: audience,
        expectedSite: expectedSite, savingDevice: savingDevice)
    ) {
      try await handler(head.path, fields)
    }
    if head.path == "/api/list" {
      result["canRemember"] = direct
      result["device"] = try browserDeviceProfile(headers: head.headers, kind: kind)?.browserFields
    }
    return try .json(result)
  }

  private func send(_ response: BrowserWorkbenchHTTPResponse, to id: UUID, keepAlive: Bool) {
    guard let client = clients[id] else { return }
    var outgoing = response
    outgoing.keepAlive = keepAlive
    scheduleDeadline(for: id, seconds: 10)
    client.connection.send(
      content: outgoing.bytes,
      contentContext: keepAlive ? .defaultMessage : .finalMessage, isComplete: true,
      completion: .contentProcessed { [weak self] error in
        Task { @MainActor in
          guard let self, let client = self.clients[id] else { return }
          guard error == nil, keepAlive else {
            self.close(id)
            return
          }
          client.head = nil
          client.operation = nil
          client.requestCount += 1
          self.scheduleDeadline(for: id, seconds: 30)
          if client.received.isEmpty {
            self.receive(id)
          } else {
            self.processBuffer(id, complete: false)
          }
        }
      }
    )
  }
}
