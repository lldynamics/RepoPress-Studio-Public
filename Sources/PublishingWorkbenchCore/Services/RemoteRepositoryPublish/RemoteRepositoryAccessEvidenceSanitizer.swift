import Foundation
import PublishingCoreSupport

enum RemoteRepositoryAccessEvidenceSanitizer {
  // Diagnostic headers are not free-form text. Unrecognized scopes are omitted;
  // write authorization continues to depend on the provider's permission fields.
  // https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/scopes-for-oauth-apps
  private static let githubScopes: Set<String> = [
    "repo", "repo:status", "repo_deployment", "public_repo", "repo:invite", "security_events",
    "admin:repo_hook", "write:repo_hook", "read:repo_hook", "admin:org", "write:org", "read:org",
    "admin:public_key", "write:public_key", "read:public_key", "admin:org_hook", "gist",
    "notifications", "user", "read:user", "user:email", "user:follow", "project", "read:project",
    "delete_repo", "write:packages", "read:packages", "delete:packages", "admin:gpg_key",
    "write:gpg_key", "read:gpg_key", "codespace", "workflow", "read:audit_log", "offline_access",
  ]

  static func scopes(_ value: String?) -> String? {
    guard let value, value.utf8.count <= 4_096 else { return nil }
    var seen = Set<String>()
    let scopes = value.split(separator: ",", omittingEmptySubsequences: true)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { githubScopes.contains($0) && seen.insert($0).inserted }
    return scopes.isEmpty ? nil : scopes.joined(separator: ", ")
  }

  static func sanitize(
    _ check: inout RemoteRepositoryAccessCheck, token: String, requestedRepositoryName: String
  ) {
    let base64 = Data(token.utf8).base64EncodedString()
    let base64URL = base64.replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
    let sensitiveForms = Set([
      token, base64, base64.replacingOccurrences(of: "=", with: ""),
      base64URL, base64URL.replacingOccurrences(of: "=", with: ""),
    ]).filter { !$0.isEmpty }

    func clean(_ value: String) -> String {
      // Do not retain an incomplete inspection of oversized remote metadata.
      guard value.utf8.count <= 4_096 else { return "[REDACTED]" }
      var inspected = value
      while true {
        if sensitiveForms.contains(where: { inspected.contains($0) }) {
          return "[REDACTED]"
        }
        let decoded = decodingPercentEscapes(in: inspected)
        guard decoded != inspected else { break }
        inspected = decoded
      }
      // Decoding is only for detection: preserve legitimate repository identity
      // and branch spelling, including literal percent escapes.
      return HTTPErrorResponseSanitizer.sanitize(text: value, sensitiveValues: [token])
    }
    if check.repositoryName == requestedRepositoryName {
      // This exact identity already exists in the configured profile. Preserve
      // its existing raw-token handling; encoded collisions must not break the
      // publish/preview identity comparison. Never substitute it for a mismatch.
      check.repositoryName = HTTPErrorResponseSanitizer.sanitize(
        text: check.repositoryName.replacingOccurrences(of: token, with: "[REDACTED]"),
        sensitiveValues: [token])
    } else {
      check.repositoryName = clean(check.repositoryName)
    }
    check.defaultBranch = check.defaultBranch.map(clean)
    check.permissionSummary = clean(check.permissionSummary)
    check.tokenScopeSummary = check.tokenScopeSummary.map(clean)
  }

  private static func decodingPercentEscapes(in value: String) -> String {
    let bytes = Array(value.utf8)
    var decoded: [UInt8] = []
    var index = 0
    while index < bytes.count {
      if bytes[index] == 0x25, index + 2 < bytes.count,
        let high = hexDigit(bytes[index + 1]), let low = hexDigit(bytes[index + 2])
      {
        decoded.append(high * 16 + low)
        index += 3
      } else {
        // A malformed neighboring escape must not hide a valid encoded token.
        decoded.append(bytes[index])
        index += 1
      }
    }
    // Each successful escape consumes three bytes and emits one; with the
    // bounded input above, repeated decoding also handles nested escapes.
    return String(decoding: decoded, as: UTF8.self)
  }

  private static func hexDigit(_ byte: UInt8) -> UInt8? {
    switch byte {
    case 48...57: return byte - 48
    case 65...70: return byte - 55
    case 97...102: return byte - 87
    default: return nil
    }
  }
}
