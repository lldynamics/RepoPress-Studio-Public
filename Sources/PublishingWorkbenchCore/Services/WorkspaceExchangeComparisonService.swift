import CryptoKit
import Foundation
import PublishingBackupCore
import PublishingCoreSupport

/// Identity is provenance evidence, never permission to replace an existing draft.
public enum WorkspaceExchangeComparisonService {
  public static func rows(
    package: WorkspaceExchangePackage, existingProfiles: [SiteProfile],
    existingDrafts: [ArticleDraft], attachmentRootURL: URL,
    maximumComparisonAttachmentBytes: Int = WorkspaceExchangeCodec.maximumAttachmentByteCount,
    masksPrivateContent: Bool = true
  ) throws -> [WorkspaceExchangeComparisonRow] {
    let origins = Dictionary(grouping: existingDrafts) {
      $0.workspaceExchangeMetadata?.origin
        ?? WorkspaceExchangeOrigin(platform: "macos", draftID: $0.id)
    }
    let slugs = Dictionary(grouping: existingDrafts, by: \.slug)
    let ids = Dictionary(uniqueKeysWithValues: existingDrafts.map { ($0.id, $0) })
    var cache: [UUID: (WorkspaceExchangeDraft, String, String)] = [:]
    var unavailable = Set<UUID>()
    var attempts = 0
    var readBytes = 0
    var encodedBytes = 0
    let evidenceEncoder = JSONEncoder()
    evidenceEncoder.outputFormatting = [.sortedKeys]
    evidenceEncoder.dateEncodingStrategy = .millisecondsSince1970
    let profileEvidence = try evidenceEncoder.encode(existingProfiles)
    var output: [WorkspaceExchangeComparisonRow] = []
    for source in package.payload.drafts {
      try Task.checkCancellation()
      let candidates: [ArticleDraft]
      if let origin = source.origin, package.manifest.version >= 2 {
        candidates = origins[origin] ?? []
      } else {
        var possible = source.slug.isEmpty ? [] : (slugs[source.slug] ?? [])
        if let exactID = ids[source.id], !possible.contains(where: { $0.id == exactID.id }) {
          possible.append(exactID)
        }
        candidates = possible
      }
      var row = WorkspaceExchangeComparisonRow(
        id: source.id, title: source.title, match: .unknown,
        reason: candidates.count > 1
          ? CoreL10n.text("存在多个本机候选，无法唯一核对。") : CoreL10n.text("未找到可核对的本机来源。"))
      row.containsPrivateContent =
        source.visibility == "private" || candidates.contains(where: \.isPrivate)
      if masksPrivateContent && row.containsPrivateContent {
        row.reason = CoreL10n.text("私密内容已遮挡，无法完成版本核对。")
        output.append(row)
        continue
      }
      guard candidates.count == 1, let local = candidates.first else {
        output.append(row)
        continue
      }
      do {
        if cache[local.id] == nil {
          guard !unavailable.contains(local.id), attempts < 2_000,
            encodedBytes < WorkspaceExchangeCodec.maximumPackageByteCount
          else { throw WorkspaceExchangeError.unavailable }
          attempts += 1
          let expectedContentBytes =
            local.bodyMarkdown.utf8.count
            + (local.importedFrontMatter?.rawBlock.utf8.count ?? 0)
          encodedBytes += expectedContentBytes
          guard encodedBytes <= WorkspaceExchangeCodec.maximumPackageByteCount else {
            throw WorkspaceExchangeError.payloadTooLarge
          }
          let data = try WorkspaceExchangeTransferService.makeData(
            profiles: existingProfiles, drafts: [local], attachmentRootURL: attachmentRootURL,
            attachmentReadByteLimit: max(0, maximumComparisonAttachmentBytes - readBytes),
            didReadAttachmentBytes: { count in
              readBytes += count
              try Task.checkCancellation()
            })
          let localPackage = try WorkspaceExchangeCodec.decode(data)
          guard let current = localPackage.payload.drafts.first else {
            throw WorkspaceExchangeError.invalidFormat
          }
          encodedBytes += max(0, data.count - expectedContentBytes)
          guard readBytes <= maximumComparisonAttachmentBytes,
            encodedBytes <= WorkspaceExchangeCodec.maximumPackageByteCount
          else { throw WorkspaceExchangeError.payloadTooLarge }
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.sortedKeys]
          encoder.dateEncodingStrategy = .millisecondsSince1970
          var evidence = try encoder.encode(evidenceDraft(local))
          evidence.append(profileEvidence)
          let currentDigest = try contentDigest(current)
          evidence.append(Data(currentDigest.utf8))
          cache[local.id] = (
            current, currentDigest,
            SHA256.hash(data: evidence)
              .map { String(format: "%02x", $0) }.joined()
          )
        }
        guard let (current, currentDigest, evidence) = cache[local.id] else {
          throw WorkspaceExchangeError.unavailable
        }
        row.localEvidenceSHA256 = evidence
        if source.origin == nil || package.manifest.version < 2 {
          row.match = .possible
          row.reason = CoreL10n.text("缺少可靠的来源身份或完整交换字段，只能提示可能匹配。")
        } else {
          let same = try contentDigest(source) == currentDigest
          row.match = same ? .sameOriginIdentical : .sameOriginDifferent
          row.reason =
            same
            ? CoreL10n.text("同源草稿的文章内容和附件相同；站点配置及本机发布状态未比较。")
            : CoreL10n.text("同源草稿的交换内容不同；没有共同祖先证据，无法判断哪一端发生修改。")
          row.changedFields = same ? [] : changedFields(source, current)
          row.localBody = current.bodyMarkdown
          row.incomingBody = source.bodyMarkdown
          row.localFrontMatter = current.frontMatter?.rawBlock
          row.incomingFrontMatter = source.frontMatter?.rawBlock
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        unavailable.insert(local.id)
        row.reason = CoreL10n.text("本机附件、原始文章头或比较预算无法完整验证，不能判断内容相同。")
      }
      output.append(row)
    }
    return output
  }

  /// Word-count backfill changes only derived cache storage, never exchange content.
  static func evidenceDraft(_ draft: ArticleDraft) -> ArticleDraft {
    var normalized = draft
    _ = normalized.storeWordCount(0, for: normalized.bodyMarkdown)
    return normalized
  }

  public static func contentDigest(_ source: WorkspaceExchangeDraft) throws -> String {
    var normalized = source
    let zero = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    normalized.id = zero
    normalized.origin = nil
    normalized.sourceProfileID = nil
    normalized.createdAt = Date(timeIntervalSince1970: 0)
    normalized.updatedAt = Date(timeIntervalSince1970: 0)
    normalized.attachments.sort { $0.relativePublishPath < $1.relativePublishPath }
    normalized.coverAttachmentID = nil
    for index in normalized.attachments.indices {
      let isCover = normalized.attachments[index].id == source.coverAttachmentID
      normalized.attachments[index].id = zero
      if isCover { normalized.coverAttachmentID = zero }
      normalized.attachments[index].bytes = Data()
      normalized.attachments[index].altText = normalized.attachments[index].altText ?? ""
      normalized.attachments[index].caption = normalized.attachments[index].caption ?? ""
    }
    if normalized.customFrontMatterPresetFields?.isEmpty == true {
      normalized.customFrontMatterPresetFields = nil
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    return SHA256.hash(data: try encoder.encode(normalized))
      .map { String(format: "%02x", $0) }.joined()
  }

  private static func changedFields(
    _ incoming: WorkspaceExchangeDraft, _ local: WorkspaceExchangeDraft
  ) -> [String] {
    var values: [String] = []
    if incoming.title != local.title { values.append(CoreL10n.text("标题")) }
    if incoming.slug != local.slug { values.append(CoreL10n.text("Slug")) }
    if incoming.date != local.date { values.append(CoreL10n.text("日期")) }
    if incoming.tags != local.tags { values.append(CoreL10n.text("标签")) }
    if incoming.categories != local.categories { values.append(CoreL10n.text("分类")) }
    if incoming.authors != local.authors { values.append(CoreL10n.text("作者")) }
    if incoming.visibility != local.visibility { values.append(CoreL10n.text("可见性")) }
    if incoming.summary != local.summary { values.append(CoreL10n.text("摘要")) }
    if incoming.scope != local.scope { values.append(CoreL10n.text("草稿归属")) }
    if incoming.sourceDraft != local.sourceDraft { values.append(CoreL10n.text("导入草稿状态")) }
    if incoming.targetWordCount != local.targetWordCount { values.append(CoreL10n.text("写作目标")) }
    if incoming.customFrontMatterPresetFields != local.customFrontMatterPresetFields {
      values.append(CoreL10n.text("自定义字段"))
    }
    if incoming.frontMatter != local.frontMatter { values.append(CoreL10n.text("原始 Front Matter")) }
    if incoming.bodyMarkdown != local.bodyMarkdown { values.append(CoreL10n.text("正文")) }
    // Attachment identities are deliberately excluded; contentDigest also checks actual bytes.
    if incoming.attachments.map(\.sha256).sorted() != local.attachments.map(\.sha256).sorted()
      || incoming.attachments.map(\.relativePublishPath).sorted()
        != local.attachments.map(\.relativePublishPath).sorted()
    {
      values.append(CoreL10n.text("附件"))
    }
    return values.isEmpty ? [CoreL10n.text("附件说明或封面关联")] : values
  }
}
