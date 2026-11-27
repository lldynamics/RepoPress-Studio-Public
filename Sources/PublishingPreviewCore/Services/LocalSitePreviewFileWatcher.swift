import Foundation
import PublishingDomainContracts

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
public final class LocalSitePreviewFileWatcher: @unchecked Sendable {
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

  private let rootPath: String
  private let siteKind: SiteKind?
  private let expectedExecutionManifestDigest: String?
  private let maximumDirectoryCount: Int
  private let excludedDirectoryNames: Set<String>
  private let onChange: @Sendable (LocalSitePreviewFileChange) -> Void
  private let queue: DispatchQueue
  private let stateLock = NSLock()
  private var isActive = false
  private var activationGeneration: UInt64 = 0
  private var rebuildScheduled = false
  private var changeDeliveryScheduled = false
  private var sources: [Int32: DispatchSourceFileSystemObject] = [:]
  private var directorySourceDescriptors: Set<Int32> = []
  private var cachedWatchedDirectoryCount = 0
  #if canImport(CoreServices)
    private var fsEventStream: FSEventStreamRef?
  #endif
  private var executionConfigurationSnapshot: ExecutionConfigurationSnapshot

  public convenience init(
    rootPath: String,
    siteKind: SiteKind? = nil,
    maximumDirectoryCount: Int = 512,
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
    maximumDirectoryCount: Int = 512,
    expectedExecutionManifestDigest: String? = nil,
    onChange: @escaping @Sendable (LocalSitePreviewFileChange) -> Void
  ) {
    self.rootPath =
      URL(fileURLWithPath: rootPath, isDirectory: true)
      .standardizedFileURL
      .resolvingSymlinksInPath()
      .path
    self.maximumDirectoryCount = max(1, maximumDirectoryCount)
    self.siteKind = siteKind
    self.expectedExecutionManifestDigest = expectedExecutionManifestDigest
    self.excludedDirectoryNames = Self.baseExcludedDirectoryNames
      .union(siteKind.map { Self.generatedDirectoryNames(for: $0) } ?? [])
    self.onChange = onChange
    executionConfigurationSnapshot = .notApplicable
    queue = DispatchQueue(
      label: "com.jinfang.PersonalSitePublisherMac.local-preview-file-watcher",
      qos: .utility
    )
  }

  deinit {
    let currentSources = sources.values
    sources.removeAll()
    directorySourceDescriptors.removeAll()
    for source in currentSources {
      source.cancel()
    }
    #if canImport(CoreServices)
      if let stream = fsEventStream {
        fsEventStream = nil
        let rawStream = Int(bitPattern: UnsafeRawPointer(stream))
        queue.async {
          guard let pointer = UnsafeMutableRawPointer(bitPattern: rawStream) else { return }
          let stream = FSEventStreamRef(pointer)
          FSEventStreamStop(stream)
          FSEventStreamInvalidate(stream)
          FSEventStreamRelease(stream)
        }
      }
    #endif
  }

  public var watchedDirectoryCount: Int {
    stateLock.lock()
    defer { stateLock.unlock() }
    return cachedWatchedDirectoryCount
  }

  public func start() {
    let startedAt = Date()
    stateLock.lock()
    guard !isActive else {
      stateLock.unlock()
      return
    }
    isActive = true
    activationGeneration &+= 1
    let generation = activationGeneration
    stateLock.unlock()
    queue.async { [weak self] in
      guard let self else { return }
      guard self.isActive(generation: generation) else { return }
      self.executionConfigurationSnapshot = self.expectedExecutionConfigurationSnapshot
      // Register directory sources before capturing the current manifest. A
      // change after registration is therefore either caught by the initial
      // comparison or by a queued file-system event.
      self.rebuildSources(generation: generation, startedAt: startedAt)
      guard self.isActive(generation: generation) else { return }
      let updatedSnapshot = self.captureExecutionConfigurationSnapshot()
      let configurationChanged =
        self.expectedExecutionManifestDigest != nil
        && (updatedSnapshot.requiresInvalidation
          || updatedSnapshot != self.executionConfigurationSnapshot)
      self.executionConfigurationSnapshot = updatedSnapshot
      if configurationChanged {
        self.onChange(LocalSitePreviewFileChange(executionConfigurationChanged: true))
      }
    }
  }

  public func stop() {
    stateLock.lock()
    isActive = false
    activationGeneration &+= 1
    stateLock.unlock()
    queue.async { [weak self] in
      guard let self else { return }
      self.cancelSources()
      self.rebuildScheduled = false
      self.changeDeliveryScheduled = false
    }
  }

  private func isActive(generation: UInt64) -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return isActive && activationGeneration == generation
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
    stateLock.lock()
    cachedWatchedDirectoryCount = directorySourceDescriptors.count
    stateLock.unlock()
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
    sources[descriptor] = source
    if isDirectory {
      directorySourceDescriptors.insert(descriptor)
    }
    source.resume()
  }

  private func handle(event: DispatchSource.FileSystemEvent, generation: UInt64) {
    guard isActive(generation: generation) else { return }
    scheduleChangeDelivery(generation: generation)
    let topologyChanged = event.intersection([.link, .rename, .delete, .revoke]) != []
    guard topologyChanged else { return }
    guard !rebuildScheduled else { return }
    rebuildScheduled = true
    queue.asyncAfter(deadline: .now() + .milliseconds(180)) { [weak self] in
      guard let self else { return }
      guard self.isActive(generation: generation) else { return }
      self.rebuildScheduled = false
      self.rebuildSources(generation: generation, startedAt: Date())
    }
  }

  /// File descriptors report directory-level events, not stable child paths.
  /// Hash the tiny manifest set once per coalesced batch to classify a change
  /// without re-validating the complete execution plan on the MainActor.
  private func scheduleChangeDelivery(generation: UInt64) {
    guard !changeDeliveryScheduled else { return }
    changeDeliveryScheduled = true
    queue.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
      guard let self else { return }
      guard self.isActive(generation: generation) else { return }
      self.changeDeliveryScheduled = false
      let updatedSnapshot = self.captureExecutionConfigurationSnapshot()
      let configurationChanged =
        updatedSnapshot.requiresInvalidation
        || updatedSnapshot != self.executionConfigurationSnapshot
      self.executionConfigurationSnapshot = updatedSnapshot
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
    let currentSources = sources.values
    sources.removeAll()
    directorySourceDescriptors.removeAll()
    stateLock.lock()
    cachedWatchedDirectoryCount = 0
    stateLock.unlock()
    for source in currentSources {
      source.cancel()
    }
    #if canImport(CoreServices)
      if let stream = fsEventStream {
        fsEventStream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
      }
    #endif
  }

  #if canImport(CoreServices)
    private func installFSEventStream(generation: UInt64, startedAt: Date) {
      guard fsEventStream == nil else { return }
      let box = FSEventWatcherBox(
        watcher: self,
        rootPath: rootPath,
        excludedDirectoryNames: excludedDirectoryNames,
        generation: generation,
        startedAt: startedAt
      )
      var context = FSEventStreamContext(
        version: 0,
        info: Unmanaged.passRetained(box).toOpaque(),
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
        Unmanaged<FSEventWatcherBox>.fromOpaque(context.info!).release()
        return
      }
      FSEventStreamSetDispatchQueue(stream, queue)
      if FSEventStreamStart(stream) {
        fsEventStream = stream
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
      guard let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
        values.isDirectory == true
      else {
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
