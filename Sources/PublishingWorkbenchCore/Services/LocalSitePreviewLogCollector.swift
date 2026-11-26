import Foundation
import PublishingPreviewCore
import os

public struct LocalSitePreviewRuntimeStatus: Codable, Hashable, Sendable {
  public var isRunning: Bool
  public var isReachable: Bool
  public var processIdentifier: Int32?
  public var previewURL: URL?
  public var message: String
  public var startedAt: Date?
  public var recentLogLines: [String]
  public var diagnostics: [LocalSitePreviewRuntimeDiagnostic]

  public init(
    isRunning: Bool,
    isReachable: Bool = false,
    processIdentifier: Int32? = nil,
    previewURL: URL? = nil,
    message: String,
    startedAt: Date? = nil,
    recentLogLines: [String] = [],
    diagnostics: [LocalSitePreviewRuntimeDiagnostic] = []
  ) {
    self.isRunning = isRunning
    self.isReachable = isReachable
    self.processIdentifier = processIdentifier
    self.previewURL = previewURL
    self.message = message
    self.startedAt = startedAt
    self.recentLogLines = recentLogLines
    self.diagnostics = diagnostics
  }

  private enum CodingKeys: String, CodingKey {
    case isRunning
    case isReachable
    case processIdentifier
    case previewURL
    case message
    case startedAt
    case recentLogLines
    case diagnostics
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    isRunning = try container.decode(Bool.self, forKey: .isRunning)
    isReachable = try container.decodeIfPresent(Bool.self, forKey: .isReachable) ?? false
    processIdentifier = try container.decodeIfPresent(Int32.self, forKey: .processIdentifier)
    previewURL = try container.decodeIfPresent(URL.self, forKey: .previewURL)
    message = try container.decode(String.self, forKey: .message)
    startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
    recentLogLines = try container.decodeIfPresent([String].self, forKey: .recentLogLines) ?? []
    diagnostics =
      try container.decodeIfPresent([LocalSitePreviewRuntimeDiagnostic].self, forKey: .diagnostics)
      ?? []
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(isRunning, forKey: .isRunning)
    try container.encode(isReachable, forKey: .isReachable)
    try container.encodeIfPresent(processIdentifier, forKey: .processIdentifier)
    try container.encodeIfPresent(previewURL, forKey: .previewURL)
    try container.encode(message, forKey: .message)
    try container.encodeIfPresent(startedAt, forKey: .startedAt)
    try container.encode(recentLogLines, forKey: .recentLogLines)
    try container.encode(diagnostics, forKey: .diagnostics)
  }

  public static let stopped = LocalSitePreviewRuntimeStatus(
    isRunning: false,
    message: "本地预览未启动。"
  )
}

final class LocalSitePreviewLogCollector: Sendable {
  private static let maximumLineBytes = 4_096
  enum Stream: Sendable {
    case standardOutput
    case standardError
  }

  private struct State: Sendable {
    var recentLogLines: [String] = []
    var pendingOutputData = Data()
    var pendingErrorData = Data()
  }

  private let maximumLineCount: Int
  private let state: OSAllocatedUnfairLock<State>

  init(maximumLineCount: Int) {
    self.maximumLineCount = maximumLineCount
    self.state = OSAllocatedUnfairLock(initialState: State())
  }

  func append(_ data: Data, stream: Stream = .standardOutput) {
    state.withLock { state in
      var pendingData =
        stream == .standardOutput
        ? state.pendingOutputData
        : state.pendingErrorData
      pendingData.append(data)

      while let newlineIndex = pendingData.firstIndex(of: 0x0A) {
        var lineData = pendingData.prefix(upTo: newlineIndex)
        pendingData.removeSubrange(...newlineIndex)
        if lineData.last == 0x0D {
          lineData.removeLast()
        }
        appendLine(
          String(decoding: lineData.prefix(Self.maximumLineBytes), as: UTF8.self),
          to: &state
        )
      }
      if pendingData.count > Self.maximumLineBytes {
        pendingData.removeAll(keepingCapacity: true)
      }
      if stream == .standardOutput {
        state.pendingOutputData = pendingData
      } else {
        state.pendingErrorData = pendingData
      }
    }
  }

  func reset() {
    state.withLock { state in
      state.recentLogLines = []
      state.pendingOutputData = Data()
      state.pendingErrorData = Data()
    }
  }

  func lines(includePendingLine: Bool = false) -> [String] {
    state.withLock { state in
      guard includePendingLine else { return state.recentLogLines }
      return state.recentLogLines
        + [state.pendingOutputData, state.pendingErrorData].compactMap { data in
          guard !data.isEmpty else { return nil }
          let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
          return line.isEmpty ? nil : line
        }
    }
  }

  private func appendLine(_ line: String, to state: inout State) {
    guard !line.isEmpty else { return }
    state.recentLogLines.append(line)
    if state.recentLogLines.count > maximumLineCount {
      state.recentLogLines.removeFirst(state.recentLogLines.count - maximumLineCount)
    }
  }
}
