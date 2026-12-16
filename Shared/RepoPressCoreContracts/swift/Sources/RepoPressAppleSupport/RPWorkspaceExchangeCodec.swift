import CryptoKit
import Foundation

/// Wire codec and strict validation for `.rpworkspaceexchange` packages (versions 1–3).
public enum RPWorkspaceExchangeCodec {
  public static let maximumPackageBytes = 80 * 1_024 * 1_024
  public static let maximumAttachmentBytes = 40 * 1_024 * 1_024
  public static let maximumProfileCount = 1_000
  public static let maximumDraftCount = 10_000
  public static let maximumAttachmentCount = 50_000
  public static let format = "com.repopress.workspace-exchange"
  public static let currentVersion = 3

  /// All site generator identifiers recognized across iOS and macOS exchange payloads.
  public static let recognizedSiteKinds: Set<String> = [
    "zola", "jinfang", "astro", "hugo", "hexo", "jekyll",
    "vitePress", "nextJS", "quartz", "foam", "docusaurus", "mkDocs",
  ]

  private static let recognizedVisibilities: Set<String> = ["public", "private"]

  /// Encodes a validated exchange payload into canonical JSON bytes.
  /// When `requestedVersion` is `nil`, the version follows the payload (`3` when any draft carries `editingActivity`,
  /// `2` when any draft carries `sourceDraft`, otherwise `1`).
  public static func encode(
    _ payload: RPWorkspaceExchangePayload,
    createdAt: Date = Date(),
    version requestedVersion: Int? = nil
  ) throws -> Data {
    let version = requestedVersion ?? inferredVersion(for: payload)
    guard (1...currentVersion).contains(version) else {
      throw RPWorkspaceExchangeCodecError.unsupportedVersion(version)
    }
    try Task.checkCancellation()
    try validateDateRange(createdAt)
    try validatePayload(payload, version: version)
    let payloadBytes = try encoder().encode(payload)
    let package = RPWorkspaceExchangePackage(
      manifest: RPWorkspaceExchangeManifest(
        format: format,
        version: version,
        createdAt: createdAt,
        payloadSHA256: digest(payloadBytes),
        itemCounts: itemCounts(for: payload)
      ),
      payload: payload
    )
    let data = try encoder().encode(package)
    guard data.count <= maximumPackageBytes else {
      throw RPWorkspaceExchangeCodecError.payloadTooLarge
    }
    return data
  }

  /// Decodes and fully validates a `.rpworkspaceexchange` JSON document before returning it.
  public static func decode(_ data: Data) throws -> RPWorkspaceExchangePackage {
    try Task.checkCancellation()
    guard data.count <= maximumPackageBytes else {
      throw RPWorkspaceExchangeCodecError.payloadTooLarge
    }
    try validateJSONShape(data)
    let package: RPWorkspaceExchangePackage
    do {
      package = try decoder().decode(RPWorkspaceExchangePackage.self, from: data)
    } catch {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
    try validatePackage(package)
    // Verify canonical re-serialization also stays within the 80 MiB package budget.
    guard try encoder().encode(package).count <= maximumPackageBytes else {
      throw RPWorkspaceExchangeCodecError.payloadTooLarge
    }
    return package
  }

  /// Re-validates an in-memory exchange package, including its canonical `payloadSHA256`.
  public static func validatePackage(_ package: RPWorkspaceExchangePackage) throws {
    try Task.checkCancellation()
    guard package.manifest.format == format else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
    guard (1...currentVersion).contains(package.manifest.version) else {
      throw RPWorkspaceExchangeCodecError.unsupportedVersion(package.manifest.version)
    }
    guard package.manifest.itemCounts == itemCounts(for: package.payload) else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
    try validateDateRange(package.manifest.createdAt)
    try validatePayload(package.payload, version: package.manifest.version)
    let canonical = try encoder().encode(package.payload)
    try Task.checkCancellation()
    guard package.manifest.payloadSHA256 == digest(canonical) else {
      throw RPWorkspaceExchangeCodecError.invalidPayloadHash
    }
  }

  /// Computes manifest item counts for `payload`.
  public static func itemCounts(for payload: RPWorkspaceExchangePayload) -> RPWorkspaceExchangeItemCounts {
    RPWorkspaceExchangeItemCounts(
      profiles: payload.profiles.count,
      drafts: payload.drafts.count,
      attachments: payload.drafts.reduce(0) { $0 + $1.attachments.count }
    )
  }

  /// Validates that an attachment relative publish path cannot escape a site publication root.
  public static func isSafeRelativePublishPath(_ path: String) -> Bool {
    guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !containsControl(path) else {
      return false
    }
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    return !components.isEmpty && components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  /// Validates all structural, identity, path, preset, limit, and attachment hash invariants of `payload`.
  public static func validatePayload(_ payload: RPWorkspaceExchangePayload, version: Int) throws {
    guard !payload.profiles.isEmpty || !payload.drafts.isEmpty else {
      throw RPWorkspaceExchangeCodecError.emptyPackage
    }
    let totalDeclaredAttachments = payload.drafts.reduce(0) { $0 + $1.attachments.count }
    guard payload.profiles.count <= maximumProfileCount,
      payload.drafts.count <= maximumDraftCount,
      totalDeclaredAttachments <= maximumAttachmentCount
    else {
      throw RPWorkspaceExchangeCodecError.payloadTooLarge
    }
    try validateUniqueIDs(payload)
    for profile in payload.profiles {
      try Task.checkCancellation()
      try validateProfile(profile)
    }
    var attachmentIDs = Set<UUID>()
    var attachmentBytes = 0
    for draft in payload.drafts {
      try Task.checkCancellation()
      try validateDraft(
        draft,
        version: version,
        attachmentIDs: &attachmentIDs,
        attachmentBytes: &attachmentBytes
      )
    }
  }

  private static func inferredVersion(for payload: RPWorkspaceExchangePayload) -> Int {
    if payload.drafts.contains(where: { $0.editingActivity != nil }) { return 3 }
    if payload.drafts.contains(where: { $0.sourceDraft != nil }) { return 2 }
    return 1
  }

  private static func validateUniqueIDs(_ payload: RPWorkspaceExchangePayload) throws {
    let profileIDs = Set(payload.profiles.map(\.id))
    let draftIDs = Set(payload.drafts.map(\.id))
    guard profileIDs.count == payload.profiles.count,
      draftIDs.count == payload.drafts.count
    else {
      throw RPWorkspaceExchangeCodecError.invalidReference(.duplicateProfileOrDraftID)
    }
  }

  private static func validateProfile(_ profile: RPWorkspaceExchangeProfile) throws {
    guard recognizedSiteKinds.contains(profile.siteKind),
      !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !containsControl(profile.name),
      !containsControl(profile.repoOwner),
      !containsControl(profile.repoName),
      !containsControl(profile.branch),
      isValidRepoOwnerSegments(profile.repoOwner),
      isValidSinglePathSegment(profile.repoName)
    else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
  }

  private static func validateDraft(
    _ draft: RPWorkspaceExchangeDraft,
    version: Int,
    attachmentIDs: inout Set<UUID>,
    attachmentBytes: inout Int
  ) throws {
    try validateDateRange(draft.date)
    try validateDateRange(draft.createdAt)
    try validateDateRange(draft.updatedAt)
    guard version >= 3 || draft.editingActivity == nil else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
    _ = try draft.editingActivity?.validated()
    try validateDraftVersionFields(draft, version: version)
    guard draft.targetWordCount.map({ (1...1_000_000).contains($0) }) ?? true,
      !containsControl(draft.slug),
      recognizedVisibilities.contains(draft.visibility),
      draft.scope == "general" || draft.scope == "site"
    else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
    if draft.scope == "site" {
      guard draft.sourceProfileID != nil else {
        throw RPWorkspaceExchangeCodecError.invalidReference(.missingSiteProfileID)
      }
    } else if draft.sourceProfileID != nil {
      throw RPWorkspaceExchangeCodecError.invalidReference(.unexpectedGeneralProfileID)
    }
    try validateAttachments(
      draft.attachments,
      coverAttachmentID: draft.coverAttachmentID,
      attachmentIDs: &attachmentIDs,
      attachmentBytes: &attachmentBytes
    )
  }

  private static func validateDraftVersionFields(_ draft: RPWorkspaceExchangeDraft, version: Int) throws {
    if version == 1 {
      guard draft.sourceDraft == nil,
        draft.origin == nil,
        draft.frontMatter == nil,
        draft.customFrontMatterPresetFields == nil
      else {
        throw RPWorkspaceExchangeCodecError.invalidFormat
      }
      return
    }
    guard draft.sourceDraft != nil else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
    if let origin = draft.origin {
      guard origin.platform == "ios" || origin.platform == "macos" else {
        throw RPWorkspaceExchangeCodecError.invalidFormat
      }
    }
    if let source = draft.frontMatter {
      guard source.syntax == "yaml" || source.syntax == "toml",
        recognizedSiteKinds.contains(source.sourceSiteKind),
        !source.rawBlock.isEmpty
      else {
        throw RPWorkspaceExchangeCodecError.invalidFormat
      }
    }
    try RPWorkspaceExchangePresetValidator.validatePreset(draft.customFrontMatterPresetFields)
  }

  private static func validateAttachments(
    _ attachments: [RPWorkspaceExchangeAttachment],
    coverAttachmentID: UUID?,
    attachmentIDs: inout Set<UUID>,
    attachmentBytes: inout Int
  ) throws {
    var publishPaths = Set<String>()
    var coverCount = 0
    for attachment in attachments {
      try Task.checkCancellation()
      guard attachmentIDs.insert(attachment.id).inserted else {
        throw RPWorkspaceExchangeCodecError.invalidReference(.duplicateAttachmentID)
      }
      try validateAttachmentMetadata(attachment)
      if attachment.role == "cover" { coverCount += 1 }
      guard publishPaths.insert(attachment.relativePublishPath.lowercased()).inserted else {
        throw RPWorkspaceExchangeCodecError.invalidReference(.duplicateAttachmentPublishPath)
      }
      attachmentBytes += attachment.bytes.count
      guard attachmentBytes <= maximumAttachmentBytes else {
        throw RPWorkspaceExchangeCodecError.payloadTooLarge
      }
      guard attachment.sha256 == digest(attachment.bytes) else {
        throw RPWorkspaceExchangeCodecError.invalidAttachmentHash(attachment.originalFilename)
      }
    }
    guard coverCount <= 1 else {
      throw RPWorkspaceExchangeCodecError.invalidReference(.multipleCoverAttachments)
    }
    if let coverAttachmentID {
      guard attachments.contains(where: { $0.id == coverAttachmentID && $0.role == "cover" }) else {
        throw RPWorkspaceExchangeCodecError.invalidReference(.invalidCoverAttachment)
      }
    }
  }

  private static func validateAttachmentMetadata(_ attachment: RPWorkspaceExchangeAttachment) throws {
    guard attachment.role == "inline" || attachment.role == "cover" else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
    guard !attachment.originalFilename.isEmpty,
      !containsControl(attachment.originalFilename),
      !attachment.mimeType.isEmpty,
      !containsControl(attachment.mimeType),
      isSafeRelativePublishPath(attachment.relativePublishPath)
    else {
      throw RPWorkspaceExchangeCodecError.invalidPath(attachment.relativePublishPath)
    }
  }

  private static func validateJSONShape(_ data: Data) throws {
    let root: [String: Any]
    do {
      guard let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw RPWorkspaceExchangeCodecError.invalidFormat
      }
      root = decoded
    } catch {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
    try rejectNulls(root)
    try keys(root, required: ["manifest", "payload"])
    let manifest = try object(root, key: "manifest")
    let payload = try object(root, key: "payload")
    let rawVersion = manifest["version"]
    let isJSONBoolean = (rawVersion as? NSNumber).map {
      $0 === NSNumber(value: true) || $0 === NSNumber(value: false)
    } ?? false
    guard !isJSONBoolean, let version = rawVersion as? Int else {
      throw RPWorkspaceExchangeCodecError.unsupportedVersion(0)
    }
    guard (1...currentVersion).contains(version) else {
      throw RPWorkspaceExchangeCodecError.unsupportedVersion(version)
    }
    let dateFormatter = ISO8601DateFormatter()
    var verifiedDates = Set<String>()
    try keys(manifest, required: ["format", "version", "createdAt", "payloadSHA256", "itemCounts"])
    try dateString(manifest, key: "createdAt", formatter: dateFormatter, verifiedDates: &verifiedDates)
    try keys(try object(manifest, key: "itemCounts"), required: ["profiles", "drafts", "attachments"])
    try keys(payload, required: ["profiles", "drafts"])
    for profile in try objects(payload, key: "profiles") {
      try Task.checkCancellation()
      try keys(profile, required: ["id", "name", "siteKind", "repoOwner", "repoName", "branch"])
    }
    for draft in try objects(payload, key: "drafts") {
      try Task.checkCancellation()
      try validateDraftJSONShape(draft, version: version, formatter: dateFormatter, verifiedDates: &verifiedDates)
    }
  }

  private static func validateDraftJSONShape(
    _ draft: [String: Any],
    version: Int,
    formatter: ISO8601DateFormatter,
    verifiedDates: inout Set<String>
  ) throws {
    var required: Set<String> = [
      "id", "scope", "title", "date", "slug", "tags", "categories", "authors",
      "visibility", "summary", "bodyMarkdown", "createdAt", "updatedAt", "attachments",
    ]
    var optional: Set<String> = ["sourceProfileID", "coverAttachmentID", "targetWordCount"]
    if version >= 2 {
      required.insert("sourceDraft")
      optional.formUnion(["origin", "frontMatter", "customFrontMatterPresetFields"])
    }
    if version >= 3 { optional.insert("editingActivity") }
    try keys(draft, required: required, optional: optional)
    if draft["origin"] != nil {
      try keys(try object(draft, key: "origin"), required: ["platform", "draftID"])
    }
    if draft["frontMatter"] != nil {
      try keys(try object(draft, key: "frontMatter"), required: ["syntax", "rawBlock", "sourceSiteKind"])
    }
    for key in ["date", "createdAt", "updatedAt"] {
      try dateString(draft, key: key, formatter: formatter, verifiedDates: &verifiedDates)
    }
    for attachment in try objects(draft, key: "attachments") {
      try Task.checkCancellation()
      try keys(
        attachment,
        required: ["id", "originalFilename", "mimeType", "relativePublishPath", "role", "bytes", "sha256"],
        optional: ["altText", "caption"]
      )
    }
  }

  private static func rejectNulls(_ value: Any) throws {
    if value is NSNull { throw RPWorkspaceExchangeCodecError.invalidFormat }
    if let dictionary = value as? [String: Any] {
      for child in dictionary.values { try rejectNulls(child) }
    } else if let array = value as? [Any] {
      for child in array { try rejectNulls(child) }
    }
  }

  private static func keys(
    _ value: [String: Any],
    required: Set<String>,
    optional: Set<String> = []
  ) throws {
    let actual = Set(value.keys)
    guard required.isSubset(of: actual),
      actual.isSubset(of: required.union(optional)),
      optional.allSatisfy({ key in value[key].map { !($0 is NSNull) } ?? true })
    else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
  }

  private static func object(_ value: [String: Any], key: String) throws -> [String: Any] {
    guard let child = value[key] as? [String: Any] else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
    return child
  }

  private static func objects(_ value: [String: Any], key: String) throws -> [[String: Any]] {
    guard let children = value[key] as? [[String: Any]] else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
    return children
  }

  private static func dateString(
    _ value: [String: Any],
    key: String,
    formatter: ISO8601DateFormatter,
    verifiedDates: inout Set<String>
  ) throws {
    guard let text = value[key] as? String else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
    if verifiedDates.contains(text) { return }
    guard text.count == 20,
      text.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$"#, options: .regularExpression) != nil,
      formatter.date(from: text) != nil
    else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
    verifiedDates.insert(text)
  }

  private static func validateDateRange(_ date: Date) throws {
    let seconds = date.timeIntervalSince1970
    // Whole-second UTC wire dates require finite 4-digit years [0001, 9999].
    guard seconds.isFinite, seconds >= -62_135_596_800, seconds <= 253_402_300_799 else {
      throw RPWorkspaceExchangeCodecError.invalidFormat
    }
  }

  private static func containsControl(_ value: String) -> Bool {
    value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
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

  private static func digest(_ data: Data) -> String {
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
