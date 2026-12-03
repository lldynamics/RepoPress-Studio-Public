@preconcurrency import AVFoundation
import Foundation
import PublishingKnowledgeCore
import UniformTypeIdentifiers
import os

/// AVFoundation uses a custom scheme so each HTTP request passes through the
/// address-bound RSS transport, including redirects and seeks.
final class RSSAudioEnclosureRedirectResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
  private static let proxiedHTTPSScheme = "repopress-https"
  private static let proxiedHTTPScheme = "repopress-http"

  private enum LoadComplete: Error { case requestedBytesDelivered }

  private struct Load: Sendable {
    let request: AVAssetResourceLoadingRequest
    let start: Int64
    let end: Int64?
    let hasDataRequest: Bool

    init(_ request: AVAssetResourceLoadingRequest) {
      self.request = request
      self.start = request.dataRequest?.currentOffset ?? 0
      self.hasDataRequest = request.dataRequest != nil
      if let data = request.dataRequest, !data.requestsAllDataToEndOfResource {
        let limit = data.requestedOffset.addingReportingOverflow(Int64(data.requestedLength))
        self.end = limit.overflow ? nil : limit.partialValue
      } else {
        self.end = nil
      }
    }

    func accept(_ response: HTTPURLResponse) throws {
      if response.statusCode == 206 {
        guard let range = response.value(forHTTPHeaderField: "Content-Range"),
          range.hasPrefix("bytes "),
          let separator = range.firstIndex(of: "-"),
          Int64(range[range.index(range.startIndex, offsetBy: 6)..<separator]) == start
        else { throw RSSReaderError.invalidHTTPResponse }
      } else {
        guard response.statusCode == 200, start == 0
        else { throw RSSReaderError.invalidHTTPResponse }
      }

      if let contentInfo = request.contentInformationRequest {
        if let mimeType = response.mimeType, let contentType = UTType(mimeType: mimeType) {
          contentInfo.contentType = contentType.identifier
        }
        if let length = RSSAudioEnclosureRedirectResourceLoader.resolvedContentLength(
          from: response)
        {
          contentInfo.contentLength = length
        }
        let acceptRanges =
          response.value(forHTTPHeaderField: "Accept-Ranges")?
          .lowercased().contains("bytes") == true
        contentInfo.isByteRangeAccessSupported = response.statusCode == 206 || acceptRanges
      }
      guard hasDataRequest else { throw LoadComplete.requestedBytesDelivered }
    }

    func receive(_ bytes: Data) throws {
      guard let data = request.dataRequest else { throw LoadComplete.requestedBytesDelivered }
      if let end {
        let remaining = max(0, end - data.currentOffset)
        let count = Int(min(Int64(bytes.count), remaining))
        if count > 0 { data.respond(with: Data(bytes.prefix(count))) }
        if Int64(count) == remaining { throw LoadComplete.requestedBytesDelivered }
      } else {
        data.respond(with: bytes)
      }
    }
  }

  private struct State: Sendable {
    var isInvalidated = false
    var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
  }

  let queue = DispatchQueue(label: "com.jinfang.repopress.audio-redirect-loader")
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let allowsPrivateNetworkAccess: Bool
  private let resolver: RSSAudioEnclosureURLPolicy.AddressResolver?

  init(
    allowsPrivateNetworkAccess: Bool,
    resolver: RSSAudioEnclosureURLPolicy.AddressResolver?
  ) {
    self.allowsPrivateNetworkAccess = allowsPrivateNetworkAccess
    self.resolver = resolver
    super.init()
  }

  deinit { invalidate() }

  static func proxiedAssetURL(for url: URL) -> URL? {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased(),
      scheme == "http" || scheme == "https"
    else { return nil }
    components.scheme = scheme == "https" ? proxiedHTTPSScheme : proxiedHTTPScheme
    return components.url
  }

  static func originalURL(fromProxiedURL url: URL) -> URL? {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    switch components.scheme?.lowercased() {
    case proxiedHTTPSScheme: components.scheme = "https"
    case proxiedHTTPScheme: components.scheme = "http"
    default: return nil
    }
    return components.url
  }

  func invalidate() {
    let pending = state.withLock {
      $0.isInvalidated = true
      let tasks = Array($0.tasks.values)
      $0.tasks.removeAll()
      return tasks
    }
    for task in pending { task.cancel() }
  }

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader,
    shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
  ) -> Bool {
    guard let proxiedURL = loadingRequest.request.url,
      let originalURL = Self.originalURL(fromProxiedURL: proxiedURL)
    else { return false }

    let load = Load(loadingRequest)
    guard load.start >= 0, load.end.map({ $0 > load.start }) ?? true else {
      loadingRequest.finishLoading(with: RSSReaderError.invalidHTTPResponse)
      return true
    }
    var request = URLRequest(url: originalURL, timeoutInterval: 30)
    if !load.hasDataRequest {
      request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
    } else if let end = load.end {
      request.setValue("bytes=\(load.start)-\(end - 1)", forHTTPHeaderField: "Range")
    } else if load.start > 0 {
      request.setValue("bytes=\(load.start)-", forHTTPHeaderField: "Range")
    }

    let id = ObjectIdentifier(loadingRequest)
    let resolver = resolver
    let permitsPrivate = allowsPrivateNetworkAccess
    let callbackQueue = queue
    let state = state
    let outbound = request
    let started = state.withLock { pending in
      guard !pending.isInvalidated else { return false }
      guard pending.tasks[id] == nil else { return true }
      pending.tasks[id] = Task.detached {
        let failure: (any Error)?
        do {
          try await RSSNetworkHTTPClient.streamAudio(
            outbound, allowsPrivateNetworkAccess: permitsPrivate, resolver: resolver,
            onResponse: { response in
              try callbackQueue.sync {
                guard state.withLock({ $0.tasks[id] != nil }) else { throw CancellationError() }
                try load.accept(response)
              }
            },
            onData: { data in
              try callbackQueue.sync {
                guard state.withLock({ $0.tasks[id] != nil }) else { throw CancellationError() }
                try load.receive(data)
              }
            })
          failure = nil
        } catch is LoadComplete {
          failure = nil
        } catch {
          failure = error
        }
        callbackQueue.async {
          let admitted = state.withLock { $0.tasks.removeValue(forKey: id) != nil }
          guard admitted else { return }
          if let failure {
            load.request.finishLoading(with: failure)
          } else {
            load.request.finishLoading()
          }
        }
      }
      return true
    }
    if !started { loadingRequest.finishLoading(with: URLError(.cancelled)) }
    return true
  }

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader,
    didCancel loadingRequest: AVAssetResourceLoadingRequest
  ) {
    let task = state.withLock { $0.tasks.removeValue(forKey: ObjectIdentifier(loadingRequest)) }
    task?.cancel()
  }

  private static func resolvedContentLength(from response: HTTPURLResponse) -> Int64? {
    if response.statusCode == 206,
      let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
      let slash = contentRange.lastIndex(of: "/")
    {
      return Int64(contentRange[contentRange.index(after: slash)...])
    }
    return response.expectedContentLength > 0 ? response.expectedContentLength : nil
  }
}
