import CoreServices
import Foundation
import PublishingCoreSupport

struct RepositoryContentChangeEventFlags: OptionSet, Sendable {
  let rawValue: UInt32

  static let mustScanSubDirs = Self(rawValue: UInt32(kFSEventStreamEventFlagMustScanSubDirs))
  static let userDropped = Self(rawValue: UInt32(kFSEventStreamEventFlagUserDropped))
  static let kernelDropped = Self(rawValue: UInt32(kFSEventStreamEventFlagKernelDropped))
  static let eventIdsWrapped = Self(rawValue: UInt32(kFSEventStreamEventFlagEventIdsWrapped))
  static let rootChanged = Self(rawValue: UInt32(kFSEventStreamEventFlagRootChanged))
  static let itemIsDir = Self(rawValue: UInt32(kFSEventStreamEventFlagItemIsDir))
  static let itemRemoved = Self(rawValue: UInt32(kFSEventStreamEventFlagItemRemoved))
  static let itemRenamed = Self(rawValue: UInt32(kFSEventStreamEventFlagItemRenamed))
  static let itemCreated = Self(rawValue: UInt32(kFSEventStreamEventFlagItemCreated))
  static let itemModified = Self(rawValue: UInt32(kFSEventStreamEventFlagItemModified))
  static let itemInodeMetaMod = Self(rawValue: UInt32(kFSEventStreamEventFlagItemInodeMetaMod))
}

enum RepositoryContentChangeEventDecision: Equatable, Sendable {
  case ignore
  case fullScan
  case paths([String])

  static func classify(
    flags: RepositoryContentChangeEventFlags,
    relativePath: String?,
    allowedPrefixes: [String]
  ) -> Self {
    let mustFullScan =
      flags.intersection([
        .mustScanSubDirs,
        .userDropped,
        .kernelDropped,
        .eventIdsWrapped,
        .rootChanged,
      ]).isEmpty == false
    if mustFullScan {
      return .fullScan
    }
    guard let relativePath else { return .ignore }
    let normalizedPath = relativePath.normalizedRelativePath()
    let isWithinAllowedPrefix =
      allowedPrefixes.isEmpty
      || allowedPrefixes.contains {
        let prefix = $0.normalizedRelativePath()
        return normalizedPath == prefix || normalizedPath.hasPrefix(prefix + "/")
      }
    guard isWithinAllowedPrefix else { return .ignore }
    let components = normalizedPath.split(separator: "/").map(String.init)
    let noiseDirectories: Set<String> = [".build", "dist", "public"]
    if let topLevelComponent = components.first,
      noiseDirectories.contains(topLevelComponent)
    {
      return .ignore
    }
    if components.first == ".git" {
      let metadataPath = components.dropFirst().joined(separator: "/")
      if metadataPath == "objects" || metadataPath.hasPrefix("objects/")
        || metadataPath == "logs" || metadataPath.hasPrefix("logs/")
      {
        return .ignore
      }
      // Git's temporary locks also change parent directory metadata. Neither
      // event represents a new repository state; observe the final files.
      if flags.contains(.itemIsDir) {
        let isTopologyChange =
          flags.intersection([
            .itemCreated,
            .itemRemoved,
            .itemRenamed,
          ]).isEmpty == false
        return isTopologyChange ? .fullScan : .ignore
      }
      let hasLockLifecycleEvent =
        flags.intersection([
          .itemCreated,
          .itemRemoved,
          .itemRenamed,
          .itemModified,
          .itemInodeMetaMod,
        ]).isEmpty == false
      if hasLockLifecycleEvent,
        components.last?.hasSuffix(".lock") == true
      {
        return .ignore
      }
      return .fullScan
    }
    if flags.contains(.itemIsDir) {
      let isTopologyChange =
        flags.intersection([
          .itemCreated,
          .itemRemoved,
          .itemRenamed,
        ]).isEmpty == false
      return isTopologyChange ? .fullScan : .ignore
    }
    guard
      flags.intersection([
        .itemCreated,
        .itemRemoved,
        .itemRenamed,
        .itemModified,
        .itemInodeMetaMod,
      ]).isEmpty == false
    else {
      return .ignore
    }
    let extensionName = (normalizedPath as NSString).pathExtension.lowercased()
    if ["md", "markdown", "mdx"].contains(extensionName) {
      return flags.contains(.itemRemoved) || flags.contains(.itemRenamed)
        ? .fullScan : .paths([normalizedPath])
    }
    return .fullScan
  }
}

/// Delivers path-level file-system changes for a repository content subtree.
///
/// FSEvents is configured for file events and meaningful events are coalesced
/// into one scan/import decision. Scanning is authoritative; path values only
/// optimize importing unknown Markdown candidates.
public final class RepositoryContentChangeMonitor: @unchecked Sendable {
  public static let defaultDebounceInterval: TimeInterval = 0.35
  public typealias ChangeHandler = @Sendable ([String]?) -> Void

  private let debounceInterval: TimeInterval
  private let onChange: ChangeHandler
  private let queue: DispatchQueue
  private let stateLock = NSLock()
  private var isActive = false
  private var generation: UInt64 = 0
  private var configuredRepositoryRootPath: String?
  private var configuredWatchedPath: String?
  private var configuredAllowedRelativePrefixes: [String] = []
  private var stream: FSEventStreamRef?
  private var eventContext: UnsafeMutablePointer<FSEventStreamContext>?
  private var debounceWorkItem: DispatchWorkItem?
  private var pendingPaths = Set<String>()
  private var pendingFullScan = false

  public init(
    debounceInterval: TimeInterval = RepositoryContentChangeMonitor.defaultDebounceInterval,
    onChange: @escaping ChangeHandler
  ) {
    self.debounceInterval = max(0, debounceInterval)
    self.onChange = onChange
    queue = DispatchQueue(
      label: "com.jinfang.PersonalSitePublisherMac.repository-content-change-monitor",
      qos: .utility
    )
  }

  /// Starts or rebuilds the stream for one content subtree. The callback
  /// paths are repository-relative Markdown paths, not absolute file paths.
  public func reconfigure(
    repositoryRootPath: String?,
    watchedPath: String?,
    allowedRelativePrefixes: [String] = []
  ) {
    let normalizedRepositoryRoot = Self.normalizedPath(repositoryRootPath)
    let normalizedWatchedPath = Self.normalizedPath(watchedPath)
    let normalizedPrefixes =
      allowedRelativePrefixes
      .map { $0.normalizedRelativePath() }
      .filter { !$0.isEmpty }
      .sorted()
    guard normalizedRepositoryRoot != nil, normalizedWatchedPath != nil else {
      stop()
      return
    }

    stateLock.lock()
    if isActive,
      configuredRepositoryRootPath == normalizedRepositoryRoot,
      configuredWatchedPath == normalizedWatchedPath,
      configuredAllowedRelativePrefixes == normalizedPrefixes
    {
      stateLock.unlock()
      return
    }
    generation &+= 1
    let currentGeneration = generation
    isActive = true
    configuredRepositoryRootPath = normalizedRepositoryRoot
    configuredWatchedPath = normalizedWatchedPath
    configuredAllowedRelativePrefixes = normalizedPrefixes
    stateLock.unlock()

    queue.async { [weak self] in
      guard let self else { return }
      self.stopStream()
      self.cancelDebounce()
      guard self.isCurrent(generation: currentGeneration),
        let normalizedRepositoryRoot,
        let normalizedWatchedPath
      else {
        return
      }
      self.startStream(
        repositoryRootPath: normalizedRepositoryRoot,
        watchedPath: normalizedWatchedPath,
        generation: currentGeneration
      )
    }
  }

  public func stop() {
    stateLock.lock()
    generation &+= 1
    isActive = false
    configuredRepositoryRootPath = nil
    configuredWatchedPath = nil
    configuredAllowedRelativePrefixes = []
    stateLock.unlock()

    queue.async { [weak self] in
      guard let self else { return }
      self.stopStream()
      self.cancelDebounce()
      self.pendingPaths.removeAll()
      self.pendingFullScan = false
    }
  }

  private final class WeakMonitorBox {
    weak var monitor: RepositoryContentChangeMonitor?

    init(_ monitor: RepositoryContentChangeMonitor) {
      self.monitor = monitor
    }
  }

  deinit {
    let currentStream = stream
    let currentContext = eventContext
    stream = nil
    eventContext = nil
    debounceWorkItem?.cancel()
    debounceWorkItem = nil
    if let currentStream {
      let rawStream = Int(bitPattern: UnsafeRawPointer(currentStream))
      let rawContext = currentContext.map { Int(bitPattern: UnsafeRawPointer($0)) }
      queue.async {
        if let pointer = UnsafeMutableRawPointer(bitPattern: rawStream) {
          let stream = FSEventStreamRef(pointer)
          FSEventStreamStop(stream)
          FSEventStreamInvalidate(stream)
          FSEventStreamRelease(stream)
        }
        if let rawContext,
          let ctxPtr = UnsafeMutableRawPointer(bitPattern: rawContext)?
            .assumingMemoryBound(to: FSEventStreamContext.self)
        {
          ctxPtr.deinitialize(count: 1)
          ctxPtr.deallocate()
        }
      }
    } else if let currentContext {
      currentContext.deinitialize(count: 1)
      currentContext.deallocate()
    }
  }

  private func startStream(
    repositoryRootPath: String,
    watchedPath: String,
    generation: UInt64
  ) {
    let box = WeakMonitorBox(self)
    let context = UnsafeMutablePointer<FSEventStreamContext>.allocate(capacity: 1)
    context.initialize(
      to: FSEventStreamContext(
        version: 0,
        info: Unmanaged.passUnretained(box).toOpaque(),
        retain: { info in
          guard let info else { return nil }
          let retained = Unmanaged<WeakMonitorBox>
            .fromOpaque(info)
            .retain()
            .toOpaque()
          return UnsafeRawPointer(retained)
        },
        release: { info in
          guard let info else { return }
          Unmanaged<WeakMonitorBox>
            .fromOpaque(info)
            .release()
        },
        copyDescription: nil
      )
    )
    let flags = FSEventStreamCreateFlags(
      kFSEventStreamCreateFlagFileEvents
        | kFSEventStreamCreateFlagNoDefer
    )
    guard
      let stream = withExtendedLifetime(
        box,
        {
          FSEventStreamCreate(
            nil,
            Self.eventCallback,
            context,
            [watchedPath] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.15,
            flags
          )
        })
    else {
      context.deinitialize(count: 1)
      context.deallocate()
      return
    }
    guard isCurrent(generation: generation) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      context.deinitialize(count: 1)
      context.deallocate()
      return
    }
    self.eventContext = context
    self.stream = stream
    FSEventStreamSetDispatchQueue(stream, queue)
    FSEventStreamStart(stream)
    _ = repositoryRootPath
  }

  private func stopStream() {
    if let stream {
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      self.stream = nil
    }
    if let eventContext {
      eventContext.deinitialize(count: 1)
      eventContext.deallocate()
      self.eventContext = nil
    }
  }

  private static let eventCallback: FSEventStreamCallback = {
    _, clientCallBackInfo, numberOfEvents, eventPaths, eventFlags, _ in
    guard let clientCallBackInfo, numberOfEvents > 0 else { return }
    let box = Unmanaged<WeakMonitorBox>.fromOpaque(clientCallBackInfo).takeUnretainedValue()
    guard let monitor = box.monitor else { return }
    let paths = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
    let flags = eventFlags
    for index in 0..<numberOfEvents {
      monitor.handle(
        eventPath: String(cString: paths[index]),
        flags: flags[index]
      )
    }
  }

  private func handle(eventPath: String, flags: FSEventStreamEventFlags) {
    guard isActiveNow() else { return }
    guard let repositoryRootPath = configuredRepositoryRootPathNow else { return }
    let normalizedPath = Self.normalizedPath(eventPath) ?? eventPath
    let relativePath: String?
    if normalizedPath == repositoryRootPath {
      relativePath = ""
    } else if normalizedPath.hasPrefix(repositoryRootPath + "/") {
      relativePath = String(normalizedPath.dropFirst(repositoryRootPath.count + 1))
    } else {
      relativePath = nil
    }
    let decision = RepositoryContentChangeEventDecision.classify(
      flags: RepositoryContentChangeEventFlags(rawValue: flags),
      relativePath: relativePath,
      allowedPrefixes: configuredAllowedRelativePrefixesNow
    )
    switch decision {
    case .ignore:
      return
    case .fullScan:
      scheduleNotification(paths: nil, requiresFullScan: true)
    case .paths(let paths):
      scheduleNotification(paths: paths, requiresFullScan: false)
    }
  }

  private func scheduleNotification(paths: [String]?, requiresFullScan: Bool) {
    guard isActiveNow() else { return }
    if requiresFullScan {
      pendingFullScan = true
      pendingPaths.removeAll()
    } else if !pendingFullScan {
      pendingPaths.formUnion(paths ?? [])
    }
    debounceWorkItem?.cancel()
    let eventGeneration = currentGeneration
    let workItem = DispatchWorkItem { [weak self] in
      guard let self, self.isCurrent(generation: eventGeneration) else { return }
      let shouldRunFullScan = self.pendingFullScan
      let changedPaths = shouldRunFullScan ? nil : Array(self.pendingPaths).sorted()
      self.pendingPaths.removeAll()
      self.pendingFullScan = false
      self.debounceWorkItem = nil
      guard shouldRunFullScan || !(changedPaths ?? []).isEmpty else { return }
      self.onChange(changedPaths)
    }
    debounceWorkItem = workItem
    queue.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
  }

  private var currentGeneration: UInt64 {
    stateLock.lock()
    defer { stateLock.unlock() }
    return generation
  }

  private var configuredRepositoryRootPathNow: String? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return configuredRepositoryRootPath
  }

  private var configuredAllowedRelativePrefixesNow: [String] {
    stateLock.lock()
    defer { stateLock.unlock() }
    return configuredAllowedRelativePrefixes
  }

  private func isActiveNow() -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return isActive
  }

  private func isCurrent(generation eventGeneration: UInt64) -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return isActive && generation == eventGeneration
  }

  private func cancelDebounce() {
    debounceWorkItem?.cancel()
    debounceWorkItem = nil
    pendingPaths.removeAll()
    pendingFullScan = false
  }

  private static func normalizedPath(_ path: String?) -> String? {
    guard let path, !path.trimmedForPublishing.isEmpty else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true)
      .standardizedFileURL
      .resolvingSymlinksInPath()
      .path
  }
}
