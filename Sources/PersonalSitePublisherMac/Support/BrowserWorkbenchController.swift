import AppKit
import Combine
import Foundation
import NaturalLanguage
import Network
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts
import Translation
import UniformTypeIdentifiers

/// The browser and native editors always operate on the same, currently loaded workspace.
@MainActor
final class BrowserWorkbenchController: ObservableObject {
  static func translate(_ text: String, to language: String) async throws -> String {
    guard #available(macOS 26, *), let detected = NLLanguageRecognizer.dominantLanguage(for: text)
    else {
      throw BrowserWorkbenchFailure(status: 503, message: "自动识别原文和本机翻译需要 macOS 26 或更高版本及可识别的正文。")
    }
    let source = Locale.Language(identifier: detected.rawValue)
    let target = Locale.Language(identifier: language)
    if source.isEquivalent(to: target) { return text }
    let availability = await LanguageAvailability().status(from: source, to: target)
    guard availability == .installed else {
      let message =
        availability == .supported ? "请先在 Mac 系统设置的语言与地区中下载原文和目标语言，再重试翻译。" : "Mac 系统翻译暂不支持这组语言。"
      throw BrowserWorkbenchFailure(status: 409, message: message)
    }
    let session = TranslationSession(installedSource: source, target: target)
    return try await session.translate(text).targetText
  }

  static let forwardingPort: UInt16 = 18461
  static let menuOnlyKey = "BrowserWorkbenchStartsInMenuBar"
  static let remoteOriginKey = "BrowserWorkbenchRemoteOrigin"

  @Published private(set) var running = false
  @Published private(set) var starting = false
  enum PairingState: Equatable {
    case pending(BrowserWorkbenchAccess.PairingLink)
    case expired
    case paired
  }

  enum ConnectionRecovery {
    case retry
    case settings
  }

  @Published private(set) var pairingState: PairingState?
  @Published private(set) var devices: [BrowserWorkbenchDevice] = []
  @Published private(set) var connectionRecovery: ConnectionRecovery?
  @Published private(set) var message: String?
  @Published private(set) var activeRemoteOrigin: URL?
  private var activeLANIdentityID: String?
  private var pairingExpiry: Task<Void, Never>?
  private var retryAttempt: (config: ConnectConfig, siteID: UUID, restoring: Bool)?

  var pairingURL: URL? {
    guard case .pending(let link) = pairingState, link.expiresAt > .now else { return nil }
    return link.url
  }

  private let server: BrowserWorkbenchServer
  private let defaults: UserDefaults

  init(
    defaults: UserDefaults = .standard,
    pairingLifetime: Duration = BrowserWorkbenchAccess.defaultPairingLifetime,
    makeLANParameters: @escaping BrowserWorkbenchServer.LANParameters = BrowserWorkbenchLANIdentity
      .listenParameters
  ) {
    self.defaults = defaults
    server = BrowserWorkbenchServer(
      defaults: defaults, pairingLifetime: pairingLifetime, makeLANParameters: makeLANParameters)
    server.onDevicesChanged = { [weak self] in self?.refreshDevices() }
    refreshDevices()
    server.onPairingAccepted = { [weak self] code in
      guard let self, case .pending(let link) = pairingState,
        link.url.fragment == "code=\(code)"
      else { return }
      setPairingState(.paired)
    }
  }
  private struct ConnectConfig {
    let remote: Bool
    let address: String
    let lanIdentityID: String?
    let directHTTP: Bool
  }

  private var generation = UUID()
  private var siteID: UUID?
  private var activeSessionHandler: BrowserWorkbenchServer.Handler?
  private var siteSessionID = UUID()
  var pendingAutoRebindTargetID: UUID?
  private var inFlight = 0
  private var drainWaiters: [CheckedContinuation<Void, Never>] = []
  private var terminationPending = false
  private var profileCancellable: AnyCancellable?
  private var eventCancellables = Set<AnyCancellable>()
  private var lastObservedPublishingState: Bool?
  private var lastConnectConfig: ConnectConfig?
  private var pendingResumeConfig: ConnectConfig?
  private weak var lastCoordinator: WorkbenchLaunchCoordinator?

  private func makeSessionHandler(coordinator: WorkbenchLaunchCoordinator)
    -> BrowserWorkbenchServer.Handler?
  {
    guard let store = coordinator.store else { return nil }
    let sessionID = UUID()
    siteSessionID = sessionID
    let session = store.makeBrowserWorkbenchSession(
      rssStore: coordinator.rssStore, translateReading: Self.translate,
      visibleAreas: { WorkspaceModuleVisibility.load().browserAreas },
      requestBuildPermission: { [weak self] site, path, commands in
        if let self, BrowserWorkbenchRequestContext.current.isTrustedLANPeer,
          BrowserWorkbenchTrustedLAN.isAutoApproved(.building, defaults: self.defaults)
        {
          return true
        }
        return await BrowserWorkbenchBuildPrompt().ask(
          siteName: site, repositoryPath: path, commands: commands)
      },
      authorizeSiteAction: { [weak self] title, detail in
        if let self, BrowserWorkbenchRequestContext.current.path == "/api/site/switch",
          BrowserWorkbenchRequestContext.current.isTrustedLANPeer,
          BrowserWorkbenchTrustedLAN.isAutoApproved(.updatingSite, defaults: self.defaults)
        {
          return true
        }
        return await BrowserWorkbenchBuildPrompt().ask(title: title, detail: detail)
      },
      reviewSitePublish: { review, site in
        await BrowserWorkbenchBuildPrompt().review { cancel, confirm in
          RepositoryWorktreePublishConfirmationView(
            confirmation: review, subject: site,
            siteName: site, isPublishing: false, cancelAction: cancel, confirmAction: confirm)
        }
      },
      transcribePodcast: { title in
        // A directly spawned command inherits its launcher's TCC identity. Only ask for
        // Speech permission when macOS launched the application in its own right.
        if CommandLine.arguments.contains("--browser-link") && getppid() != 1 {
          throw BrowserWorkbenchFailure(
            status: 409, message: "请从 Finder 打开 RepoPress Studio，再开始语音转写。")
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = String(localized: "选择本地音频以生成带时间戳的文稿") + " · " + title
        guard await panel.begin() == .OK, let url = panel.url else {
          throw BrowserWorkbenchFailure(status: 409, message: "已取消选择音频。")
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
          return try await RSSPodcastTranscriptionService.transcribeLocalAudio(
            at: url, episodeTitle: title
          ).formattedMarkdown()
        } catch let error as RSSPodcastTranscriptionError {
          if case .transcriptionFailed = error {
            throw BrowserWorkbenchFailure(status: 409, message: "本机语音识别未能完成转写，请检查离线模型和音频。")
          }
          throw BrowserWorkbenchFailure(status: 409, message: error.localizedDescription)
        }
      },
      allowLocalPreviewLink: { BrowserWorkbenchRequestContext.current.localBrowser },
      renderSite: { url in try await BrowserWorkbenchSnapshotRenderer().render(url) },
      emitEvent: { [weak self] event, payload in
        guard let self, self.siteSessionID == sessionID, !Task.isCancelled,
          let audience = BrowserWorkbenchRequestContext.current.audience
        else { return }
        self.server.sendPrivateEvent(event, payload: payload, to: audience)
      })
    return { path, payload in
      try await session.handle(
        path: path, payload: payload,
        publicationOwner: BrowserWorkbenchRequestContext.current.audience?.ownerID)
    }
  }

  func localBrowserLink() throws -> URL { try server.localPairingURL() }

  private func setPairingState(_ state: PairingState?) {
    pairingExpiry?.cancel()
    pairingExpiry = nil
    pairingState = state
    guard case .pending(let link) = state else { return }
    pairingExpiry = Task { [weak self] in
      do { try await ContinuousClock().sleep(until: link.expiresAt) } catch { return }
      guard !Task.isCancelled, self?.pairingState == state else { return }
      self?.setPairingState(.expired)
    }
  }

  func clearConnectionFailure() {
    if connectionRecovery != nil { message = nil }
    connectionRecovery = nil
    retryAttempt = nil
  }

  func reportConnectionMessage(_ value: String?) {
    clearConnectionFailure()
    message = value
  }

  func retryConnection(_ coordinator: WorkbenchLaunchCoordinator) async {
    guard let attempt = retryAttempt else { return }
    guard coordinator.store?.activeProfileID == attempt.siteID else {
      clearConnectionFailure()
      return
    }
    let config = attempt.config
    await connect(
      coordinator, remote: config.remote, address: config.address,
      lanIdentityID: config.lanIdentityID, directHTTP: config.directHTTP,
      restoring: attempt.restoring)
  }

  private func reportConnectionFailure(_ error: Error, remote: Bool) {
    message = error.localizedDescription
    connectionRecovery = .retry
    if let networkError = error as? NWError {
      switch networkError {
      case .posix(.EADDRINUSE):
        message = String(localized: "连接端口已被占用。释放端口后重试，或更改连接配置。")
      case .posix(.EADDRNOTAVAIL), .posix(.EACCES), .posix(.EPERM), .dns, .tls:
        if remote { connectionRecovery = .settings }
      default: break
      }
    } else if remote,
      error is BrowserWorkbenchServer.StartupFailure
        || (error as? BrowserWorkbenchFailure)?.status == 400
    {
      connectionRecovery = .settings
    }
  }

  func pairUsingActiveConnection(_ coordinator: WorkbenchLaunchCoordinator) async {
    guard running, let origin = activeRemoteOrigin else { return }
    await connect(
      coordinator, remote: true, address: origin.absoluteString,
      lanIdentityID: activeLANIdentityID, directHTTP: origin.scheme == "http")
  }

  func connect(
    _ coordinator: WorkbenchLaunchCoordinator, remote: Bool, address: String,
    lanIdentityID: String? = nil, directHTTP: Bool = false, restoring: Bool = false
  ) async {
    guard !starting, !terminationPending else { return }
    if running, server.port == nil { stop() }
    clearConnectionFailure()
    message = nil
    if remote && !restoring { setPairingState(nil) }
    guard coordinator.phase == .ready, !coordinator.isSafeMode, let store = coordinator.store else {
      message = String(localized: "请先在 Mac 主窗口打开工作区。")
      return
    }
    let attempt = (
      config: ConnectConfig(
        remote: remote, address: address, lanIdentityID: lanIdentityID, directHTTP: directHTTP),
      siteID: store.activeProfileID, restoring: restoring
    )
    var attemptGeneration = generation
    do {
      let origin =
        remote ? try Self.remoteOrigin(address, directHTTP: directHTTP) : activeRemoteOrigin
      let identity = remote ? lanIdentityID : activeLANIdentityID
      let scope: BrowserWorkbenchTrustedLAN.Scope?
      if let origin, identity != nil || origin.scheme == "http" {
        scope = .init(
          workspace: store.browserWorkspacePath, site: store.activeProfileID,
          origin: origin.absoluteString, identity: identity)
      } else {
        scope = nil
      }
      if running
        && (origin != activeRemoteOrigin || identity != activeLANIdentityID
          || siteID != store.activeProfileID)
      {
        stop()
        attemptGeneration = generation
      }
      if !running {
        starting = true
        let current = generation
        let initialSite = store.activeProfileID
        siteID = initialSite
        activeSessionHandler = makeSessionHandler(coordinator: coordinator)
        defer {
          if generation == current { starting = false }
          if !running, generation == current {
            profileCancellable = nil
            eventCancellables.removeAll()
            activeSessionHandler = nil
            siteID = nil
          }
        }
        profileCancellable = store.publishing.activeProfileChanges.sink {
          [weak self] newProfileID in
          guard let self, newProfileID != self.siteID,
            newProfileID != self.pendingAutoRebindTargetID
          else { return }
          self.stop()
        }
        observeStoreEvents(coordinator: coordinator)
        let port = Self.requestedLoopbackPort(remoteOrigin: origin, lanIdentityID: identity)
        try await server.start(
          port: port, remoteOrigin: origin, lanIdentityID: identity,
          directHTTP: origin?.scheme == "http", deviceScope: scope
        ) {
          [weak self, weak coordinator, weak store] path, payload in
          guard let self, self.generation == current, !self.terminationPending,
            let coordinator, let store, coordinator.phase == .ready, coordinator.store === store
          else { throw BrowserWorkbenchFailure(status: 503, message: "工作区已关闭，请重新连接。") }
          guard let activeSite = self.siteID, store.activeProfileID == activeSite,
            let sessionHandler = self.activeSessionHandler
          else {
            throw BrowserWorkbenchFailure(status: 401, message: "Mac 已切换站点，请重新配对。")
          }
          if let expectedSite = BrowserWorkbenchRequestContext.current.expectedSite,
            expectedSite != activeSite
          {
            throw BrowserWorkbenchFailure(status: 412, message: "工作区已切换。")
          }
          self.inFlight += 1
          defer { self.finishRequest() }
          let canRebindSite =
            path == "/api/site/switch"
            && BrowserWorkbenchRequestContext.current.isTrustedLANPeer
            && BrowserWorkbenchTrustedLAN.isAutoApproved(.updatingSite, defaults: self.defaults)
          let rebindTargetID: UUID?
          if canRebindSite {
            guard self.pendingAutoRebindTargetID == nil else {
              throw BrowserWorkbenchFailure(status: 409, message: "正在处理其他请求，请稍后再试。")
            }
            rebindTargetID = Self.uniqueSiteSwitchTargetID(
              payload: payload,
              profiles: store.profiles.map { (id: $0.id, name: $0.name) },
              excluding: activeSite)
            self.pendingAutoRebindTargetID = rebindTargetID
          } else {
            rebindTargetID = nil
          }
          defer {
            if let rebindTargetID, self.pendingAutoRebindTargetID == rebindTargetID {
              self.pendingAutoRebindTargetID = nil
            }
          }
          let result = try await sessionHandler(path, payload)
          if canRebindSite, result["switched"] as? Bool == true {
            self.rebindSite(coordinator: coordinator)
          }
          self.broadcastMutationIfNeeded(path: path, result: result, coordinator: coordinator)
          return result
        }
        guard generation == current else { return }
        guard coordinator.phase == .ready, coordinator.store === store,
          initialSite == store.activeProfileID
        else {
          stop()
          return
        }
        siteID = initialSite
        activeRemoteOrigin = origin
        activeLANIdentityID = identity
        running = true
        lastCoordinator = coordinator
        lastConnectConfig = ConnectConfig(
          remote: origin != nil,
          address: origin?.absoluteString ?? "",
          lanIdentityID: identity,
          directHTTP: origin?.scheme == "http"
        )
      }
      if restoring { return }
      if remote {
        setPairingState(.pending(try server.remotePairingLink()))
      } else if !NSWorkspace.shared.open(try server.localPairingURL()) {
        message = String(localized: "无法打开默认浏览器。")
        connectionRecovery = .retry
        retryAttempt = attempt
      }
    } catch {
      guard generation == attemptGeneration, !(error is CancellationError) else { return }
      reportConnectionFailure(error, remote: remote)
      if connectionRecovery == .retry { retryAttempt = attempt }
    }
  }

  static func requestedLoopbackPort(remoteOrigin: URL?, lanIdentityID: String?) -> UInt16 {
    remoteOrigin?.scheme == "https" && lanIdentityID == nil ? forwardingPort : 0
  }

  static func remoteOrigin(_ value: String, directHTTP: Bool = false) throws -> URL {
    let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let value = URL(string: text),
      let url = try URL(
        string: BrowserWorkbenchAccess.canonicalRemoteOrigin(value, directHTTP: directHTTP))
    else {
      throw BrowserWorkbenchFailure(status: 400, message: String(localized: "请输入设备可访问的 HTTPS 根地址。"))
    }
    return url
  }

  func restoreIfRemembered(_ coordinator: WorkbenchLaunchCoordinator) async {
    guard !running, !starting, coordinator.phase == .ready, !coordinator.isSafeMode,
      let saved = BrowserWorkbenchTrustedLAN.load(defaults), saved.hasDevices,
      saved.scope.workspace == coordinator.store?.browserWorkspacePath,
      saved.scope.site == coordinator.store?.activeProfileID
    else { return }
    let directHTTP =
      saved.scope.identity == nil && URL(string: saved.scope.origin)?.scheme == "http"
    guard saved.scope.identity != nil || directHTTP else { return }
    await connect(
      coordinator, remote: true, address: saved.scope.origin,
      lanIdentityID: saved.scope.identity, directHTTP: directHTTP, restoring: true)
  }

  var hasRememberedDevices: Bool { BrowserWorkbenchTrustedLAN.load(defaults)?.hasDevices == true }

  func refreshDevices() {
    let updated = server.devices
    if devices != updated { devices = updated }
  }

  func updateConnectedDeviceName(id: String, name: String) throws {
    try server.renameDevice(id: id, name: name)
  }

  func revokeDevice(id: String) {
    do {
      try server.revokeDevice(id: id)
      clearConnectionFailure()
      message = String(localized: "已撤销此设备的连接。")
    } catch {
      clearConnectionFailure()
      message = error.localizedDescription
    }
  }

  func revoke() {
    pendingResumeConfig = nil
    defaults.removeObject(forKey: BrowserWorkbenchTrustedLAN.key)
    server.revokeAll()
    setPairingState(nil)
    clearConnectionFailure()
    message = String(localized: "所有设备已断开，请重新配对。")
  }

  func stopAndForget() {
    revoke()
    stop()
  }

  func stop() {
    generation = UUID()
    profileCancellable = nil
    eventCancellables.removeAll()
    lastObservedPublishingState = nil
    activeSessionHandler = nil
    siteSessionID = UUID()
    pendingAutoRebindTargetID = nil
    lastConnectConfig = nil
    server.stop()
    activeRemoteOrigin = nil
    activeLANIdentityID = nil
    siteID = nil
    setPairingState(nil)
    clearConnectionFailure()
    running = false
    starting = false
    message = nil
  }

  func rebindActiveSiteAfterMenuSelection(coordinator: WorkbenchLaunchCoordinator) {
    rebindSite(coordinator: coordinator)
  }

  private func rebindSite(coordinator: WorkbenchLaunchCoordinator) {
    guard let store = coordinator.store else { return }
    let newSite = store.activeProfileID
    siteID = newSite
    setPairingState(nil)
    clearConnectionFailure()
    activeSessionHandler = makeSessionHandler(coordinator: coordinator)
    server.updateDeviceScope(site: newSite)
    if var grants = BrowserWorkbenchTrustedLAN.load(defaults),
      grants.scope.workspace == store.browserWorkspacePath
    {
      do {
        try grants.updateSite(newSite, defaults: defaults)
      } catch {
        message = error.localizedDescription
      }
    }
    refreshDevices()
  }

  private func observeStoreEvents(coordinator: WorkbenchLaunchCoordinator) {
    eventCancellables.removeAll()
    guard let store = coordinator.store else { return }
    lastObservedPublishingState = store.repository.isPublishing
    store.$draftMutationRevision
      .dropFirst()
      .sink { [weak self] revision in
        self?.server.broadcast(event: "drafts-changed", payload: ["revision": revision])
      }
      .store(in: &eventCancellables)
    store.$contentHealthSnapshotVersion
      .dropFirst()
      .sink { [weak self] version in
        self?.server.broadcast(event: "health-changed", payload: ["version": version])
      }
      .store(in: &eventCancellables)
    store.objectWillChange
      .sink { [weak self, weak store] _ in
        Task { @MainActor [weak self, weak store] in
          guard let self, let store, self.running else { return }
          let publishing = store.isRemoteRepositoryPublishing
          guard publishing != self.lastObservedPublishingState else { return }
          self.lastObservedPublishingState = publishing
          self.server.broadcast(event: "publish-status", payload: ["publishing": publishing])
        }
      }
      .store(in: &eventCancellables)
  }

  private func broadcastMutationIfNeeded(
    path: String, result: [String: Any], coordinator: WorkbenchLaunchCoordinator
  ) {
    guard let store = coordinator.store else { return }
    switch path {
    case "/api/create", "/api/save", "/api/replace-confirm", "/api/version-restore":
      server.broadcast(event: "drafts-changed", payload: ["path": path])
    case "/api/site/create", "/api/site/save", "/api/site/settings":
      server.broadcast(
        event: "site-changed",
        payload: ["siteID": store.activeProfileID.uuidString, "siteName": store.activeProfile.name])
    case "/api/site/switch":
      if result["switched"] as? Bool == true {
        server.broadcast(
          event: "site-changed",
          payload: [
            "siteID": store.activeProfileID.uuidString, "siteName": store.activeProfile.name,
          ])
      }
    case "/api/publish/confirm", "/api/site/publish-all":
      server.broadcast(event: "publish-status", payload: ["publishing": false, "path": path])
    case "/api/site/preflight", "/api/site/scan":
      server.broadcast(
        event: "health-changed", payload: ["version": store.contentHealthSnapshotVersion])
    default:
      break
    }
  }

  func prepareForTermination() async {
    terminationPending = true
    pendingResumeConfig = running ? lastConnectConfig : nil
    stop()
    if inFlight > 0 { await withCheckedContinuation { drainWaiters.append($0) } }
  }

  func resumeAfterCancelledTermination(coordinator: WorkbenchLaunchCoordinator? = nil) {
    terminationPending = false
    let config = pendingResumeConfig
    pendingResumeConfig = nil
    guard let config, let target = coordinator ?? lastCoordinator else { return }
    Task { @MainActor [weak self, weak target] in
      guard let self, let target, !self.terminationPending, !self.running, !self.starting else {
        return
      }
      await self.connect(
        target, remote: config.remote, address: config.address,
        lanIdentityID: config.lanIdentityID, directHTTP: config.directHTTP, restoring: true)
    }
  }

  private static func uniqueSiteSwitchTargetID(
    payload: [String: Any], profiles: [(id: UUID, name: String)], excluding activeSite: UUID
  ) -> UUID? {
    guard let name = payload["name"] as? String, !name.isEmpty else { return nil }
    let targetID = payload["siteID"] as? String
    let targets = profiles.filter {
      $0.name == name && $0.id != activeSite && (targetID == nil || $0.id.uuidString == targetID)
    }
    return targets.count == 1 ? targets.first?.id : nil
  }

  private func finishRequest() {
    inFlight -= 1
    if inFlight == 0 {
      let waiters = drainWaiters
      drainWaiters.removeAll()
      for waiter in waiters { waiter.resume() }
    }
  }
}
