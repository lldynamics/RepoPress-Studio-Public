import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import RepoPressAppleSupport

public typealias WorkspaceExchangeManifest = RepoPressAppleSupport.RPWorkspaceExchangeManifest
public typealias WorkspaceExchangeItemCounts = RepoPressAppleSupport.RPWorkspaceExchangeItemCounts
public typealias WorkspaceExchangePayload = RepoPressAppleSupport.RPWorkspaceExchangePayload
public typealias WorkspaceExchangeProfile = RepoPressAppleSupport.RPWorkspaceExchangeProfile
public typealias WorkspaceExchangeOrigin = RepoPressAppleSupport.RPWorkspaceExchangeOrigin
public typealias WorkspaceExchangeFrontMatter = RepoPressAppleSupport.RPWorkspaceExchangeFrontMatter
public typealias WorkspaceExchangeDraft = RepoPressAppleSupport.RPWorkspaceExchangeDraft
public typealias WorkspaceExchangeAttachment = RepoPressAppleSupport.RPWorkspaceExchangeAttachment
public typealias WorkspaceExchangePackage = RepoPressAppleSupport.RPWorkspaceExchangePackage

/// Native preservation metadata is distinct from either platform's Front Matter baseline.
public struct WorkspaceExchangeMetadata: Codable, Hashable, Sendable {
  public var origin: WorkspaceExchangeOrigin?
  public var customFrontMatterPresetFields: [String: String]?
  public var targetWordCount: Int?
  public var editingActivity: PortableEditingActivityBundle?

  public init(
    origin: WorkspaceExchangeOrigin? = nil,
    customFrontMatterPresetFields: [String: String]? = nil,
    targetWordCount: Int? = nil,
    editingActivity: PortableEditingActivityBundle? = nil
  ) {
    self.origin = origin
    self.customFrontMatterPresetFields = customFrontMatterPresetFields
    self.targetWordCount = targetWordCount
    self.editingActivity = editingActivity
  }
}

public struct WorkspaceExchangeComparisonRow: Identifiable, Sendable {
  public enum Match: String, Sendable {
    case sameOriginIdentical, sameOriginDifferent, possible, unknown
  }
  public var id: UUID
  public var title: String
  public var match: Match
  public var reason: String
  public var changedFields: [String]
  public var localEvidenceSHA256: String?
  public var containsPrivateContent: Bool
  public var localBody: String?
  public var incomingBody: String?
  public var localFrontMatter: String?
  public var incomingFrontMatter: String?

  public init(
    id: UUID, title: String, match: Match, reason: String, changedFields: [String] = [],
    localEvidenceSHA256: String? = nil, containsPrivateContent: Bool = false,
    localBody: String? = nil, incomingBody: String? = nil,
    localFrontMatter: String? = nil, incomingFrontMatter: String? = nil
  ) {
    self.id = id
    self.title = title
    self.match = match
    self.reason = reason
    self.changedFields = changedFields
    self.localEvidenceSHA256 = localEvidenceSHA256
    self.containsPrivateContent = containsPrivateContent
    self.localBody = localBody
    self.incomingBody = incomingBody
    self.localFrontMatter = localFrontMatter
    self.incomingFrontMatter = incomingFrontMatter
  }
}

public struct WorkspaceExchangePreview: Identifiable, Sendable {
  public let id = UUID()
  public var package: WorkspaceExchangePackage
  public var sourceData: Data
  public var comparisonRows: [WorkspaceExchangeComparisonRow]
  public var estimatedSizeBytes: Int
  public var conflictingProfileNames: [String]
  public var unmappedSiteDraftCount: Int
  public var attachmentAccessibilityMetadataCount: Int

  public init(
    package: WorkspaceExchangePackage,
    sourceData: Data,
    estimatedSizeBytes: Int,
    conflictingProfileNames: [String],
    unmappedSiteDraftCount: Int,
    attachmentAccessibilityMetadataCount: Int,
    comparisonRows: [WorkspaceExchangeComparisonRow] = []
  ) {
    self.package = package
    self.comparisonRows = comparisonRows
    self.sourceData = sourceData
    self.estimatedSizeBytes = estimatedSizeBytes
    self.conflictingProfileNames = conflictingProfileNames
    self.unmappedSiteDraftCount = unmappedSiteDraftCount
    self.attachmentAccessibilityMetadataCount = attachmentAccessibilityMetadataCount
  }
}

public struct WorkspaceExchangePublishPathConflict: Identifiable, Equatable, Sendable {
  public var sourceDraftID: UUID
  public var title: String
  public var slug: String
  public var destinationProfileName: String
  public var path: String

  public var id: UUID { sourceDraftID }

  public init(
    sourceDraftID: UUID,
    title: String,
    slug: String,
    destinationProfileName: String,
    path: String
  ) {
    self.sourceDraftID = sourceDraftID
    self.title = title
    self.slug = slug
    self.destinationProfileName = destinationProfileName
    self.path = path
  }
}

public enum WorkspaceExchangeProfileMapping: Hashable, Sendable {
  case existing(UUID)
  case importAsNewProfile
}

public enum WorkspaceExchangeError: LocalizedError, Equatable {
  case invalidFormat
  case unsafeFrontMatter(String)
  case previewChanged
  case unsupportedVersion(Int)
  case invalidPayloadHash
  case invalidAttachmentHash(String)
  case invalidReference(String)
  case invalidPath(String)
  case invalidSlug(String)
  case duplicatePublishPath(String)
  case payloadTooLarge
  case attachmentDataUnavailable(String)
  case siteProfilesRequireConfirmation
  case unavailable
  case persistenceFailed

  public var errorDescription: String? {
    switch self {
    case .previewChanged: CoreL10n.text("本机内容、附件或目标配置已变化，请重新读取交换文件并预览。")
    case .unsafeFrontMatter(let detail):
      CoreL10n.format("无法安全保留文章头：%@。原文件和本机文章未被替换。", detail)
    case .invalidFormat:
      CoreL10n.text("交换文件格式无效或包含不支持的字段。")
    case .unsupportedVersion(let version):
      CoreL10n.format("暂不支持此交换格式版本：%lld。", Int64(version))
    case .invalidPayloadHash:
      CoreL10n.text("交换文件完整性校验失败。")
    case .invalidAttachmentHash(let name):
      CoreL10n.format("附件校验失败：%@", name)
    case .invalidReference(let detail):
      CoreL10n.format("交换文件中的引用无效：%@", detail)
    case .invalidPath(let path):
      CoreL10n.format("附件发布路径不安全：%@", path)
    case .invalidSlug(let slug):
      CoreL10n.format("新 Slug 不符合目标站点规则：%@", slug)
    case .duplicatePublishPath(let path):
      CoreL10n.format("目标站点的发布路径已被占用：%@。请重新预览并修改 Slug。", path)
    case .payloadTooLarge:
      CoreL10n.text("交换文件或附件总量超过 80 MiB / 40 MiB 安全上限。")
    case .attachmentDataUnavailable(let name):
      CoreL10n.format("无法安全读取附件：%@", name)
    case .siteProfilesRequireConfirmation:
      CoreL10n.text("导入站点文章前必须确认创建新的站点配置。")
    case .unavailable:
      CoreL10n.text("当前工作区不可写，无法导入交换文件。")
    case .persistenceFailed:
      CoreL10n.text("导入未能确认保存结果。附件数据已保留，请重新读取工作区后检查导入状态。")
    }
  }
}
