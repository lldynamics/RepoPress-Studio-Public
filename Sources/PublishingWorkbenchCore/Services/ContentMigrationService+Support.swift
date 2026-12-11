import Foundation

struct ContentMigrationRecord {
  var title: String
  var slug: String?
  var link: String?
  var body: String
  var summary: String
  var date: Date?
  var updatedAt: Date?
  var tags: [String]
  var categories: [String]
  var authors: [String]
  var isDraft: Bool
}

func parseMigrationDate(_ value: String?) -> Date? {
  guard let value = value?.trimmedForPublishing.nilIfEmpty else { return nil }
  if let date = ISO8601DateFormatter().date(from: value) { return date }
  let formats = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd", "EEE, dd MMM yyyy HH:mm:ss Z"]
  for format in formats {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = format
    if let date = formatter.date(from: value) { return date }
  }
  return nil
}

func makeMigratedArticleDraft(
  record: ContentMigrationRecord,
  slug: String,
  bodyMarkdown: String,
  profile: SiteProfile
) -> ArticleDraft {
  let date = record.date ?? Date()
  let authors =
    record.authors.isEmpty ? profile.defaultAuthor.nilIfEmpty.map { [$0] } ?? [] : record.authors
  let probe = ArticleDraft(
    siteProfileID: profile.id,
    title: record.title,
    date: date,
    articleDateIsTrusted: record.date != nil,
    slug: slug,
    tags: record.tags,
    categories: record.categories,
    authors: authors,
    draft: record.isDraft,
    summary: record.summary,
    bodyMarkdown: bodyMarkdown,
    status: record.isDraft ? .draft : .published,
    createdAt: date,
    updatedAt: record.updatedAt ?? date
  )
  let repositoryPath = profile.markdownPath(for: probe)
  return ArticleDraft(
    id: probe.id,
    siteProfileID: probe.siteProfileID,
    title: probe.title,
    date: probe.date,
    articleDateIsTrusted: probe.articleDateIsTrusted,
    slug: probe.slug,
    tags: probe.tags,
    categories: probe.categories,
    authors: probe.authors,
    draft: probe.draft,
    summary: probe.summary,
    bodyMarkdown: probe.bodyMarkdown,
    status: probe.status,
    createdAt: probe.createdAt,
    updatedAt: probe.updatedAt,
    repositoryPath: repositoryPath,
    repositoryBinding: DraftRepositoryBinding(
      identity: DraftRepositoryIdentity(profile: profile),
      repositoryPath: repositoryPath,
      projectFileContentDigest: nil,
      verification: .legacyUnverified,
      syncState: .localOnly
    )
  )
}

final class XMLItemCollector: NSObject, XMLParserDelegate {
  private let sourceKind: ContentMigrationSourceKind
  private let maximumRecordCount: Int
  private var currentItem: [String: String] = [:]
  private var currentElement = ""
  private var text = ""
  private var categories: [String] = []
  private var tags: [String] = []
  var records: [ContentMigrationRecord] = []
  private(set) var didExceedRecordLimit = false
  private(set) var wasCancelled = false

  init(sourceKind: ContentMigrationSourceKind, maximumRecordCount: Int) {
    self.sourceKind = sourceKind
    self.maximumRecordCount = maximumRecordCount
  }

  func parser(
    _ parser: XMLParser,
    didStartElement elementName: String,
    namespaceURI: String?,
    qualifiedName qName: String?,
    attributes attributeDict: [String: String] = [:]
  ) {
    guard !Task.isCancelled else {
      wasCancelled = true
      parser.abortParsing()
      return
    }
    currentElement = qName ?? elementName
    text = ""
    if currentElement == "item" || currentElement == "entry" {
      currentItem = [:]
      categories = []
      tags = []
    }
    if currentElement == "link", let href = attributeDict["href"]?.nilIfEmpty {
      currentItem["link"] = href
    }
    if currentElement == "category",
      let domain = attributeDict["domain"]?.lowercased(),
      domain.contains("tag")
    {
      currentItem["category-domain"] = "tag"
    } else if currentElement == "category", let term = attributeDict["term"]?.nilIfEmpty {
      categories.append(term)
    }
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    text += string
  }

  func parser(_ parser: XMLParser, foundCDATA cdataBlock: Data) {
    text += String(data: cdataBlock, encoding: .utf8) ?? ""
  }

  func parser(
    _ parser: XMLParser,
    didEndElement elementName: String,
    namespaceURI: String?,
    qualifiedName qName: String?
  ) {
    let element = qName ?? elementName
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if element == "category", !value.isEmpty {
      if currentItem["category-domain"] == "tag" {
        tags.append(value)
      } else {
        categories.append(value)
      }
      currentItem["category-domain"] = nil
    } else if !value.isEmpty {
      currentItem[element] = value
    }
    if element == "item" || element == "entry" {
      guard sourceKind != .wordpressWXR || currentItem["wp:post_type"] == "post" else {
        currentElement = ""
        text = ""
        return
      }
      let title = currentItem["title"] ?? ""
      guard records.count < maximumRecordCount else {
        didExceedRecordLimit = true
        parser.abortParsing()
        currentElement = ""
        text = ""
        return
      }
      let status = currentItem["wp:status"]?.lowercased()
      let body =
        currentItem["content:encoded"]
        ?? currentItem["content"]
        ?? currentItem["description"]
        ?? ""
      let rawDate =
        currentItem["wp:post_date"] ?? currentItem["pubDate"] ?? currentItem["published"]
      let rawUpdated = currentItem["wp:post_date_gmt"] ?? currentItem["updated"]
      let summary =
        currentItem["excerpt:encoded"]
        ?? currentItem["summary"]
        ?? currentItem["description"]
        ?? ""
      let authors = [currentItem["dc:creator"] ?? currentItem["author"]].compactMap {
        $0?.nilIfEmpty
      }
      records.append(
        ContentMigrationRecord(
          title: title,
          slug: currentItem["wp:post_name"],
          link: currentItem["link"],
          body: body,
          summary: summary,
          date: parseMigrationDate(rawDate),
          updatedAt: parseMigrationDate(rawUpdated),
          tags: tags,
          categories: categories,
          authors: authors,
          isDraft: status == "draft" || status == "private"
        )
      )
    }
    currentElement = ""
    text = ""
  }
}

extension ContentMigrationService {
  func htmlToMarkdown(_ value: String) -> String {
    value
      .replacingOccurrences(of: "<br>", with: "\n")
      .replacingOccurrences(of: "<br/>", with: "\n")
      .replacingOccurrences(of: "</p>", with: "\n\n")
      .replacingOccurrences(of: "</div>", with: "\n\n")
      .replacingOccurrences(of: "<li>", with: "- ")
      .replacingOccurrences(of: "</li>", with: "\n")
      .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
      .replacingOccurrences(of: "&nbsp;", with: " ")
      .replacingOccurrences(of: "&amp;", with: "&")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func uniqueSlug(_ proposed: String, existing: inout Set<String>) -> String {
    let root = proposed.trimmedForPublishing.nilIfEmpty ?? "imported-post"
    var candidate = root
    var suffix = 2
    while !existing.insert(candidate).inserted {
      candidate = "\(root)-\(suffix)"
      suffix += 1
    }
    return candidate
  }

  func list(_ value: String?) -> [String] {
    value?
      .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
      .split(separator: ",")
      .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: " \\\"'")) }
      .filter { !$0.isEmpty } ?? []
  }

  func humanizedTitle(_ filename: String) -> String {
    filename.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
  }
}
