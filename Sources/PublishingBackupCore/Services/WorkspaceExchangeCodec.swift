import CryptoKit
import Foundation
import PublishingDomainContracts

public enum WorkspaceExchangeCodec {
  public static let fileExtension = "rpworkspaceexchange"
  public static let maximumPackageByteCount = 80 * 1_024 * 1_024
  public static let maximumAttachmentByteCount = 40 * 1_024 * 1_024
  public static let maximumProfileCount = 1_000
  public static let maximumDraftCount = 10_000
  public static let maximumAttachmentCount = 50_000
  private static let format = "com.repopress.workspace-exchange"

  public static func encode(
    _ payload: WorkspaceExchangePayload,
    createdAt: Date = Date(),
    version: Int = 1
  ) throws -> Data {
    guard (1...3).contains(version) else {
      throw WorkspaceExchangeError.unsupportedVersion(version)
    }
    try validate(payload, version: version)
    let payloadBytes = try encoder().encode(payload)
    let digest = sha256(payloadBytes)
    let manifest = WorkspaceExchangeManifest(
      version: version,
      createdAt: createdAt,
      payloadSHA256: digest,
      itemCounts: itemCounts(for: payload)
    )
    let data = try encoder().encode(WorkspaceExchangePackage(manifest: manifest, payload: payload))
    guard data.count <= maximumPackageByteCount else {
      throw WorkspaceExchangeError.payloadTooLarge
    }
    return data
  }

  public static func decode(_ data: Data) throws -> WorkspaceExchangePackage {
    guard data.count <= maximumPackageByteCount else {
      throw WorkspaceExchangeError.payloadTooLarge
    }
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw WorkspaceExchangeError.invalidFormat
    }
    try rejectNulls(root)
    try validateKeys(root, exactly: ["manifest", "payload"])
    guard let manifest = root["manifest"] as? [String: Any],
      let rawPayload = root["payload"] as? [String: Any]
    else { throw WorkspaceExchangeError.invalidFormat }
    try validateKeys(
      manifest, exactly: ["format", "version", "createdAt", "payloadSHA256", "itemCounts"])
    try validateKeys(rawPayload, exactly: ["profiles", "drafts"])
    guard let rawCounts = manifest["itemCounts"] as? [String: Any] else {
      throw WorkspaceExchangeError.invalidFormat
    }
    try validateKeys(rawCounts, exactly: ["profiles", "drafts", "attachments"])
    guard let version = manifest["version"] as? Int, (1...3).contains(version) else {
      throw WorkspaceExchangeError.unsupportedVersion((manifest["version"] as? Int) ?? 0)
    }
    try validateNestedKeys(payload: rawPayload, version: version)
    try validateDateStrings(in: manifest)
    if let drafts = rawPayload["drafts"] as? [[String: Any]] {
      for draft in drafts {
        let dates = draft.filter { ["date", "createdAt", "updatedAt"].contains($0.key) }
        try validateDateStrings(in: dates)
      }
    }

    let package: WorkspaceExchangePackage
    do { package = try decoder().decode(WorkspaceExchangePackage.self, from: data) } catch {
      throw WorkspaceExchangeError.invalidFormat
    }
    guard package.manifest.format == format else { throw WorkspaceExchangeError.invalidFormat }
    guard (1...3).contains(package.manifest.version) else {
      throw WorkspaceExchangeError.unsupportedVersion(package.manifest.version)
    }
    try validate(package.payload, version: package.manifest.version)
    guard package.manifest.itemCounts == itemCounts(for: package.payload) else {
      throw WorkspaceExchangeError.invalidFormat
    }
    let canonicalPayload = try encoder().encode(package.payload)
    guard package.manifest.payloadSHA256 == sha256(canonicalPayload) else {
      throw WorkspaceExchangeError.invalidPayloadHash
    }
    // Re-encoding also verifies the decoded shape remains within the package cap.
    guard try encoder().encode(package).count <= maximumPackageByteCount else {
      throw WorkspaceExchangeError.payloadTooLarge
    }
    return package
  }

  public static func itemCounts(for payload: WorkspaceExchangePayload)
    -> WorkspaceExchangeItemCounts
  {
    WorkspaceExchangeItemCounts(
      profiles: payload.profiles.count,
      drafts: payload.drafts.count,
      attachments: payload.drafts.reduce(0) { $0 + $1.attachments.count }
    )
  }

  public static func isSafeRelativePublishPath(_ path: String) -> Bool {
    guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    guard !components.isEmpty else { return false }
    return components.allSatisfy { component in
      component != "." && component != ".." && !component.isEmpty
        && !containsControlCharacters(String(component))
    }
  }

  private static func validate(_ payload: WorkspaceExchangePayload, version: Int) throws {
    let attachmentCount = payload.drafts.reduce(0) { $0 + $1.attachments.count }
    guard payload.profiles.count <= maximumProfileCount,
      payload.drafts.count <= maximumDraftCount,
      attachmentCount <= maximumAttachmentCount
    else { throw WorkspaceExchangeError.payloadTooLarge }
    guard !payload.profiles.isEmpty || !payload.drafts.isEmpty else {
      throw WorkspaceExchangeError.invalidFormat
    }
    let profileIDs = payload.profiles.map(\.id)
    let draftIDs = payload.drafts.map(\.id)
    guard Set(profileIDs).count == profileIDs.count, Set(draftIDs).count == draftIDs.count else {
      throw WorkspaceExchangeError.invalidReference("重复的 profile 或 draft ID")
    }
    for profile in payload.profiles {
      guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        SiteKind(rawValue: profile.siteKind) != nil,
        !containsControlCharacters(profile.name),
        !containsControlCharacters(profile.repoOwner),
        !containsControlCharacters(profile.repoName),
        !containsControlCharacters(profile.branch),
        isValidRepoOwnerSegments(profile.repoOwner),
        isValidSinglePathSegment(profile.repoName)
      else { throw WorkspaceExchangeError.invalidFormat }
    }

    var allAttachmentIDs = Set<UUID>()
    var totalAttachmentBytes = 0
    for draft in payload.drafts {
      guard version >= 3 || draft.editingActivity == nil else {
        throw WorkspaceExchangeError.invalidFormat
      }
      _ = try draft.editingActivity?.validated()
      if version == 1 {
        guard draft.sourceDraft == nil, draft.origin == nil, draft.frontMatter == nil,
          draft.customFrontMatterPresetFields == nil
        else { throw WorkspaceExchangeError.invalidFormat }
      } else {
        guard draft.sourceDraft != nil else { throw WorkspaceExchangeError.invalidFormat }
        if let origin = draft.origin {
          guard origin.platform == "macos" || origin.platform == "ios" else {
            throw WorkspaceExchangeError.invalidFormat
          }
        }
        if let source = draft.frontMatter {
          guard source.syntax == "yaml" || source.syntax == "toml",
            SiteKind(rawValue: source.sourceSiteKind) != nil,
            !source.rawBlock.isEmpty
          else { throw WorkspaceExchangeError.invalidFormat }
        }
      }
      guard draft.scope == "site" || draft.scope == "general",
        ArticleVisibility(rawValue: draft.visibility) != nil,
        !containsControlCharacters(draft.slug),
        draft.targetWordCount.map({ (1...1_000_000).contains($0) }) ?? true
      else { throw WorkspaceExchangeError.invalidFormat }
      if draft.scope == "site" {
        guard draft.sourceProfileID != nil else {
          throw WorkspaceExchangeError.invalidReference("站点草稿缺少 sourceProfileID")
        }
      } else if draft.sourceProfileID != nil {
        throw WorkspaceExchangeError.invalidReference("仅本地草稿不得包含 sourceProfileID")
      }
      let attachments = draft.attachments
      let ids = attachments.map(\.id)
      guard Set(ids).count == ids.count else {
        throw WorkspaceExchangeError.invalidReference("同一草稿内附件 ID 重复")
      }
      let publishPaths = attachments.map { $0.relativePublishPath.lowercased() }
      guard Set(publishPaths).count == publishPaths.count else {
        throw WorkspaceExchangeError.invalidReference("同一草稿内附件发布路径重复")
      }
      for attachment in attachments {
        guard allAttachmentIDs.insert(attachment.id).inserted else {
          throw WorkspaceExchangeError.invalidReference("附件 ID 必须在整个包中唯一")
        }
        guard attachment.role == "inline" || attachment.role == "cover",
          isSafeRelativePublishPath(attachment.relativePublishPath),
          !attachment.originalFilename.isEmpty,
          !containsControlCharacters(attachment.originalFilename),
          !attachment.mimeType.isEmpty,
          !containsControlCharacters(attachment.mimeType)
        else { throw WorkspaceExchangeError.invalidPath(attachment.relativePublishPath) }
        totalAttachmentBytes += attachment.bytes.count
        guard totalAttachmentBytes <= maximumAttachmentByteCount else {
          throw WorkspaceExchangeError.payloadTooLarge
        }
        guard sha256(attachment.bytes) == attachment.sha256 else {
          throw WorkspaceExchangeError.invalidAttachmentHash(attachment.originalFilename)
        }
      }
      if let coverID = draft.coverAttachmentID {
        guard let cover = attachments.first(where: { $0.id == coverID }), cover.role == "cover"
        else {
          throw WorkspaceExchangeError.invalidReference("coverAttachmentID 未指向封面附件")
        }
      }
      guard attachments.filter({ $0.role == "cover" }).count <= 1 else {
        throw WorkspaceExchangeError.invalidReference("每篇草稿最多一个封面附件")
      }
    }
  }

  private static func validateKeys(_ object: [String: Any], exactly allowed: Set<String>) throws {
    guard Set(object.keys) == allowed else { throw WorkspaceExchangeError.invalidFormat }
  }

  private static func validateNestedKeys(payload: [String: Any], version: Int) throws {
    guard let profiles = payload["profiles"] as? [[String: Any]],
      let drafts = payload["drafts"] as? [[String: Any]]
    else { throw WorkspaceExchangeError.invalidFormat }
    for profile in profiles {
      try validateKeys(
        profile, exactly: ["id", "name", "siteKind", "repoOwner", "repoName", "branch"])
    }
    for draft in drafts {
      var draftKeys: Set<String> = [
        "id", "scope", "title", "date", "slug", "tags", "categories", "authors",
        "visibility", "summary", "bodyMarkdown", "createdAt", "updatedAt", "attachments",
      ]
      if version >= 2 { draftKeys.insert("sourceDraft") }
      var optionalDraftKeys: Set<String> = [
        "sourceProfileID", "coverAttachmentID", "targetWordCount",
      ]
      if version >= 2 {
        optionalDraftKeys.formUnion(["origin", "frontMatter", "customFrontMatterPresetFields"])
      }
      if version >= 3 { optionalDraftKeys.insert("editingActivity") }
      if let origin = draft["origin"] as? [String: Any] {
        try validateKeys(origin, exactly: ["platform", "draftID"])
      }
      if let source = draft["frontMatter"] as? [String: Any] {
        try validateKeys(source, exactly: ["syntax", "rawBlock", "sourceSiteKind"])
      }
      guard Set(draft.keys).isSubset(of: draftKeys.union(optionalDraftKeys)),
        draftKeys.isSubset(of: Set(draft.keys))
      else { throw WorkspaceExchangeError.invalidFormat }
      guard let attachments = draft["attachments"] as? [[String: Any]] else {
        throw WorkspaceExchangeError.invalidFormat
      }
      for attachment in attachments {
        let required: Set<String> = [
          "id", "originalFilename", "mimeType", "relativePublishPath", "role", "bytes", "sha256",
        ]
        let optional: Set<String> = ["altText", "caption"]
        guard required.isSubset(of: Set(attachment.keys)),
          Set(attachment.keys).isSubset(of: required.union(optional))
        else { throw WorkspaceExchangeError.invalidFormat }
      }
    }
  }

  private static func rejectNulls(_ value: Any) throws {
    if value is NSNull { throw WorkspaceExchangeError.invalidFormat }
    if let object = value as? [String: Any] {
      for child in object.values { try rejectNulls(child) }
    } else if let array = value as? [Any] {
      for child in array { try rejectNulls(child) }
    }
  }

  private static func containsControlCharacters(_ value: String) -> Bool {
    let controls = CharacterSet.controlCharacters
    for scalar in value.unicodeScalars {
      if controls.contains(scalar) { return true }
    }
    return false
  }

  private static func validateDateStrings(in value: Any) throws {
    if let object = value as? [String: Any] {
      for (key, child) in object {
        if ["createdAt", "updatedAt", "date"].contains(key) {
          guard let text = child as? String,
            text.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$"#, options: .regularExpression)
              != nil,
            text.count == 20,
            ISO8601DateFormatter().date(from: text) != nil
          else {
            throw WorkspaceExchangeError.invalidFormat
          }
        }
        try validateDateStrings(in: child)
      }
    } else if let array = value as? [Any] {
      for child in array { try validateDateStrings(in: child) }
    }
  }

  private static func isValidRepoOwnerSegments(_ value: String) -> Bool {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return true }
    let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    return segments.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  private static func isValidSinglePathSegment(_ value: String) -> Bool {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return true }
    return !trimmed.contains("/") && trimmed != "." && trimmed != ".."
  }

  private static func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func encoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return encoder
  }

  private static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }
}
