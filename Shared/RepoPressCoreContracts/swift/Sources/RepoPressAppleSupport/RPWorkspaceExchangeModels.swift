import Foundation

/// Item counts recorded inside a `.rpworkspaceexchange` manifest.
public struct RPWorkspaceExchangeItemCounts: Codable, Equatable, Hashable, Sendable {
  public var profiles: Int
  public var drafts: Int
  public var attachments: Int

  public init(profiles: Int, drafts: Int, attachments: Int) {
    self.profiles = profiles
    self.drafts = drafts
    self.attachments = attachments
  }
}

/// Top-level manifest for a `.rpworkspaceexchange` package.
public struct RPWorkspaceExchangeManifest: Codable, Equatable, Hashable, Sendable {
  public var format: String
  public var version: Int
  public var createdAt: Date
  public var payloadSHA256: String
  public var itemCounts: RPWorkspaceExchangeItemCounts

  public init(
    format: String = RPWorkspaceExchangeCodec.format,
    version: Int = 1,
    createdAt: Date,
    payloadSHA256: String,
    itemCounts: RPWorkspaceExchangeItemCounts
  ) {
    self.format = format
    self.version = version
    self.createdAt = createdAt
    self.payloadSHA256 = payloadSHA256
    self.itemCounts = itemCounts
  }
}

/// Deliberately small portable profile representation excluding credentials and local paths.
public struct RPWorkspaceExchangeProfile: Codable, Equatable, Hashable, Sendable {
  public var id: UUID
  public var name: String
  public var siteKind: String
  public var repoOwner: String
  public var repoName: String
  public var branch: String

  public init(
    id: UUID,
    name: String,
    siteKind: String,
    repoOwner: String,
    repoName: String,
    branch: String
  ) {
    self.id = id
    self.name = name
    self.siteKind = siteKind
    self.repoOwner = repoOwner
    self.repoName = repoName
    self.branch = branch
  }
}

/// Portable attachment payload embedded inside an exchange draft.
public struct RPWorkspaceExchangeAttachment: Codable, Equatable, Hashable, Sendable {
  public var id: UUID
  public var originalFilename: String
  public var mimeType: String
  public var relativePublishPath: String
  public var role: String
  public var altText: String?
  public var caption: String?
  public var bytes: Data
  public var sha256: String

  public init(
    id: UUID,
    originalFilename: String,
    mimeType: String,
    relativePublishPath: String,
    role: String,
    altText: String? = nil,
    caption: String? = nil,
    bytes: Data,
    sha256: String
  ) {
    self.id = id
    self.originalFilename = originalFilename
    self.mimeType = mimeType
    self.relativePublishPath = relativePublishPath
    self.role = role
    self.altText = altText
    self.caption = caption
    self.bytes = bytes
    self.sha256 = sha256
  }
}

/// Provenance identifier linking copied drafts across platforms.
public struct RPWorkspaceExchangeOrigin: Codable, Hashable, Sendable {
  public var platform: String
  public var draftID: UUID

  public init(platform: String, draftID: UUID) {
    self.platform = platform
    self.draftID = draftID
  }
}

/// Preserved source Front Matter block carried in v2+ exchange packages.
public struct RPWorkspaceExchangeFrontMatter: Codable, Equatable, Hashable, Sendable {
  public var syntax: String
  public var rawBlock: String
  public var sourceSiteKind: String

  public init(syntax: String, rawBlock: String, sourceSiteKind: String) {
    self.syntax = syntax
    self.rawBlock = rawBlock
    self.sourceSiteKind = sourceSiteKind
  }
}

/// Portable article draft wire DTO across v1, v2, and v3 exchange packages.
public struct RPWorkspaceExchangeDraft: Codable, Equatable, Hashable, Sendable {
  public var id: UUID
  public var scope: String
  public var sourceProfileID: UUID?
  public var title: String
  public var date: Date
  public var slug: String
  public var tags: [String]
  public var categories: [String]
  public var authors: [String]
  public var visibility: String
  public var summary: String
  public var bodyMarkdown: String
  public var sourceDraft: Bool?
  public var origin: RPWorkspaceExchangeOrigin?
  public var frontMatter: RPWorkspaceExchangeFrontMatter?
  public var customFrontMatterPresetFields: [String: String]?
  public var targetWordCount: Int?
  public var editingActivity: PortableEditingActivityBundle?
  public var coverAttachmentID: UUID?
  public var createdAt: Date
  public var updatedAt: Date
  public var attachments: [RPWorkspaceExchangeAttachment]

  public init(
    id: UUID,
    scope: String,
    sourceProfileID: UUID? = nil,
    title: String,
    date: Date,
    slug: String,
    tags: [String],
    categories: [String],
    authors: [String],
    visibility: String,
    summary: String,
    bodyMarkdown: String,
    sourceDraft: Bool? = nil,
    origin: RPWorkspaceExchangeOrigin? = nil,
    frontMatter: RPWorkspaceExchangeFrontMatter? = nil,
    customFrontMatterPresetFields: [String: String]? = nil,
    targetWordCount: Int? = nil,
    editingActivity: PortableEditingActivityBundle? = nil,
    coverAttachmentID: UUID? = nil,
    createdAt: Date,
    updatedAt: Date,
    attachments: [RPWorkspaceExchangeAttachment]
  ) {
    self.id = id
    self.scope = scope
    self.sourceProfileID = sourceProfileID
    self.title = title
    self.date = date
    self.slug = slug
    self.tags = tags
    self.categories = categories
    self.authors = authors
    self.visibility = visibility
    self.summary = summary
    self.bodyMarkdown = bodyMarkdown
    self.sourceDraft = sourceDraft
    self.origin = origin
    self.frontMatter = frontMatter
    self.customFrontMatterPresetFields = customFrontMatterPresetFields
    self.targetWordCount = targetWordCount
    self.editingActivity = editingActivity
    self.coverAttachmentID = coverAttachmentID
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.attachments = attachments
  }
}

/// Content section hashed by `manifest.payloadSHA256`.
public struct RPWorkspaceExchangePayload: Codable, Equatable, Hashable, Sendable {
  public var profiles: [RPWorkspaceExchangeProfile]
  public var drafts: [RPWorkspaceExchangeDraft]

  public init(profiles: [RPWorkspaceExchangeProfile], drafts: [RPWorkspaceExchangeDraft]) {
    self.profiles = profiles
    self.drafts = drafts
  }
}

/// Complete `.rpworkspaceexchange` package combining manifest and payload.
public struct RPWorkspaceExchangePackage: Codable, Equatable, Hashable, Sendable {
  public var manifest: RPWorkspaceExchangeManifest
  public var payload: RPWorkspaceExchangePayload

  public init(manifest: RPWorkspaceExchangeManifest, payload: RPWorkspaceExchangePayload) {
    self.manifest = manifest
    self.payload = payload
  }
}

/// Fine-grained reference invariant violation surfaced by `RPWorkspaceExchangeCodecError`.
public enum RPWorkspaceExchangeReferenceIssue: Equatable, Hashable, Sendable {
  case duplicateProfileOrDraftID
  case missingSiteProfileID
  case unexpectedGeneralProfileID
  case duplicateAttachmentID
  case duplicateAttachmentPublishPath
  case invalidCoverAttachment
  case multipleCoverAttachments
}

/// Localization-free wire validation and integrity errors emitted by `RPWorkspaceExchangeCodec`.
public enum RPWorkspaceExchangeCodecError: Error, Equatable, Sendable {
  case invalidFormat
  case unsupportedVersion(Int)
  case emptyPackage
  case payloadTooLarge
  case invalidPayloadHash
  case invalidAttachmentHash(String)
  case invalidReference(RPWorkspaceExchangeReferenceIssue)
  case invalidPath(String)
  case unsafeFrontMatter
}
