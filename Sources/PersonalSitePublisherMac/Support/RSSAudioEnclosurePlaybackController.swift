import AVFoundation
import Combine
import Foundation
import PublishingCoreSupport
import PublishingKnowledgeCore

@MainActor
final class RSSAudioEnclosurePlaybackController: ObservableObject {
  static let shared = RSSAudioEnclosurePlaybackController()
  static let defaultSkipIntervalSeconds: TimeInterval = 15

  @Published private(set) var isPlaying = false
  @Published private(set) var isLoading = false
  @Published private(set) var elapsedSeconds: TimeInterval = 0
  @Published private(set) var durationSeconds: TimeInterval = 0
  @Published private(set) var playbackRate: RSSPodcastPlaybackRate
  @Published private(set) var currentURL: URL?
  @Published private(set) var loadingURL: URL?
  @Published private(set) var failedURL: URL?
  @Published private(set) var errorMessage: String?
  @Published private(set) var activeEnclosure: RSSArticleEnclosure?
  @Published private(set) var episodeContext = RSSPodcastEpisodeContext()
  @Published private(set) var upNextQueue: [RSSPodcastQueuedEpisode] = []
  private(set) var activeAllowedLocalDirectoryURL: URL?
  private(set) var activeEnforcesManagedLocalDirectory = false

  var activeArticleTitle: String? { episodeContext.articleTitle }
  var activeArticleID: String? { episodeContext.articleID }
  var activeArticleLink: URL? { episodeContext.articleLink }
  var activeFeedTitle: String? { episodeContext.feedTitle }

  var hasActiveSession: Bool {
    activeEnclosure != nil
      && (isPlaying || isLoading || currentURL != nil || errorMessage != nil)
  }

  private var player: AVPlayer?
  private var wantsPlayback = false
  private var observerCleanup: (@MainActor @Sendable () -> Void)?
  private var remoteValidationTask: Task<Void, Never>?
  private var lastPersistedElapsedSeconds: TimeInterval = -100
  private let addressResolver: RSSAudioEnclosureURLPolicy.AddressResolver?
  private var activeAllowsPrivateNetworkAccess = false
  private var resourceLoader: RSSAudioEnclosureRedirectResourceLoader?
  let progressDefaults: UserDefaults

  init(
    addressResolver: RSSAudioEnclosureURLPolicy.AddressResolver? = nil,
    progressDefaults: UserDefaults? = nil
  ) {
    let resolvedDefaults = progressDefaults ?? RSSPodcastPlaybackProgressStore.defaultBackingStore()
    self.addressResolver = addressResolver
    self.progressDefaults = resolvedDefaults
    self.playbackRate = RSSPodcastPlaybackProgressStore.loadRate(defaults: resolvedDefaults)
    self.upNextQueue = RSSPodcastQueueStore.load(defaults: resolvedDefaults)
  }

  func setUpNextQueue(_ items: [RSSPodcastQueuedEpisode]) {
    let bounded = Array(items.prefix(RSSPodcastQueueStore.maximumQueueCount))
    upNextQueue = bounded
    RSSPodcastQueueStore.save(bounded, defaults: progressDefaults)
  }

  deinit {
    remoteValidationTask?.cancel()
    if let observerCleanup {
      Task { @MainActor in observerCleanup() }
    }
  }

  static func isPlayableRemoteOrLocalURL(
    _ url: URL,
    allowsPrivateNetworkAccess: Bool = false,
    allowedLocalDirectoryURL: URL? = nil,
    enforcesManagedLocalDirectory: Bool = false
  ) -> Bool {
    RSSAudioEnclosureURLPolicy.isSyntacticallyAllowedPlaybackURL(
      url,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
      allowedLocalDirectoryURL: allowedLocalDirectoryURL,
      enforcesManagedLocalDirectory: enforcesManagedLocalDirectory
    )
  }

  nonisolated static func formatTime(_ rawSeconds: TimeInterval) -> String {
    guard rawSeconds.isFinite, rawSeconds >= 0 else { return "00:00" }
    let total = Int(rawSeconds.rounded(.down))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let seconds = total % 60
    if hours > 0 {
      return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    return String(format: "%02d:%02d", minutes, seconds)
  }

  func savedProgressSeconds(for url: URL) -> TimeInterval? {
    RSSPodcastPlaybackProgressStore.savedPosition(for: url, defaults: progressDefaults)
  }

  func setPlaybackRate(_ rate: RSSPodcastPlaybackRate) {
    playbackRate = rate
    RSSPodcastPlaybackProgressStore.saveRate(rate, defaults: progressDefaults)
    player?.defaultRate = rate.floatRate
    if isPlaying {
      player?.rate = rate.floatRate
    }
  }

  func cyclePlaybackRate() {
    setPlaybackRate(playbackRate.nextRate)
  }

  func skipBackward15() {
    skip(by: -Self.defaultSkipIntervalSeconds)
  }

  func skipForward15() {
    skip(by: Self.defaultSkipIntervalSeconds)
  }

  func skip(by deltaSeconds: TimeInterval) {
    guard deltaSeconds.isFinite else { return }
    let unclamped = elapsedSeconds + deltaSeconds
    let targetSeconds: TimeInterval
    if durationSeconds > 0 {
      targetSeconds = min(max(unclamped, 0), durationSeconds)
    } else {
      targetSeconds = max(0, unclamped)
    }
    elapsedSeconds = targetSeconds
    if let player {
      let target = CMTime(seconds: targetSeconds, preferredTimescale: 600)
      player.seek(to: target)
    }
    persistCurrentProgress(force: true)
  }

  func prepare(
    url: URL,
    knownDuration: TimeInterval?,
    allowsPrivateNetworkAccess: Bool = false,
    allowedLocalDirectoryURL: URL? = nil,
    enforcesManagedLocalDirectory: Bool = false
  ) {
    if currentURL == url {
      if let knownDuration, knownDuration > 0, durationSeconds <= 0 {
        durationSeconds = knownDuration
      }
      return
    }
    stop()
    activeAllowedLocalDirectoryURL = allowedLocalDirectoryURL
    activeEnforcesManagedLocalDirectory = enforcesManagedLocalDirectory
    activeAllowsPrivateNetworkAccess = allowsPrivateNetworkAccess
    guard
      let validatedURL = RSSAudioEnclosureURLPolicy.syntacticallyValidatedPlaybackURL(
        url,
        allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
        allowedLocalDirectoryURL: allowedLocalDirectoryURL,
        enforcesManagedLocalDirectory: enforcesManagedLocalDirectory
      )
    else {
      return
    }
    guard validatedURL.isFileURL else { return }
    attachPlayer(for: validatedURL, originalURL: url, knownDuration: knownDuration)
  }

  func handlePeriodicTime(_ time: CMTime) {
    elapsedSeconds = max(0, time.seconds.isFinite ? time.seconds : 0)
    if let itemDuration = player?.currentItem?.duration.seconds,
      itemDuration.isFinite,
      itemDuration > 0
    {
      durationSeconds = itemDuration
    }
    persistCurrentProgress(force: false)
  }

  func handlePlaybackDidFinish() {
    if let itemDuration = player?.currentItem?.duration.seconds,
      itemDuration.isFinite,
      itemDuration > 0
    {
      durationSeconds = itemDuration
    }
    if let currentURL {
      RSSPodcastPlaybackProgressStore.clearPosition(for: currentURL, defaults: progressDefaults)
    }
    lastPersistedElapsedSeconds = -100
    wantsPlayback = false
    isLoading = false
    loadingURL = nil
    isPlaying = false
    elapsedSeconds = 0
    player?.seek(to: .zero)
    if !upNextQueue.isEmpty {
      _ = playNextInQueue(
        allowedLocalDirectoryURL: activeAllowedLocalDirectoryURL,
        enforcesManagedLocalDirectory: activeEnforcesManagedLocalDirectory
      )
    }
  }

  func handlePlaybackDidFail(error: Error? = nil) {
    let targetURL = currentURL ?? loadingURL
    wantsPlayback = false
    isPlaying = false
    isLoading = false
    loadingURL = nil
    player?.pause()
    failedURL = targetURL
    let detail = error?.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    if let detail, !detail.isEmpty {
      errorMessage = String(format: String(localized: "音频播放失败：%@"), detail)
    } else {
      errorMessage = String(localized: "音频无法播放，请检查网络或节目源地址。")
    }
  }

  private func failValidation(for url: URL, message: String) {
    cleanupObserver()
    player?.pause()
    player = nil
    currentURL = nil
    wantsPlayback = false
    isPlaying = false
    isLoading = false
    loadingURL = nil
    elapsedSeconds = 0
    durationSeconds = 0
    activeEnclosure = nil
    episodeContext = RSSPodcastEpisodeContext()
    failedURL = url
    errorMessage = message
  }

  private func handleItemStatusChange(_ item: AVPlayerItem) {
    guard player?.currentItem === item else { return }
    switch item.status {
    case .unknown:
      if wantsPlayback {
        isLoading = true
      }
    case .readyToPlay:
      let itemDuration = item.duration.seconds
      if itemDuration.isFinite, itemDuration > 0 {
        durationSeconds = itemDuration
        if elapsedSeconds > itemDuration {
          elapsedSeconds = 0
          player?.seek(to: .zero)
        }
      }
      if wantsPlayback {
        isLoading = false
        loadingURL = nil
        failedURL = nil
        errorMessage = nil
        isPlaying = true
        startConfiguredPlayback()
      }
    case .failed:
      handlePlaybackDidFail(error: item.error)
    @unknown default:
      break
    }
  }

  private func startConfiguredPlayback() {
    guard let player else { return }
    player.defaultRate = playbackRate.floatRate
    player.playImmediately(atRate: playbackRate.floatRate)
  }

  func togglePlay(
    url: URL,
    knownDuration: TimeInterval?,
    enclosure: RSSArticleEnclosure? = nil,
    articleID: String? = nil,
    articleTitle: String? = nil,
    articleLink: URL? = nil,
    feedTitle: String? = nil,
    allowsPrivateNetworkAccess: Bool = false,
    allowedLocalDirectoryURL: URL? = nil,
    enforcesManagedLocalDirectory: Bool = false
  ) {
    if isLoading, loadingURL == url {
      return
    }
    if currentURL == url, let player, player.currentItem?.status != .failed {
      if isPlaying {
        wantsPlayback = false
        player.pause()
        isPlaying = false
        isLoading = false
        loadingURL = nil
        persistCurrentProgress(force: true)
      } else {
        failedURL = nil
        errorMessage = nil
        activeEnclosure =
          enclosure
          ?? activeEnclosure
          ?? RSSArticleEnclosure(url: url, durationSeconds: knownDuration, kind: .audio)
        mergeEpisodeContext(
          articleID: articleID,
          articleTitle: articleTitle,
          articleLink: articleLink,
          feedTitle: feedTitle
        )
        if durationSeconds > 0, elapsedSeconds >= durationSeconds {
          elapsedSeconds = 0
          player.seek(to: .zero)
        }
        wantsPlayback = true
        if let item = player.currentItem {
          loadingURL = url
          isLoading = item.status == .unknown
          startConfiguredPlayback()
          handleItemStatusChange(item)
        }
      }
      return
    }
    guard
      let syntacticURL = RSSAudioEnclosureURLPolicy.syntacticallyValidatedPlaybackURL(
        url,
        allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
        allowedLocalDirectoryURL: allowedLocalDirectoryURL,
        enforcesManagedLocalDirectory: enforcesManagedLocalDirectory
      )
    else {
      failValidation(
        for: url,
        message: String(localized: "音频地址不受支持或不符合安全策略。")
      )
      return
    }
    if syntacticURL.isFileURL {
      prepare(
        url: url,
        knownDuration: knownDuration,
        allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
        allowedLocalDirectoryURL: allowedLocalDirectoryURL,
        enforcesManagedLocalDirectory: enforcesManagedLocalDirectory
      )
      guard let player, let item = player.currentItem else { return }
      failedURL = nil
      errorMessage = nil
      activeEnclosure =
        enclosure ?? RSSArticleEnclosure(url: url, durationSeconds: knownDuration, kind: .audio)
      episodeContext = RSSPodcastEpisodeContext(
        articleID: articleID,
        articleTitle: articleTitle,
        articleLink: articleLink,
        feedTitle: feedTitle
      )
      wantsPlayback = true
      loadingURL = url
      isLoading = item.status == .unknown
      startConfiguredPlayback()
      handleItemStatusChange(item)
      return
    }
    stop()
    activeAllowedLocalDirectoryURL = allowedLocalDirectoryURL
    activeEnforcesManagedLocalDirectory = enforcesManagedLocalDirectory
    activeAllowsPrivateNetworkAccess = allowsPrivateNetworkAccess
    activeEnclosure =
      enclosure ?? RSSArticleEnclosure(url: url, durationSeconds: knownDuration, kind: .audio)
    episodeContext = RSSPodcastEpisodeContext(
      articleID: articleID,
      articleTitle: articleTitle,
      articleLink: articleLink,
      feedTitle: feedTitle
    )
    loadingURL = url
    isLoading = true
    let resolver = addressResolver
    remoteValidationTask = Task { [weak self] in
      let validated: URL? = await Task.detached(priority: .userInitiated) {
        do {
          return try RSSAudioEnclosureURLPolicy.validatedPlaybackURL(
            syntacticURL,
            allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
            resolver: resolver
          )
        } catch {
          return nil
        }
      }.value
      guard !Task.isCancelled, let self else { return }
      guard let validated else {
        self.failValidation(
          for: url,
          message: String(localized: "音频地址校验失败，无法播放。")
        )
        return
      }
      self.attachPlayer(for: validated, originalURL: url, knownDuration: knownDuration)
      guard let item = self.player?.currentItem else {
        self.failValidation(
          for: url,
          message: String(localized: "音频播放器初始化失败。")
        )
        return
      }
      self.wantsPlayback = true
      self.loadingURL = url
      self.isLoading = item.status == .unknown
      self.startConfiguredPlayback()
      self.handleItemStatusChange(item)
    }
  }

  func seek(to fraction: Double) {
    let clamped = min(max(fraction, 0), 1)
    let targetSeconds = durationSeconds * clamped
    elapsedSeconds = targetSeconds
    guard let player, durationSeconds > 0 else { return }
    let target = CMTime(seconds: targetSeconds, preferredTimescale: 600)
    player.seek(to: target)
    persistCurrentProgress(force: true)
  }

  func stop() {
    persistCurrentProgress(force: true)
    cleanupObserver()
    player?.pause()
    player = nil
    currentURL = nil
    wantsPlayback = false
    isPlaying = false
    isLoading = false
    loadingURL = nil
    failedURL = nil
    errorMessage = nil
    activeEnclosure = nil
    episodeContext = RSSPodcastEpisodeContext()
    activeAllowedLocalDirectoryURL = nil
    activeEnforcesManagedLocalDirectory = false
    activeAllowsPrivateNetworkAccess = false
    lastPersistedElapsedSeconds = -100
    elapsedSeconds = 0
    durationSeconds = 0
  }

  private func mergeEpisodeContext(
    articleID: String?,
    articleTitle: String?,
    articleLink: URL?,
    feedTitle: String?
  ) {
    if let id = articleID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
      episodeContext.articleID = id
    }
    if let title = articleTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
      episodeContext.articleTitle = title
    }
    if let articleLink {
      episodeContext.articleLink = articleLink
    }
    if let feed = feedTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
      episodeContext.feedTitle = feed
    }
  }

  private func persistCurrentProgress(force: Bool) {
    guard let currentURL else { return }
    if !force, abs(elapsedSeconds - lastPersistedElapsedSeconds) < 2.0 {
      return
    }
    lastPersistedElapsedSeconds = elapsedSeconds
    RSSPodcastPlaybackProgressStore.recordPosition(
      elapsedSeconds,
      duration: durationSeconds,
      for: currentURL,
      defaults: progressDefaults
    )
  }

  private func attachPlayer(for validatedURL: URL, originalURL: URL, knownDuration: TimeInterval?) {
    currentURL = originalURL
    let initialDuration = knownDuration ?? 0
    durationSeconds = initialDuration
    let restored = savedProgressSeconds(for: originalURL) ?? 0
    if restored > 0, initialDuration <= 0 || restored < max(0, initialDuration - 2) {
      elapsedSeconds = restored
    } else {
      elapsedSeconds = 0
    }
    lastPersistedElapsedSeconds = elapsedSeconds

    let item: AVPlayerItem
    if !validatedURL.isFileURL,
      let proxiedURL = RSSAudioEnclosureRedirectResourceLoader.proxiedAssetURL(for: validatedURL)
    {
      let loader = RSSAudioEnclosureRedirectResourceLoader(
        allowsPrivateNetworkAccess: activeAllowsPrivateNetworkAccess,
        resolver: addressResolver
      )
      resourceLoader = loader
      let asset = AVURLAsset(url: proxiedURL)
      asset.resourceLoader.setDelegate(loader, queue: loader.queue)
      item = AVPlayerItem(asset: asset)
    } else {
      item = AVPlayerItem(url: validatedURL)
    }
    let avPlayer = AVPlayer(playerItem: item)
    avPlayer.defaultRate = playbackRate.floatRate
    if elapsedSeconds > 0 {
      avPlayer.seek(to: CMTime(seconds: elapsedSeconds, preferredTimescale: 600))
    }
    player = avPlayer
    let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
    let timeObserverToken = avPlayer.addPeriodicTimeObserver(
      forInterval: interval,
      queue: .main
    ) { [weak self] time in
      Task { @MainActor [weak self] in
        self?.handlePeriodicTime(time)
      }
    }
    let itemStatusObservation = item.observe(
      \.status,
      options: [.initial, .new]
    ) { [weak self] observed, _ in
      Task { @MainActor [weak self] in
        self?.handleItemStatusChange(observed)
      }
    }
    let itemEndObserverToken = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.didPlayToEndTimeNotification,
      object: item,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.handlePlaybackDidFinish()
      }
    }
    let itemFailObserverToken = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.failedToPlayToEndTimeNotification,
      object: item,
      queue: .main
    ) { [weak self] notification in
      let itemError =
        notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
      Task { @MainActor [weak self] in
        self?.handlePlaybackDidFail(error: itemError)
      }
    }
    observerCleanup = {
      itemStatusObservation.invalidate()
      avPlayer.removeTimeObserver(timeObserverToken)
      NotificationCenter.default.removeObserver(itemEndObserverToken)
      NotificationCenter.default.removeObserver(itemFailObserverToken)
    }
  }

  private func cleanupObserver() {
    remoteValidationTask?.cancel()
    remoteValidationTask = nil
    resourceLoader?.invalidate()
    resourceLoader = nil
    observerCleanup?()
    observerCleanup = nil
  }
}
