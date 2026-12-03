import Foundation
import PublishingDomainContracts
import os

#if canImport(Darwin)
  import Darwin
#endif
#if canImport(CoreServices)
  import CoreServices
#endif

public struct LocalSitePreviewFileChange: Equatable, Sendable {
  /// True only when the execution manifest set (for example package.json or
  /// Gemfile) differs from the authorized/baseline snapshot.
  public let executionConfigurationChanged: Bool

  public init(executionConfigurationChanged: Bool) {
    self.executionConfigurationChanged = executionConfigurationChanged
  }
}

/// Watches only source directories below a canonical repository root.
/// Generated output and dependency trees are deliberately excluded because
/// they are noisy, can be very large, and are not safe reload triggers.
public final class LocalSitePreviewFileWatcher: Sendable {
  private static let maximumWatchedDirectoryDescriptorCount = 128
  private static let baseExcludedDirectoryNames: Set<String> = [
    ".build",
    ".cache",
    ".git",
    ".next",
    "_site",
    "dist",
    "node_modules",
    "target",
  ]

  private struct State: Sendable {
    var isActive = false
    var activationGeneration: UInt64 = 0
    var rebuildScheduled = false
    var changeDeliveryScheduled = false
    var sources: [Int32: DispatchSourceFileSystemObject] = [:]
    var directorySourceDescriptors: Set<Int32> = []
    var cachedWatchedDirectoryCount = 0
    var fsEventStreamAddress: Int?
    var executionConfigurationSnapshot: ExecutionConfigurationSnapshot = .notApplicable
  }

  private struct CleanupResources {
    let sources: [DispatchSourceFileSystemObject]
    let streamAddress: Int?
  }

  private let rootPath: String
  private let siteKind: SiteKind?
  private let expectedExecutionManifestDigest: String?
  private let maximumDirectoryCount: Int
  private let excludedDirectoryNames: Set<String>
  private let onChange: @Sendable (LocalSitePreviewFileChange) -> Void
  private let queue: DispatchQueue
  private let state = OSAllocatedUnfairLock(initialState: State())

  public convenience init(
    rootPath: String,
    siteKind: SiteKind? = nil,
    maximumDirectoryCount: Int = 128,
    expectedExecutionManifestDigest: String? = nil,
    onChange: @escaping @Sendable () -> Void
  ) {
    self.init(
      rootPath: rootPath,
      siteKind: siteKind,
      maximumDirectoryCount: maximumDirectoryCount,
      expectedExecutionManifestDigest: expectedExecutionManifestDigest
    ) { _ in onChange() }
  }

  public init(
    rootPath: String,
    siteKind: SiteKind? = nil,
    maximumDirectoryCount: Int = 128,
    expectedExecutionManifestDigest: String? = nil,
    onChange: @escaping @Sendable (LocalSitePreviewFileChange) -> Void
  ) {
    self.rootPath =
      URL(fileURLWithPath: rootPath, isDirectory: true)
      .standardizedFileURL
      .resolvingSymlinksInPath()
      .path
    self.maximumDirectoryCount = min(
      max(1, maximumDirectoryCount),
      Self.maximumWatchedDirectoryDescriptorCount
    )
    self.siteKind = siteKind
    self.expectedExecutionManifestDigest = expectedExecutionManifestDigest
    self.excludedDirectoryNames = Self.baseExcludedDirectoryNames
      .union(siteKind.map { Self.generatedDirectoryNames(for: $0) } ?? [])
    self.onChange = onChange
    queue = DispatchQueue(
      label: "com.jinfang.PersonalSitePublisherMac.local-preview-file-watcher",
      qos: .utility
    )
  }

  deinit {
    let cleanup = state.withLock { current -> CleanupResources in
      current.isActive = false
      current.activationGeneration &+= 1
      let activeSources = Array(current.sources.values)
      current.sources.removeAll()
      current.directorySourceDescriptors.removeAll()
      current.cachedWatchedDirectoryCount = 0
      let streamAddress = current.fsEventStreamAddress
      current.fsEventStreamAddress = nil
      return CleanupResources(sources: activeSources, streamAddress: streamAddress)
    }
    queue.async {
      for source in cleanup.sources {
        source.cancel()
      }
      #if canImport(CoreServices)
        Self.releaseFSEventStream(address: cleanup.streamAddress)
      #endif
    }
  }

  public var watchedDirectoryCount: Int {
    state.withLock { $0.cachedWatchedDirectoryCount }
  }

  public func start() {
    let startedAt = Date()
    let generation: UInt64? = state.withLock { current in
      guard !current.isActive else { return nil }
      current.isActive = true
      current.activationGeneration &+= 1
      return current.activationGeneration
    }
    guard let generation else { return }
    queue.async { [weak self] in
      guard let self else { return }
      guard self.isActive(generation: generation) else { return }
      self.state.withLock {
        $0.executionConfigurationSnapshot = self.expectedExecutionConfigurationSnapshot
      }
      // Register directory sources before capturing the current manifest. A
      // change after registration is therefore either caught by the initial
      // comparison or by a queued file-system event.
      self.rebuildSources(generation: generation, startedAt: startedAt)
      guard self.isActive(generation: generation) else { return }
      let updatedSnapshot = self.captureExecutionConfigurationSnapshot()
      let configurationChanged = self.state.withLock { current -> Bool in
        let changed =
          self.expectedExecutionManifestDigest != nil
          && (updatedSnapshot.requiresInvalidation
            || updatedSnapshot != current.executionConfigurationSnapshot)
        current.executionConfigurationSnapshot = updatedSnapshot
        return changed
      }
      if configurationChanged {
        self.onChange(LocalSitePreviewFileChange(executionConfigurationChanged: true))
      }
    }
  }

  public func stop() {
    state.withLock { current in
      current.isActive = false
      current.activationGeneration &+= 1
    }
    queue.async { [weak self] in
      guard let self else { return }
      self.cancelSources()
      self.state.withLock { current in
        current.rebuildScheduled = false
        current.changeDeliveryScheduled = false
      }
    }
  }

  private func isActive(generation: UInt64) -> Bool {
    state.withLock { $0.isActive && $0.activationGeneration == generation }
  }

  private func rebuildSources(generation: UInt64, startedAt: Date) {
    guard isActive(generation: generation) else { return }
    cancelSources()
    #if canImport(CoreServices)
      installFSEventStream(generation: generation, startedAt: startedAt)
    #endif
    for directoryPath in directoryPaths() {
      installSource(at: directoryPath, isDirectory: true, generation: generation)
    }
    state.withLock { current in
      current.cachedWatchedDirectoryCount = current.directorySourceDescriptors.count
    }
    guard let siteKind else { return }
    let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
    for relativePath in LocalSitePreviewExecutionFingerprint.manifestRelativePaths(for: siteKind) {
      installSource(
        at: rootURL.appendingPathComponent(relativePath, isDirectory: false).path,
        isDirectory: false,
        generation: generation
      )
    }
  }

  private func installSource(
    at path: String,
    isDirectory: Bool,
    generation: UInt64
  ) {
    guard let descriptor = openFileSystemObject(at: path) else { return }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor,
      eventMask: [.write, .extend, .attrib, .link, .rename, .delete, .revoke],
      queue: queue
    )
    source.setEventHandler { [weak self, weak source] in
      guard let self, let source else { return }
      self.handle(event: source.data, generation: generation)
    }
    source.setCancelHandler {
      close(descriptor)
    }
    let installed = state.withLock { current -> Bool in
      guard current.isActive && current.activationGeneration == generation else {
        return false
      }
      current.sources[descriptor] = source
      if isDirectory {
        current.directorySourceDescriptors.insert(descriptor)
      }
      return true
    }
    if !installed {
      source.cancel()
    }
    // A rejected source still needs activation so its cancel handler can close the descriptor.
    source.activate()
  }

  private func handle(event: DispatchSource.FileSystemEvent, generation: UInt64) {
    guard isActive(generation: generation) else { return }
    scheduleChangeDelivery(generation: generation)
    let topologyChanged = event.intersection([.link, .rename, .delete, .revoke]) != []
    guard topologyChanged else { return }
    let shouldSchedule = state.withLock { current -> Bool in
      guard current.isActive, current.activationGeneration == generation, !current.rebuildScheduled
      else {
        return false
      }
      current.rebuildScheduled = true
      return true
    }
    guard shouldSchedule else { return }
    queue.asyncAfter(deadline: .now() + .milliseconds(180)) { [weak self] in
      guard let self else { return }
      guard self.isActive(generation: generation) else { return }
      self.state.withLock { $0.rebuildScheduled = false }
      self.rebuildSources(generation: generation, startedAt: Date())
    }
  }

  /// File descriptors report directory-level events, not stable child paths.
  /// Hash the tiny manifest set once per coalesced batch to classify a change
  /// without re-validating the complete execution plan on the MainActor.
  private func scheduleChangeDelivery(generation: UInt64) {
    let shouldSchedule = state.withLock { current -> Bool in
      guard current.isActive, current.activationGeneration == generation,
        !current.changeDeliveryScheduled
      else {
        return false
      }
      current.changeDeliveryScheduled = true
      return true
    }
    guard shouldSchedule else { return }
    queue.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
      guard let self else { return }
      guard self.isActive(generation: generation) else { return }
      self.state.withLock { $0.changeDeliveryScheduled = false }
      let updatedSnapshot = self.captureExecutionConfigurationSnapshot()
      let configurationChanged = self.state.withLock { current -> Bool in
        let changed =
          updatedSnapshot.requiresInvalidation
          || updatedSnapshot != current.executionConfigurationSnapshot
        current.executionConfigurationSnapshot = updatedSnapshot
        return changed
      }
      self.onChange(
        LocalSitePreviewFileChange(
          executionConfigurationChanged: configurationChanged
        )
      )
    }
  }

  private func captureExecutionConfigurationSnapshot() -> ExecutionConfigurationSnapshot {
    guard let siteKind else { return .notApplicable }
    do {
      return .digest(
        try LocalSitePreviewExecutionFingerprint.manifestDigest(
          rootPath: rootPath,
          siteKind: siteKind
        )
      )
    } catch {
      // A manifest that becomes unreadable must conservatively invalidate the
      // authorized execution plan instead of being treated as ordinary content.
      return .unreadable
    }
  }

  private var expectedExecutionConfigurationSnapshot: ExecutionConfigurationSnapshot {
    expectedExecutionManifestDigest.map(ExecutionConfigurationSnapshot.digest)
      ?? .notApplicable
  }

  private func cancelSources() {
    let cleanup = state.withLock { current -> CleanupResources in
      let activeSources = Array(current.sources.values)
      current.sources.removeAll()
      current.directorySourceDescriptors.removeAll()
      current.cachedWatchedDirectoryCount = 0
      let streamAddress = current.fsEventStreamAddress
      current.fsEventStreamAddress = nil
      return CleanupResources(sources: activeSources, streamAddress: streamAddress)
    }
    for source in cleanup.sources {
      source.cancel()
    }
    #if canImport(CoreServices)
      Self.releaseFSEventStream(address: cleanup.streamAddress)
    #endif
  }

  #if canImport(CoreServices)
    private static func releaseFSEventStream(address: Int?) {
      guard let address, let pointer = UnsafeMutableRawPointer(bitPattern: address) else {
        return
      }
      let stream = FSEventStreamRef(pointer)
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
    }

    private func installFSEventStream(generation: UInt64, startedAt: Date) {
      let hasExistingStream = state.withLock { $0.fsEventStreamAddress != nil }
      guard !hasExistingStream else { return }
      let box = FSEventWatcherBox(
        watcher: self,
        rootPath: rootPath,
        excludedDirectoryNames: excludedDirectoryNames,
        generation: generation,
        startedAt: startedAt
      )
      let retainedInfo = Unmanaged.passRetained(box).toOpaque()
      var context = FSEventStreamContext(
        version: 0,
        info: retainedInfo,
        retain: nil,
        release: { pointer in
          guard let pointer else { return }
          Unmanaged<FSEventWatcherBox>.fromOpaque(pointer).release()
        },
        copyDescription: nil
      )
      let paths = [rootPath] as CFArray
      let flags = FSEventStreamCreateFlags(
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
          | kFSEventStreamCreateFlagUseCFTypes
      )
      let stream = withExtendedLifetime(box) {
        FSEventStreamCreate(
          kCFAllocatorDefault,
          { _, clientCallBackInfo, numEvents, eventPaths, _, _ in
            guard let clientCallBackInfo, numEvents > 0 else { return }
            let box = Unmanaged<FSEventWatcherBox>.fromOpaque(clientCallBackInfo)
              .takeUnretainedValue()
            let pathsArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
            var relevant = false
            for index in 0..<CFArrayGetCount(pathsArray) {
              guard let raw = CFArrayGetValueAtIndex(pathsArray, index) else { continue }
              let cfPath = unsafeBitCast(raw, to: CFString.self)
              if box.shouldNotify(for: cfPath as String) {
                relevant = true
                break
              }
            }
            if relevant {
              box.watcher?.handleFSEvent(generation: box.generation)
            }
          },
          &context,
          paths,
          FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
          0.08,
          flags
        )
      }
      guard let stream else {
        Unmanaged<FSEventWatcherBox>.fromOpaque(retainedInfo).release()
        return
      }
      FSEventStreamSetDispatchQueue(stream, queue)
      if FSEventStreamStart(stream) {
        let address = Int(bitPattern: UnsafeRawPointer(stream))
        let stored = state.withLock { current -> Bool in
          guard current.isActive && current.activationGeneration == generation else {
            return false
          }
          current.fsEventStreamAddress = address
          return true
        }
        if !stored {
          FSEventStreamStop(stream)
          FSEventStreamInvalidate(stream)
          FSEventStreamRelease(stream)
        }
      } else {
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
      }
    }

    private func handleFSEvent(generation: UInt64) {
      guard isActive(generation: generation) else { return }
      scheduleChangeDelivery(generation: generation)
    }
  #endif

  private func directoryPaths() -> [String] {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: rootPath, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      return []
    }

    var paths = [rootPath]
    guard
      let enumerator = FileManager.default.enumerator(
        at: URL(fileURLWithPath: rootPath, isDirectory: true),
        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsPackageDescendants]
      )
    else {
      return paths
    }

    while let item = enumerator.nextObject() as? URL {
      let itemPath = item.standardizedFileURL.path
      guard itemPath == rootPath || itemPath.hasPrefix(rootPath + "/") else {
        enumerator.skipDescendants()
        continue
      }
      let values: URLResourceValues
      do {
        values = try item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      } catch {
        continue
      }
      guard values.isDirectory == true else {
        continue
      }
      if values.isSymbolicLink == true || excludedDirectoryNames.contains(item.lastPathComponent) {
        enumerator.skipDescendants()
        continue
      }
      paths.append(itemPath)
      if paths.count >= maximumDirectoryCount {
        break
      }
    }
    return paths
  }

  private func openFileSystemObject(at path: String) -> Int32? {
    #if canImport(Darwin)
      let descriptor = open(path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
      return descriptor >= 0 ? descriptor : nil
    #else
      let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
      return descriptor >= 0 ? descriptor : nil
    #endif
  }

  private static func generatedDirectoryNames(for siteKind: SiteKind) -> Set<String> {
    switch siteKind {
    case .astro:
      return []
    case .vitePress, .docusaurus:
      return ["dist"]
    case .nextJS:
      return [".next", "out"]
    case .quartz:
      return [".quartz-cache", "public"]
    case .zola, .jinfang, .hugo, .hexo:
      return ["public"]
    case .jekyll, .foam, .mkDocs:
      return []
    }
  }
}

private enum ExecutionConfigurationSnapshot: Equatable {
  case notApplicable
  case digest(String)
  case unreadable

  var requiresInvalidation: Bool {
    self == .unreadable
  }
}

#if canImport(CoreServices)
  private final class FSEventWatcherBox {
    weak var watcher: LocalSitePreviewFileWatcher?
    let rootPath: String
    let excludedDirectoryNames: Set<String>
    let generation: UInt64
    let startedAtTimestamp: TimeInterval

    init(
      watcher: LocalSitePreviewFileWatcher,
      rootPath: String,
      excludedDirectoryNames: Set<String>,
      generation: UInt64,
      startedAt: Date
    ) {
      self.watcher = watcher
      self.rootPath = rootPath
      self.excludedDirectoryNames = excludedDirectoryNames
      self.generation = generation
      // Allow same-second mtime comparisons cleanly on filesystems with coarse mtimes,
      // while rejecting pre-start kernel events flushed after stop()/start().
      self.startedAtTimestamp = startedAt.timeIntervalSince1970
    }

    func shouldNotify(for rawPath: String) -> Bool {
      let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
      guard standardized == rootPath || standardized.hasPrefix(rootPath + "/") else {
        return false
      }
      if standardized != rootPath {
        let relative = String(standardized.dropFirst(rootPath.count + 1))
        let components = relative.split(separator: "/").map(String.init)
        guard !components.contains(where: { excludedDirectoryNames.contains($0) }) else {
          return false
        }
      }
      var probePath = standardized
      while true {
        var metadata = stat()
        if Darwin.lstat(probePath, &metadata) == 0 {
          if (metadata.st_mode & S_IFMT) == S_IFLNK {
            return false
          }
          let modifiedAt =
            TimeInterval(metadata.st_mtimespec.tv_sec)
            + TimeInterval(metadata.st_mtimespec.tv_nsec) / 1_000_000_000
          return modifiedAt >= startedAtTimestamp
        }
        if probePath == rootPath {
          return false
        }
        let parent = (probePath as NSString).deletingLastPathComponent
        if parent.isEmpty || parent == probePath {
          return false
        }
        probePath = parent
      }
    }
  }
#endif
