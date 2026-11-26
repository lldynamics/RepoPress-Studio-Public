import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingMarkdownCore
import RepoPressCore

extension LocalContentImportService {
  func draft(
    from document: String,
    rootURL: URL,
    fileURL: URL,
    repositoryPath: String,
    profile: SiteProfile,
    repositorySHA: String? = nil
  ) -> ArticleDraft {
    draft(
      from: parseImportDocument(document),
      rootURL: rootURL,
      fileURL: fileURL,
      repositoryPath: repositoryPath,
      profile: profile,
      repositorySHA: repositorySHA,
      projectFileContentDigest: ArticleDraft.repositoryDocumentDigest(document)
    )
  }

  func draft(
    from parsedDocument: ParsedImportDocument,
    rootURL: URL,
    fileURL: URL,
    repositoryPath: String,
    profile: SiteProfile,
    repositorySHA: String? = nil,
    projectFileContentDigest: String? = nil
  ) -> ArticleDraft {
    let values =
      parsedDocument.frontMatter.map {
        ArticleFrontMatterPreservation.values(from: $0, profile: profile)
      } ?? parsedDocument.values
    let fileModificationDate =
      (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
      ?? Date()
    let dateValue =
      values["date"]?.first
      ?? values["published"]?.first
      ?? values["publishdate"]?.first
      ?? values["created"]?.first
    let declaredDate = parsedDate(dateValue, profile: profile)
    let pathDate = dateFromPath(repositoryPath)
    let date = declaredDate ?? pathDate ?? fileModificationDate
    let title = values["title"]?.first?.nilIfEmpty ?? humanizedTitle(from: repositoryPath)
    let slug =
      values["slug"]?.first?.nilIfEmpty ?? slugFromPath(repositoryPath)
      ?? SlugService.slug(from: title)
    let summary =
      values["description"]?.first?.nilIfEmpty
      ?? values["summary"]?.first?.nilIfEmpty
      ?? values["excerpt"]?.first?.nilIfEmpty
      ?? values["socialdescription"]?.first?.nilIfEmpty
      ?? ""
    let draftFlag = importedDraftFlag(values: values, siteKind: profile.siteKind)
    let visibility = importedVisibility(
      values: values, repositoryPath: repositoryPath, profile: profile)
    let authors =
      values["authors"] ?? values["author"] ?? profile.defaultAuthor.nilIfEmpty.map { [$0] } ?? []
    let attachments = importedAttachments(
      values: values,
      imageReferences: parsedDocument.imageReferences,
      rootURL: rootURL,
      articleRepositoryPath: repositoryPath,
      profile: profile
    )

    var importedDraft = ArticleDraft(
      siteProfileID: profile.id,
      title: title,
      date: date,
      articleDateIsTrusted: declaredDate != nil || pathDate != nil,
      slug: slug,
      tags: values["tags"] ?? values["tag"] ?? [],
      categories: values["categories"] ?? values["category"] ?? [],
      authors: authors,
      aliases: values["aliases"] ?? values["alias"] ?? [],
      permalink: values["permalink"]?.first?.nilIfEmpty,
      translationKey: profile.siteKind == .hugo
        ? values["translationkey"]?.first?.nilIfEmpty : nil,
      draft: draftFlag,
      visibility: visibility,
      summary: summary,
      coverAttachmentID: attachments.coverAttachmentID,
      bodyMarkdown: parsedDocument.body.trimmingCharacters(in: .whitespacesAndNewlines),
      attachments: attachments.attachments,
      status: draftFlag ? .draft : .published,
      createdAt: date,
      updatedAt: fileModificationDate,
      repositoryPath: repositoryPath,
      repositorySHA: repositorySHA?.trimmedForPublishing.nilIfEmpty
    )
    let source =
      parsedDocument.frontMatter
      ?? ImportedFrontMatter(
        rawBlock: "", syntax: profile.frontMatterStyle == .toml ? .toml : .yaml)
    importedDraft.importedFrontMatter = ArticleFrontMatterPreservation.capturing(
      source, draft: importedDraft, profile: profile)
    let renderedDigest = importedDraft.renderedRepositoryContentDigest(profile: profile)
    if let repositorySHA = repositorySHA?.trimmedForPublishing.nilIfEmpty {
      importedDraft.confirmRepositoryBinding(
        profile: profile,
        repositoryPath: repositoryPath,
        remoteRevision: repositorySHA,
        renderedContentDigest: renderedDigest,
        projectFileContentDigest: projectFileContentDigest,
        verifiedAt: fileModificationDate
      )
    } else {
      importedDraft.recordProjectFile(
        profile: profile,
        repositoryPath: repositoryPath,
        renderedContentDigest: renderedDigest,
        projectFileContentDigest: projectFileContentDigest ?? renderedDigest
      )
      importedDraft.repositoryImportFingerprint = importedDraft.repositoryContentFingerprint
    }
    return importedDraft
  }

  func importedAttachments(
    values: [String: [String]],
    imageReferences: [ImportedMarkdownImageReference],
    rootURL: URL,
    articleRepositoryPath: String,
    profile: SiteProfile
  ) -> (attachments: [DraftAttachment], coverAttachmentID: UUID?) {
    var attachments: [DraftAttachment] = []
    var indexesByPublishPath: [String: Int] = [:]

    for reference in imageReferences {
      guard
        let metadata = attachmentMetadata(
          imagePath: reference.path,
          altText: reference.altText,
          rootURL: rootURL,
          articleRepositoryPath: articleRepositoryPath,
          profile: profile
        )
      else {
        continue
      }
      append(metadata, attachments: &attachments, indexesByPublishPath: &indexesByPublishPath)
    }

    var coverAttachmentID: UUID?
    if let coverPath = importedCoverPath(values) {
      if let existingIndex = indexesByPublishPath[coverPath] {
        coverAttachmentID = attachments[existingIndex].id
      } else if let metadata = attachmentMetadata(
        imagePath: coverPath,
        altText: "",
        rootURL: rootURL,
        articleRepositoryPath: articleRepositoryPath,
        profile: profile
      ) {
        let index = append(
          metadata, attachments: &attachments, indexesByPublishPath: &indexesByPublishPath)
        coverAttachmentID = attachments[index].id
      }
    }

    return (attachments, coverAttachmentID)
  }

  func isCacheableImportedDraft(
    _ draft: ArticleDraft,
    parsedDocument: ParsedImportDocument
  ) -> Bool {
    var localPublishPaths = Set(
      parsedDocument.imageReferences.map {
        $0.path.trimmedForPublishing
      })
    if let coverPath = importedCoverPath(parsedDocument.values),
      let localCoverPath = markdownImagePath(coverPath)
    {
      localPublishPaths.insert(localCoverPath.trimmedForPublishing)
    }

    let attachmentsByPublishPath = Dictionary(
      draft.attachments.map { ($0.relativePublishPath, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    return localPublishPaths.allSatisfy { publishPath in
      guard let attachment = attachmentsByPublishPath[publishPath],
        attachment.sourceFilePath?.nilIfEmpty != nil
      else {
        return false
      }
      return true
    }
  }

  @discardableResult
  private func append(
    _ attachment: DraftAttachment,
    attachments: inout [DraftAttachment],
    indexesByPublishPath: inout [String: Int]
  ) -> Int {
    let key = attachment.relativePublishPath
    if let existingIndex = indexesByPublishPath[key] {
      return existingIndex
    }

    let index = attachments.count
    attachments.append(attachment)
    indexesByPublishPath[key] = index
    return index
  }

  func parseImportDocument(_ document: String) -> ParsedImportDocument {
    frontMatterParseObserver?()
    guard let parsed = DelimitedFrontMatterParser().split(document) else {
      let envelope = ImportedFrontMatter.split(document).frontMatter
      return ParsedImportDocument(
        values: [:],
        body: envelope == nil ? document : "",
        imageReferences: markdownImageReferences(in: document),
        frontMatter: envelope
      )
    }
    let values: [String: [String]]
    switch parsed.delimiter {
    case .yaml:
      values = parseYAMLFrontMatter(parsed.contentLines)
    case .toml:
      values = parseTOMLFrontMatter(parsed.contentLines)
    }
    return ParsedImportDocument(
      values: values,
      body: parsed.body,
      imageReferences: markdownImageReferences(in: parsed.body),
      frontMatter: ImportedFrontMatter.split(document).frontMatter
        ?? ImportedFrontMatter(
          rawBlock: parsed.frontMatter,
          syntax: parsed.delimiter == .toml ? .toml : .yaml
        )
    )
  }

  func parsedBool(_ value: String?) -> Bool? {
    switch value?.trimmedForPublishing.lowercased() {
    case "true", "yes", "1":
      return true
    case "false", "no", "0":
      return false
    default:
      return nil
    }
  }

  func importedDraftFlag(
    values: [String: [String]],
    siteKind: SiteKind
  ) -> Bool {
    if let draft = parsedBool(values["draft"]?.first) {
      return draft
    }
    if siteKind == .quartz, let publish = parsedBool(values["publish"]?.first) {
      return !publish
    }
    if siteKind == .foam {
      return values["status"]?.first?.trimmedForPublishing.lowercased() == "draft"
    }
    return false
  }

  func importedVisibility(
    values: [String: [String]],
    repositoryPath: String,
    profile: SiteProfile
  ) -> ArticleVisibility {
    if profile.isPrivateContentPath(repositoryPath) {
      return .private
    }
    if parsedBool(values["private"]?.first) == true {
      return .private
    }
    switch values["visibility"]?.first?.trimmedForPublishing.lowercased() {
    case "private":
      return .private
    default:
      return .public
    }
  }

  func parsedDate(_ value: String?, profile: SiteProfile) -> Date? {
    guard let value = value?.nilIfEmpty else {
      return nil
    }

    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)

    for format in [
      profile.dateFormat, "yyyy-MM-dd", "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd'T'HH:mm:ssZ",
    ] {
      formatter.dateFormat = format
      if let date = formatter.date(from: value) {
        return date
      }
    }

    return ISO8601DateFormatter().date(from: value)
  }

}
