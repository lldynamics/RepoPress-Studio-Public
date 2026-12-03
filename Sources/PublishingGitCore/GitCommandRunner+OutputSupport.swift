import Foundation
import os

final class BoundedOutputCollector: Sendable {
  private struct State: Sendable {
    var standardOutput = Data()
    var standardError = Data()
    var didTruncate = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let limit: Int

  init(limit: Int) {
    self.limit = limit
  }

  func append(_ data: Data, to stream: GitOutputStream) {
    state.withLock { state in
      let retainedByteCount = state.standardOutput.count + state.standardError.count
      let remaining = max(0, limit - retainedByteCount)
      if remaining > 0 {
        switch stream {
        case .standardOutput:
          state.standardOutput.append(data.prefix(remaining))
        case .standardError:
          state.standardError.append(data.prefix(remaining))
        }
      }
      if data.count > remaining {
        state.didTruncate = true
      }
    }
  }

  func result() -> (standardOutput: String, standardError: String, didTruncate: Bool) {
    state.withLock { state in
      (
        Self.decodeUTF8(state.standardOutput, didTruncate: state.didTruncate),
        Self.decodeUTF8(state.standardError, didTruncate: state.didTruncate),
        state.didTruncate
      )
    }
  }

  static func decodeUTF8(_ data: Data, didTruncate: Bool) -> String {
    if let decoded = String(data: data, encoding: .utf8) {
      return decoded
    }
    guard didTruncate else {
      return ""
    }
    let trimmed = strippingIncompleteTrailingUTF8Sequence(from: data)
    return String(data: trimmed, encoding: .utf8) ?? ""
  }

  private static func strippingIncompleteTrailingUTF8Sequence(from data: Data) -> Data {
    guard !data.isEmpty else { return data }
    var end = data.count
    var continuationCount = 0
    while end > 0 && continuationCount < 3 && (data[end - 1] & 0xC0) == 0x80 {
      end -= 1
      continuationCount += 1
    }
    guard end > 0 else {
      return Data()
    }
    let leadByte = data[end - 1]
    let expectedLength: Int?
    if (leadByte & 0x80) == 0 {
      expectedLength = 1
    } else if (leadByte & 0xE0) == 0xC0 {
      expectedLength = 2
    } else if (leadByte & 0xF0) == 0xE0 {
      expectedLength = 3
    } else if (leadByte & 0xF8) == 0xF0 {
      expectedLength = 4
    } else {
      expectedLength = nil
    }
    guard let expectedLength else {
      return data.prefix(end - 1)
    }
    if expectedLength == 1 {
      return data.prefix(end)
    }
    let sequenceLength = 1 + continuationCount
    if sequenceLength < expectedLength {
      return data.prefix(end - 1)
    }
    return data
  }
}
