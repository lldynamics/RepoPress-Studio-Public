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

/// Both the debounce window and a busy importer can accumulate many batches.
/// Path hints are optional. Beyond the limit, discovery covers every candidate.
struct RepositoryContentChangeBatch {
  static let pathLimit = 512
  private(set) var paths = Set<String>()
  private(set) var requiresFullScan = false
  var isEmpty: Bool { !requiresFullScan && paths.isEmpty }

  mutating func merge(_ incoming: [String]?) {
    guard !requiresFullScan else { return }
    guard let incoming else {
      requestFullScan()
      return
    }
    for path in incoming {
      paths.insert(path)
      if paths.count > Self.pathLimit {
        requestFullScan()
        return
      }
    }
  }

  private mutating func requestFullScan() {
    paths.removeAll()
    requiresFullScan = true
  }

  /// Return whether this callback should reset the debounce timer. Once a
  /// full scan is pending, only the first meaningful event matters.
  mutating func collect(
    count: Int, classify: (Int) -> RepositoryContentChangeEventDecision
  ) -> Bool {
    var changed = false
    for index in 0..<count {
      switch classify(index) {
      case .ignore: continue
      case .fullScan: merge(nil)
      case .paths(let candidates): merge(candidates)
      }
      if requiresFullScan { return true }
      changed = true
    }
    return changed
  }

  mutating func drain() -> [String]? {
    defer { self = Self() }
    return requiresFullScan ? nil : paths.sorted()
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
  struct FSEventStreamDriver: Sendable {
    var setDispatchQueue: @Sendable (FSEventStreamRef, DispatchQueue) -> Void
    var start: @Sendable (FSEventStreamRef) -> Bool
    var stop: @Sendable (FSEventStreamRef) -> Void
    var invalidate: @Sendable (FSEventStreamRef) -> Void
    var release: @Sendable (FSEventStreamRef) -> Void

    static let live = Self(
      setDispatchQueue: { FSEventStreamSetDispatchQueue($0, $1) },
      start: { FSEventStreamStart($0) },
      stop: { FSEventStreamStop($0) },
      invalidate: { FSEventStreamInvalidate($0) },
      release: { FSEventStreamRelease($0) }
    )
  }

  private let streamDriver: FSEventStreamDriver
  private var stream: FSEventStreamRef?
  private var eventContext: UnsafeMutablePointer<FSEventStreamContext>?
  private var debounceWorkItem: DispatchWorkItem?
  private var pending = RepositoryContentChangeBatch()

  public convenience init(
    debounceInterval: TimeInterval = RepositoryContentChangeMonitor.defaultDebounceInterval,
    onChange: @escaping ChangeHandler
  ) {
    self.init(
      debounceInterval: debounceInterval,
      streamDriver: .live,
      onChange: onChange
    )
  }

  init(
    debounceInterval: TimeInterval = RepositoryContentChangeMonitor.defaultDebounceInterval,
    streamDriver: FSEventStreamDriver,
    onChange: @escaping ChangeHandler
  ) {
    self.debounceInterval = max(0, debounceInterval)
    self.streamDriver = streamDriver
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
        allowedPrefixes: normalizedPrefixes,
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
    }
  }

  private final class WeakMonitorBox {
    weak var monitor: RepositoryContentChangeMonitor?

    let repositoryRootPath: String
    let allowedPrefixes: [String]
    let generation: UInt64

    init(
      _ monitor: RepositoryContentChangeMonitor, repositoryRootPath: String,
      allowedPrefixes: [String], generation: UInt64
    ) {
      self.monitor = monitor
      self.repositoryRootPath = repositoryRootPath
      self.allowedPrefixes = allowedPrefixes
      self.generation = generation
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
      let driver = streamDriver
      queue.async {
        if let pointer = UnsafeMutableRawPointer(bitPattern: rawStream) {
          let stream = FSEventStreamRef(pointer)
          driver.stop(stream)
          driver.invalidate(stream)
          driver.release(stream)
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
    allowedPrefixes: [String],
    generation: UInt64
  ) {
    let box = WeakMonitorBox(
      self, repositoryRootPath: repositoryRootPath, allowedPrefixes: allowedPrefixes,
      generation: generation)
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
    attachStreamIfCurrent(stream, context: context, generation: generation)
  }

  func attachStreamIfCurrent(
    _ stream: FSEventStreamRef,
    context: UnsafeMutablePointer<FSEventStreamContext>,
    generation: UInt64
  ) {
    guard isCurrent(generation: generation) else {
      // Unscheduled streams must be released directly without calling FSEventStreamInvalidate.
      streamDriver.release(stream)
      context.deinitialize(count: 1)
      context.deallocate()
      return
    }
    streamDriver.setDispatchQueue(stream, queue)
    guard streamDriver.start(stream) else {
      streamDriver.invalidate(stream)
      streamDriver.release(stream)
      context.deinitialize(count: 1)
      context.deallocate()
      return
    }
    self.eventContext = context
    self.stream = stream
  }

  private func stopStream() {
    if let stream {
      streamDriver.stop(stream)
      streamDriver.invalidate(stream)
      streamDriver.release(stream)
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
    guard let monitor = box.monitor, monitor.isCurrent(generation: box.generation) else { return }
    let paths = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
    let changed = monitor.pending.collect(count: numberOfEvents) { index in
      RepositoryContentChangeMonitor.classify(
        eventPath: String(cString: paths[index]), flags: eventFlags[index],
        repositoryRootPath: box.repositoryRootPath, allowedPrefixes: box.allowedPrefixes)
    }
    if changed { monitor.scheduleNotification(generation: box.generation) }
  }

  private static func classify(
    eventPath: String, flags: FSEventStreamEventFlags,
    repositoryRootPath: String, allowedPrefixes: [String]
  ) -> RepositoryContentChangeEventDecision {
    let normalizedPath = Self.normalizedPath(eventPath) ?? eventPath
    let relativePath: String?
    if normalizedPath == repositoryRootPath {
      relativePath = ""
    } else if normalizedPath.hasPrefix(repositoryRootPath + "/") {
      relativePath = String(normalizedPath.dropFirst(repositoryRootPath.count + 1))
    } else {
      relativePath = nil
    }
    return RepositoryContentChangeEventDecision.classify(
      flags: RepositoryContentChangeEventFlags(rawValue: flags),
      relativePath: relativePath,
      allowedPrefixes: allowedPrefixes
    )
  }

  private func scheduleNotification(generation eventGeneration: UInt64) {
    debounceWorkItem?.cancel()
    let workItem = DispatchWorkItem { [weak self] in
      guard let self, self.isCurrent(generation: eventGeneration) else { return }
      self.debounceWorkItem = nil
      guard !self.pending.isEmpty else { return }
      self.onChange(self.pending.drain())
    }
    debounceWorkItem = workItem
    queue.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
  }

  private func isCurrent(generation eventGeneration: UInt64) -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return isActive && generation == eventGeneration
  }

  private func cancelDebounce() {
    debounceWorkItem?.cancel()
    debounceWorkItem = nil
    pending = RepositoryContentChangeBatch()
  }

  private static func normalizedPath(_ path: String?) -> String? {
    guard let path, !path.trimmedForPublishing.isEmpty else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true)
      .standardizedFileURL
      .resolvingSymlinksInPath()
      .path
  }
}
