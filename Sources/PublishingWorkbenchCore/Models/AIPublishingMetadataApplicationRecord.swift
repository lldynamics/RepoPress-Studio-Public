import Foundation

public struct AIPublishingMetadataApplicationRecord: Identifiable, Codable, Hashable, Sendable {
  public var id: UUID
  public var siteProfileID: UUID
  public var draftID: UUID
  public internal(set) var draftScope: ArticleDraftScope?
  public var draftTitle: String
  public var createdAt: Date
  public var fields: [AIPublishingMetadataField]
  public var previousTitle: String?
  public var newTitle: String?
  public var previousSlug: String?
  public var newSlug: String?
  public var previousSummary: String?
  public var newSummary: String?
  public var previousTags: [String]?
  public var newTags: [String]?
  /// Records completion of the undo review, even if all fields had conflicts.
  public internal(set) var restoredAt: Date?
  public internal(set) var restoredFields: [AIPublishingMetadataField]?

  public init(
    id: UUID = UUID(),
    siteProfileID: UUID,
    draftID: UUID,
    draftTitle: String,
    draftScope: ArticleDraftScope? = nil,
    createdAt: Date = Date(),
    fields: [AIPublishingMetadataField],
    previousTitle: String? = nil,
    newTitle: String? = nil,
    previousSlug: String? = nil,
    newSlug: String? = nil,
    previousSummary: String? = nil,
    newSummary: String? = nil,
    previousTags: [String]? = nil,
    newTags: [String]? = nil,
    restoredAt: Date? = nil,
    restoredFields: [AIPublishingMetadataField]? = nil
  ) {
    self.id = id
    self.siteProfileID = siteProfileID
    self.draftID = draftID
    self.draftScope = draftScope
    self.draftTitle = draftTitle
    self.createdAt = createdAt
    self.fields = fields
    self.previousTitle = previousTitle
    self.newTitle = newTitle
    self.previousSlug = previousSlug
    self.newSlug = newSlug
    self.previousSummary = previousSummary
    self.newSummary = newSummary
    self.previousTags = previousTags
    self.newTags = newTags
    self.restoredAt = restoredAt
    self.restoredFields = restoredFields
  }

  public var fieldText: String {
    guard !fields.isEmpty else {
      return "无字段"
    }
    return fields.map(\.displayName).joined(separator: " / ")
  }

  public var summaryText: String {
    "\(draftTitle) · \(fieldText)"
  }
}

extension AIPublishingMetadataApplicationRecord {
  static func applying(
    _ suggestion: AIPublishingMetadataSuggestion, to current: ArticleDraft
  ) -> (draft: ArticleDraft, record: Self)? {
    var updated = current
    var record = Self(
      siteProfileID: current.siteProfileID, draftID: current.id, draftTitle: current.title,
      draftScope: current.scope, fields: [])

    if let title = suggestion.titles.first?.trimmedForPublishing.nilIfEmpty,
      title != current.title
    {
      updated.title = title
      record.draftTitle = title
      record.fields.append(.title)
      (record.previousTitle, record.newTitle) = (current.title, title)
    }
    if let candidate = suggestion.slugs.first?.trimmedForPublishing.nilIfEmpty,
      let slug = AIApplicationContract.normalizedMetadataSlug(candidate).nilIfEmpty,
      slug != current.slug
    {
      updated.slug = slug
      record.fields.append(.slug)
      (record.previousSlug, record.newSlug) = (current.slug, slug)
    }
    if let summary = suggestion.summary?.trimmedForPublishing.nilIfEmpty,
      summary != current.summary
    {
      updated.summary = summary
      record.fields.append(.summary)
      (record.previousSummary, record.newSummary) = (current.summary, summary)
    }
    let tags = AIPublishingMetadataSuggestionParser.parseTagCandidates(
      suggestion.tags.joined(separator: "\n"))
    if !tags.isEmpty, tags != current.tags {
      updated.tags = tags
      record.fields.append(.tags)
      (record.previousTags, record.newTags) = (current.tags, tags)
    }
    return record.fields.isEmpty ? nil : (updated, record)
  }

  func restoreFields(in draft: inout ArticleDraft) -> [AIPublishingMetadataField] {
    AIPublishingMetadataField.allCases.filter { field in
      guard fields.contains(field) else { return false }
      switch field {
      case .title:
        return restore(&draft.title, written: newTitle, previous: previousTitle)
      case .slug:
        return restore(&draft.slug, written: newSlug, previous: previousSlug)
      case .summary:
        return restore(&draft.summary, written: newSummary, previous: previousSummary)
      case .tags:
        return restore(&draft.tags, written: newTags, previous: previousTags)
      }
    }
  }

  private func restore<Value: Equatable>(
    _ value: inout Value, written: Value?, previous: Value?
  ) -> Bool {
    guard let written, let previous, value == written, previous != written else { return false }
    value = previous
    return true
  }
}
