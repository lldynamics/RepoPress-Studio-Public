import Foundation

/// Structured provider identifiers that can safely survive diagnostic redaction and truncation.
struct AIProviderHTTPErrorIdentifiers {
  private static let maximumByteCount = 64 * 1_024
  private static let quotaCodes: Set<String> = [
    "insufficient_quota", "quota_exceeded", "insufficient_balance",
  ]
  private static let parameterCodes: Set<String> = [
    "unsupported_parameter", "unsupported_value", "invalid_parameter",
  ]
  private static let parameters: Set<String> = [
    "max_tokens", "max_completion_tokens", "temperature",
  ]

  private let fields: [String: Any]

  init(data: Data) {
    guard data.count <= Self.maximumByteCount else {
      fields = [:]
      return
    }
    let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    fields = (root?["error"] as? [String: Any]) ?? [:]
  }

  init(body: String) {
    self.init(data: body.utf8.count <= Self.maximumByteCount ? Data(body.utf8) : Data())
  }

  var isQuotaFailure: Bool {
    quotaCode != nil
  }

  var parameterDetails: [String] {
    [parameterCode, parameter].compactMap { $0 }
  }

  func diagnosticBody(status: Int) -> String? {
    let identifiers: [String: String]
    switch status {
    case 429:
      guard let quotaCode else { return nil }
      identifiers = ["code": quotaCode]
    case 400, 405, 422:
      identifiers = ["code": parameterCode, "param": parameter].compactMapValues { $0 }
      guard !identifiers.isEmpty else { return nil }
    default:
      return nil
    }
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: ["error": identifiers], options: .sortedKeys)
    else {
      return nil
    }
    return String(decoding: data, as: UTF8.self)
  }

  private var quotaCode: String? {
    [fields["code"], fields["type"]].compactMap { ($0 as? String)?.lowercased() }
      .first { Self.quotaCodes.contains($0) }
  }

  private var parameterCode: String? {
    guard let code = fields["code"] as? String, Self.parameterCodes.contains(code) else {
      return nil
    }
    return code
  }

  private var parameter: String? {
    guard let parameter = fields["param"] as? String, Self.parameters.contains(parameter) else {
      return nil
    }
    return parameter
  }
}
