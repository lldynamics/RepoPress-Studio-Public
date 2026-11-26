import Foundation

package enum HTTPResponseLimitError: Error, Equatable, LocalizedError, Sendable {
  case invalidLimit
  case responseTooLarge(maximumByteCount: Int)

  package var errorDescription: String? {
    switch self {
    case .invalidLimit:
      return CoreL10n.text("网络响应上限必须大于 0。")
    case .responseTooLarge(let maximumByteCount):
      return CoreL10n.format("远端响应超过允许的 %@ 字节，已停止读取。", String(maximumByteCount))
    }
  }

  package var maximumByteCount: Int {
    switch self {
    case .invalidLimit:
      return 0
    case .responseTooLarge(let maximumByteCount):
      return maximumByteCount
    }
  }
}

package enum BoundedHTTPResponseLoader {
  package static func data(
    for request: URLRequest,
    using session: URLSession,
    maximumByteCount: Int
  ) async throws -> (Data, URLResponse) {
    guard maximumByteCount > 0 else {
      throw HTTPResponseLimitError.invalidLimit
    }
    let (bytes, response) = try await session.bytes(for: request)
    try validateExpectedLength(response, maximumByteCount: maximumByteCount)

    var data = Data()
    if response.expectedContentLength > 0 {
      data.reserveCapacity(min(Int(response.expectedContentLength), maximumByteCount))
    }
    for try await byte in bytes {
      try Task.checkCancellation()
      guard data.count < maximumByteCount else {
        throw HTTPResponseLimitError.responseTooLarge(maximumByteCount: maximumByteCount)
      }
      data.append(byte)
    }
    return (data, response)
  }

  package static func validate(
    _ data: Data,
    response: URLResponse,
    maximumByteCount: Int
  ) throws {
    guard maximumByteCount > 0 else {
      throw HTTPResponseLimitError.invalidLimit
    }
    try validateExpectedLength(response, maximumByteCount: maximumByteCount)
    guard data.count <= maximumByteCount else {
      throw HTTPResponseLimitError.responseTooLarge(maximumByteCount: maximumByteCount)
    }
  }

  package static func validateExpectedLength(
    _ response: URLResponse,
    maximumByteCount: Int
  ) throws {
    let expectedLength = response.expectedContentLength
    guard
      expectedLength == NSURLSessionTransferSizeUnknown
        || expectedLength <= Int64(maximumByteCount)
    else {
      throw HTTPResponseLimitError.responseTooLarge(maximumByteCount: maximumByteCount)
    }
  }
}
