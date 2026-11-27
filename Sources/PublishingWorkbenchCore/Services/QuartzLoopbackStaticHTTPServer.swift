import Darwin
import Foundation
import Network
import os

/// Loopback-only read-only HTTP/1.1 static file server for Quartz 4 snapshots.
final class QuartzLoopbackStaticHTTPServer: Sendable {
  private static let maximumRequestHeaderBytes = 16 * 1_024
  private static let maximumActiveConnections = 64

  private struct State: Sendable {
    var listener: NWListener?
    var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    var boundPort: Int?
    var isStopped = false
  }

  private let publicRoot: URL
  private let probeToken: String
  private let startupTimeout: TimeInterval
  private let connectionIdleTimeout: TimeInterval
  private let peerCloseTimeout: TimeInterval
  private let queue = DispatchQueue(
    label: "PersonalSitePublisherMac.QuartzLoopbackHTTPServer",
    qos: .userInitiated
  )
  private let ioQueue = DispatchQueue(
    label: "PersonalSitePublisherMac.QuartzLoopbackHTTPServer.IO",
    qos: .userInitiated
  )
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(
    publicRoot: URL,
    probeToken: String,
    startupTimeout: TimeInterval = 5,
    connectionIdleTimeout: TimeInterval = 5,
    peerCloseTimeout: TimeInterval = 2
  ) {
    self.publicRoot = publicRoot.standardizedFileURL.resolvingSymlinksInPath()
    self.probeToken = probeToken
    self.startupTimeout = startupTimeout
    self.connectionIdleTimeout = connectionIdleTimeout
    self.peerCloseTimeout = peerCloseTimeout
  }

  deinit {
    stop()
  }

  func start(port: Int) throws {
    guard let nwPort = NWEndpoint.Port(rawValue: UInt16(exactly: port) ?? 0), port > 0 else {
      throw QuartzStaticPreviewError.invalidInputs("Quartz preview port is out of range")
    }
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)

    let listener = try NWListener(using: parameters)
    let readySemaphore = DispatchSemaphore(value: 0)
    let startupFailure = OSAllocatedUnfairLock<Error?>(initialState: nil)
    let signaled = OSAllocatedUnfairLock(initialState: false)

    let finishStartup: @Sendable (Error?) -> Void = { error in
      let shouldSignal = signaled.withLock { alreadySignaled -> Bool in
        guard !alreadySignaled else { return false }
        alreadySignaled = true
        return true
      }
      guard shouldSignal else { return }
      if let error {
        startupFailure.withLock { $0 = error }
      }
      readySemaphore.signal()
    }

    listener.stateUpdateHandler = { [weak self] newState in
      switch newState {
      case .ready:
        finishStartup(nil)
      case .failed(let error):
        self?.stop()
        finishStartup(error)
      case .cancelled:
        finishStartup(QuartzStaticPreviewError.cancelled)
      default:
        break
      }
    }
    listener.newConnectionHandler = { [weak self] connection in
      self?.accept(connection)
    }

    let installed = state.withLock { current -> Bool in
      guard !current.isStopped else { return false }
      current.listener = listener
      current.boundPort = port
      return true
    }
    guard installed else {
      listener.cancel()
      throw QuartzStaticPreviewError.cancelled
    }

    listener.start(queue: queue)
    let waitResult = readySemaphore.wait(timeout: .now() + startupTimeout)
    if waitResult == .timedOut {
      stop()
      throw QuartzStaticPreviewError.serverStartFailed(
        "Quartz loopback HTTP server timed out starting on 127.0.0.1:\(port)"
      )
    }
    if let error = startupFailure.withLock({ $0 }) {
      stop()
      throw QuartzStaticPreviewError.serverStartFailed(error.localizedDescription)
    }
  }

  func stop() {
    let toCancel = state.withLock { current -> (NWListener?, [NWConnection]) in
      current.isStopped = true
      let listener = current.listener
      current.listener = nil
      let connections = Array(current.activeConnections.values)
      current.activeConnections.removeAll()
      return (listener, connections)
    }
    toCancel.0?.stateUpdateHandler = nil
    toCancel.0?.newConnectionHandler = nil
    toCancel.0?.cancel()
    for connection in toCancel.1 {
      connection.cancel()
    }
  }

  func accept(_ connection: NWConnection) {
    let identifier = ObjectIdentifier(connection)
    let accepted = state.withLock { current -> Bool in
      guard !current.isStopped,
        current.activeConnections.count < Self.maximumActiveConnections
      else { return false }
      current.activeConnections[identifier] = connection
      return true
    }
    guard accepted else {
      connection.cancel()
      return
    }
    connection.stateUpdateHandler = { [weak self] newState in
      switch newState {
      case .failed, .cancelled:
        self?.removeConnection(identifier)
      default:
        break
      }
    }
    connection.start(queue: queue)
    receiveRequest(
      on: connection,
      identifier: identifier,
      buffer: Data(),
      deadline: Date().addingTimeInterval(connectionIdleTimeout)
    )
  }

  private func removeConnection(_ identifier: ObjectIdentifier) {
    _ = state.withLock { $0.activeConnections.removeValue(forKey: identifier) }
  }

  private func closeConnection(_ connection: NWConnection, identifier: ObjectIdentifier) {
    removeConnection(identifier)
    connection.cancel()
  }

  private func receiveRequest(
    on connection: NWConnection,
    identifier: ObjectIdentifier,
    buffer: Data,
    deadline: Date
  ) {
    let remaining = max(0, deadline.timeIntervalSinceNow)
    let completed = OSAllocatedUnfairLock(initialState: false)
    let timeoutTask = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(remaining))
      } catch {
        return
      }
      guard !completed.withLock({ $0 }) else { return }
      self?.closeConnection(connection, identifier: identifier)
    }
    connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) {
      [weak self] data, _, isComplete, error in
      completed.withLock { $0 = true }
      timeoutTask.cancel()
      guard let self else { return }
      guard error == nil else { return self.closeConnection(connection, identifier: identifier) }
      var accumulated = buffer
      if let data, !data.isEmpty {
        accumulated.append(data)
      }
      if accumulated.count > Self.maximumRequestHeaderBytes {
        self.sendPreparedResponse(
          PreparedResponse(
            head: Self.errorResponse(status: 431, reason: "Request Header Fields Too Large")
          ),
          on: connection,
          identifier: identifier
        )
        return
      }
      let headerEnd = Data("\r\n\r\n".utf8)
      if let range = accumulated.range(of: headerEnd) {
        let headerData = accumulated.subdata(in: accumulated.startIndex..<range.lowerBound)
        let expectedPort = self.state.withLock { $0.boundPort }
        self.ioQueue.async { [weak self] in
          guard let self else { return }
          let prepared = Self.prepareResponse(
            headerData: headerData,
            publicRoot: self.publicRoot,
            probeToken: self.probeToken,
            expectedPort: expectedPort
          )
          self.sendPreparedResponse(prepared, on: connection, identifier: identifier)
        }
        return
      }
      if isComplete {
        if accumulated.isEmpty {
          self.closeConnection(connection, identifier: identifier)
        } else {
          self.sendPreparedResponse(
            PreparedResponse(head: Self.errorResponse(status: 400, reason: "Bad Request")),
            on: connection,
            identifier: identifier
          )
        }
        return
      }
      self.receiveRequest(
        on: connection, identifier: identifier, buffer: accumulated, deadline: deadline)
    }
  }

  private func sendPreparedResponse(
    _ response: PreparedResponse,
    on connection: NWConnection,
    identifier: ObjectIdentifier
  ) {
    let descriptor = response.fileDescriptor
    connection.send(
      content: response.head,
      contentContext: descriptor == nil ? .finalMessage : .defaultMessage,
      isComplete: true,
      completion: .contentProcessed { [weak self] error in
        guard let self, error == nil else {
          if let descriptor { Darwin.close(descriptor) }
          self?.closeConnection(connection, identifier: identifier)
          return
        }
        if let descriptor {
          self.ioQueue.async {
            self.streamFileBody(
              descriptor: descriptor,
              remaining: response.expectedBodyBytes,
              on: connection,
              identifier: identifier
            )
          }
        } else {
          self.waitForPeerClose(on: connection, identifier: identifier)
        }
      }
    )
  }

  private static func abortStream(
    _ server: QuartzLoopbackStaticHTTPServer?,
    _ fd: Int32,
    _ connection: NWConnection,
    _ id: ObjectIdentifier
  ) {
    Darwin.close(fd)
    server?.closeConnection(connection, identifier: id)
  }

  private func streamFileBody(
    descriptor: Int32,
    remaining: Int,
    on connection: NWConnection,
    identifier: ObjectIdentifier
  ) {
    var buffer = [UInt8](repeating: 0, count: min(64 * 1_024, max(1, remaining)))
    var bytesRead = 0
    repeat {
      bytesRead = Darwin.read(descriptor, &buffer, buffer.count)
    } while bytesRead < 0 && errno == EINTR
    guard bytesRead > 0 else { return Self.abortStream(self, descriptor, connection, identifier) }
    let chunk = Data(buffer.prefix(bytesRead))
    let nextRemaining = remaining - bytesRead
    connection.send(
      content: chunk,
      contentContext: nextRemaining == 0 ? .finalMessage : .defaultMessage,
      isComplete: true,
      completion: .contentProcessed { [weak self] error in
        guard let server = self, error == nil else {
          return Self.abortStream(self, descriptor, connection, identifier)
        }
        if nextRemaining == 0 {
          Darwin.close(descriptor)
          server.waitForPeerClose(on: connection, identifier: identifier)
        } else {
          server.ioQueue.async {
            server.streamFileBody(
              descriptor: descriptor,
              remaining: nextRemaining,
              on: connection,
              identifier: identifier
            )
          }
        }
      }
    )
  }

  private func waitForPeerClose(on connection: NWConnection, identifier: ObjectIdentifier) {
    let completed = OSAllocatedUnfairLock(initialState: false)
    let peerTimeout = peerCloseTimeout
    let timeoutTask = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(peerTimeout))
      } catch {
        return
      }
      guard !completed.withLock({ $0 }) else { return }
      self?.closeConnection(connection, identifier: identifier)
    }
    connection.receive(minimumIncompleteLength: 1, maximumLength: 256) {
      [weak self] _, _, _, _ in
      completed.withLock { $0 = true }
      timeoutTask.cancel()
      guard let self else { return }
      self.closeConnection(connection, identifier: identifier)
    }
  }
}
