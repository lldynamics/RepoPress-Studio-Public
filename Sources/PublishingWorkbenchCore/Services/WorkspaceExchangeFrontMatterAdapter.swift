import Foundation
import PublishingBackupCore
import PublishingCoreSupport
import PublishingDomainContracts
import RepoPressCore

/// The wire carries source text and source state, never either platform's local baseline.
enum WorkspaceExchangeFrontMatterAdapter {
  static func validatePreset(_ fields: [String: String]?) throws {
    guard let fields else { return }
    guard
      fields.allSatisfy({ key, value in
        !key.isEmpty
          && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
          && !value.contains(where: \.isNewline)
      })
    else { throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("自定义字段包含非平面键或多行字面量")) }
    let source = fields.sorted { $0.key < $1.key }
      .map { $0.key + ": " + $0.value }.joined(separator: "\n")
    guard NewArticleFrontMatterPreset.validationIssue(source) == nil else {
      throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("自定义字段不属于可移植的平面字面量"))
    }
  }

  static func exported(_ draft: ArticleDraft, profile: SiteProfile?) throws
    -> WorkspaceExchangeFrontMatter?
  {
    try validatePreset(draft.customFrontMatterPresetFields)
    guard let source = draft.importedFrontMatter else { return nil }
    guard let profile else {
      throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("缺少原文的安全编辑配置"))
    }
    let block: String
    do {
      block =
        try ArticleFrontMatterPreservation.rendered(draft: draft, profile: profile)
        ?? source.rawBlock
    } catch {
      throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("当前修改无法安全写回原始源码"))
    }
    let wire = WorkspaceExchangeFrontMatter(
      syntax: source.syntax.rawValue, rawBlock: block, sourceSiteKind: profile.siteKind.rawValue)
    // Prove that a receiver can rebuild a baseline without guessing source metadata.
    var portable = draft
    portable.importedFrontMatter = nil
    try apply(wire, sourceDraft: draft.draft, to: &portable, profile: profile)
    return wire
  }

  static func apply(
    _ wire: WorkspaceExchangeFrontMatter?, sourceDraft: Bool?,
    to draft: inout ArticleDraft, profile: SiteProfile
  ) throws {
    guard let wire else { return }
    guard let sourceDraft,
      wire.sourceSiteKind == profile.siteKind.rawValue,
      let syntax = ImportedFrontMatter.Syntax(rawValue: wire.syntax)
    else { throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("来源和目标站点的文章头语义不同")) }
    let source = ImportedFrontMatter(rawBlock: wire.rawBlock, syntax: syntax)
    let split = ImportedFrontMatter.split(wire.rawBlock)
    guard split.frontMatter?.rawBlock == wire.rawBlock, split.body.isEmpty else {
      throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("原始头的边界无法核对"))
    }
    do { _ = try source.replacing([:]) } catch {
      throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("原始头包含重复或无法安全编辑的字段"))
    }
    var baselineDraft = draft
    baselineDraft.draft = sourceDraft
    baselineDraft.importedFrontMatter = source
    let parsed = MarkdownFrontMatterEditingService().applying(
      wire.rawBlock, to: baselineDraft, profile: profile)
    guard parsed.issue == nil,
      parsed.draft.title == baselineDraft.title,
      abs(parsed.draft.date.timeIntervalSince(baselineDraft.date)) < 1,
      parsed.draft.slug == baselineDraft.slug,
      parsed.draft.tags == baselineDraft.tags,
      parsed.draft.categories == baselineDraft.categories,
      parsed.draft.authors == baselineDraft.authors,
      parsed.draft.summary == baselineDraft.summary,
      parsed.draft.visibility == baselineDraft.visibility,
      parsed.draft.draft == sourceDraft
    else {
      throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("原文与结构字段或目标日期格式无法证明一致"))
    }
    try validateCover(source, draft: baselineDraft, profile: profile)
    // Source-owned route fields must also participate in destination path validation.
    draft.aliases = parsed.draft.aliases
    draft.permalink = parsed.draft.permalink
    draft.translationKey = parsed.draft.translationKey
    baselineDraft.aliases = draft.aliases
    baselineDraft.permalink = draft.permalink
    baselineDraft.translationKey = draft.translationKey
    // Capturing is safe only after the raw/structured comparison above. In particular,
    // capture sourceDraft, never the forced native draft state.
    draft.importedFrontMatter = ArticleFrontMatterPreservation.capturing(
      source, draft: baselineDraft, profile: profile)
    let rendered: String
    do {
      rendered =
        try ArticleFrontMatterPreservation.rendered(draft: draft, profile: profile)
        ?? wire.rawBlock
    } catch {
      throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("目标配置无法安全体现导入后的草稿状态"))
    }
    // Keep received raw bytes. The renderer may materialize the explicitly forced
    // draft flag later; it must not silently change unrelated source fields now.
    if !sourceDraft && draft.draft {
      let check = ImportedFrontMatter(rawBlock: rendered, syntax: syntax)
      let values = ArticleFrontMatterPreservation.values(from: check, profile: profile)
      let safeDraft = values["draft"]?.first.map { ["true", "yes", "1"].contains($0.lowercased()) }
      let safePublish = values["publish"]?.first.map {
        ["false", "no", "0"].contains($0.lowercased())
      }
      let safeStatus = values["status"]?.first.map { $0.lowercased() == "draft" }
      guard safeDraft == true || safePublish == true || safeStatus == true else {
        throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("目标配置未能明确保留未发布状态"))
      }
    }
  }

  private static func validateCover(
    _ source: ImportedFrontMatter, draft: ArticleDraft, profile: SiteProfile
  ) throws {
    guard let coverID = draft.coverAttachmentID,
      let attachment = draft.attachments.first(where: { $0.id == coverID })
    else { return }
    let keys = Set([
      profile.siteKind.coverFrontMatterFieldName, "cover", "image", "socialImage",
      "socialimage", "extra.cover", "extra.og_preview_img", "extra.image",
    ])
    let present = keys.filter { source.value(for: $0) != nil }
    guard present.count <= 1 else {
      throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("原头存在多个封面字段"))
    }
    guard let key = present.first else { return }
    let normalizedPublishPath = String(
      attachment.relativePublishPath.drop(while: { $0 == "/" }))
    guard let path = source.string(for: key),
      String(path.drop(while: { $0 == "/" })) == normalizedPublishPath
    else {
      throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("封面路径无法对应交换包中的附件"))
    }
  }

  static func draft(
    from source: WorkspaceExchangeDraft, profile: SiteProfile, scope: ArticleDraftScope,
    id: UUID? = nil, attachments: [DraftAttachment]? = nil, coverID: UUID? = nil,
    slugOverride: String? = nil
  ) throws -> ArticleDraft {
    guard let visibility = ArticleVisibility(rawValue: source.visibility) else {
      throw WorkspaceExchangeError.invalidFormat
    }
    let nativeAttachments =
      attachments
      ?? source.attachments.map {
        DraftAttachment(
          id: $0.id, originalFilename: $0.originalFilename,
          relativePublishPath: $0.relativePublishPath, repositoryPath: "",
          altText: $0.altText ?? "", caption: $0.caption ?? "", byteSize: Int64($0.bytes.count))
      }
    var draft = ArticleDraft(
      id: id ?? source.id, siteProfileID: profile.id, scope: scope,
      title: source.title, date: source.date, slug: source.slug, tags: source.tags,
      categories: source.categories, authors: source.authors, draft: true,
      visibility: visibility, summary: source.summary,
      coverAttachmentID: attachments == nil ? source.coverAttachmentID : coverID,
      bodyMarkdown: source.bodyMarkdown, targetWordCount: source.targetWordCount,
      attachments: nativeAttachments, status: .draft,
      createdAt: source.createdAt, updatedAt: source.updatedAt)
    try validatePreset(source.customFrontMatterPresetFields)
    draft.customFrontMatterPresetFields = source.customFrontMatterPresetFields
    if source.sourceDraft != nil {
      draft.workspaceExchangeMetadata = WorkspaceExchangeMetadata(
        origin: source.origin, customFrontMatterPresetFields: source.customFrontMatterPresetFields,
        targetWordCount: source.targetWordCount, editingActivity: source.editingActivity)
    }
    try apply(source.frontMatter, sourceDraft: source.sourceDraft, to: &draft, profile: profile)
    if let slugOverride { draft.slug = slugOverride }
    // Verify source edits plus an explicit Slug override before writing attachment bytes.
    if draft.importedFrontMatter != nil {
      do { _ = try ArticleFrontMatterPreservation.rendered(draft: draft, profile: profile) } catch {
        throw WorkspaceExchangeError.unsafeFrontMatter(CoreL10n.text("新 Slug 无法安全写回原头"))
      }
    }
    return draft
  }
}
