import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import RepoPressAppleSupport

public enum WorkspaceExchangeCodec {
  public static let fileExtension = "rpworkspaceexchange"
  public static let maximumPackageByteCount = RPWorkspaceExchangeCodec.maximumPackageBytes
  public static let maximumAttachmentByteCount = RPWorkspaceExchangeCodec.maximumAttachmentBytes
  public static let maximumProfileCount = RPWorkspaceExchangeCodec.maximumProfileCount
  public static let maximumDraftCount = RPWorkspaceExchangeCodec.maximumDraftCount
  public static let maximumAttachmentCount = RPWorkspaceExchangeCodec.maximumAttachmentCount

  public static func encode(
    _ payload: WorkspaceExchangePayload,
    createdAt: Date = Date(),
    version: Int = 1
  ) throws -> Data {
    do {
      return try RPWorkspaceExchangeCodec.encode(payload, createdAt: createdAt, version: version)
    } catch let error as RPWorkspaceExchangeCodecError {
      throw mapError(error)
    }
  }

  public static func decode(_ data: Data) throws -> WorkspaceExchangePackage {
    do {
      return try RPWorkspaceExchangeCodec.decode(data)
    } catch let error as RPWorkspaceExchangeCodecError {
      throw mapError(error)
    }
  }

  public static func itemCounts(
    for payload: WorkspaceExchangePayload
  ) -> WorkspaceExchangeItemCounts {
    RPWorkspaceExchangeCodec.itemCounts(for: payload)
  }

  public static func isSafeRelativePublishPath(_ path: String) -> Bool {
    RPWorkspaceExchangeCodec.isSafeRelativePublishPath(path)
  }

  private static func mapError(_ error: RPWorkspaceExchangeCodecError) -> WorkspaceExchangeError {
    switch error {
    case .invalidFormat, .emptyPackage:
      return .invalidFormat
    case .unsupportedVersion(let version):
      return .unsupportedVersion(version)
    case .payloadTooLarge:
      return .payloadTooLarge
    case .invalidPayloadHash:
      return .invalidPayloadHash
    case .invalidAttachmentHash(let filename):
      return .invalidAttachmentHash(filename)
    case .invalidPath(let path):
      return .invalidPath(path)
    case .unsafeFrontMatter:
      return .unsafeFrontMatter(CoreL10n.text("自定义字段不属于可移植的平面字面量"))
    case .invalidReference(let issue):
      return .invalidReference(referenceReason(issue))
    }
  }

  private static func referenceReason(_ issue: RPWorkspaceExchangeReferenceIssue) -> String {
    switch issue {
    case .duplicateProfileOrDraftID:
      "重复的 profile 或 draft ID"
    case .missingSiteProfileID:
      "站点草稿缺少 sourceProfileID"
    case .unexpectedGeneralProfileID:
      "仅本地草稿不得包含 sourceProfileID"
    case .duplicateAttachmentID:
      "同一草稿内附件 ID 重复"
    case .duplicateAttachmentPublishPath:
      "同一草稿内附件发布路径重复"
    case .invalidCoverAttachment:
      "coverAttachmentID 未指向封面附件"
    case .multipleCoverAttachments:
      "每篇草稿最多一个封面附件"
    }
  }
}
