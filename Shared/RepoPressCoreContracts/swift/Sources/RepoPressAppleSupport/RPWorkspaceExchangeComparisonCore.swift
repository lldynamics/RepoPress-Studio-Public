import CryptoKit
import Foundation

/// Localization-free field identifiers emitted when comparing two portable exchange drafts.
public enum RPWorkspaceExchangeChangedField: String, CaseIterable, Hashable, Sendable {
  case title
  case date
  case slug
  case tags
  case categories
  case authors
  case visibility
  case summary
  case bodyMarkdown
  case scope
  case sourceDraft
  case frontMatter
  case customFrontMatterPresetFields
  case targetWordCount
  case editingActivity
  case attachments
}

/// Pure, localization-free identity, canonical digest, and diff helpers for `.rpworkspaceexchange`.
public enum RPWorkspaceExchangeComparisonCore {
  private static let zeroUUID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

  /// Computes a normalized repository identity digest for conservative v1 profile matching.
  public static func repositoryIdentity(_ profile: RPWorkspaceExchangeProfile) -> String? {
    let owner = profile.repoOwner.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = profile.repoName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !owner.isEmpty, !name.isEmpty, !profile.branch.isEmpty else { return nil }
    // JSON prevents ambiguous delimiter collisions; branch names are case-sensitive.
    let parts = [profile.siteKind, owner.lowercased(), name.lowercased(), profile.branch]
    do {
      return digest(try JSONEncoder().encode(parts))
    } catch {
      return nil
    }
  }

  /// Computes a canonical SHA-256 content digest across all portable content fields, independent of
  /// transport IDs, record timestamps, attachment ordering, and empty preset dictionaries.
  public static func contentDigest(_ source: RPWorkspaceExchangeDraft) throws -> String {
    let canonical = canonicalizedDraft(source)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    // Match the article date's v1 wire precision; record timestamps are not content.
    encoder.dateEncodingStrategy = .iso8601
    return digest(try encoder.encode(canonical))
  }

  /// Returns structured field differences matching every component covered by `contentDigest`.
  public static func changedFields(
    incoming: RPWorkspaceExchangeDraft,
    local: RPWorkspaceExchangeDraft
  ) -> [RPWorkspaceExchangeChangedField] {
    let incoming = canonicalizedDraft(incoming)
    let local = canonicalizedDraft(local)
    let formatter = ISO8601DateFormatter()
    var fields: [RPWorkspaceExchangeChangedField] = []

    func compare<Value: Equatable>(_ field: RPWorkspaceExchangeChangedField, _ lhs: Value, _ rhs: Value) {
      if lhs != rhs { fields.append(field) }
    }

    compare(.title, incoming.title, local.title)
    compare(.date, formatter.string(from: incoming.date), formatter.string(from: local.date))
    compare(.slug, incoming.slug, local.slug)
    compare(.tags, incoming.tags, local.tags)
    compare(.categories, incoming.categories, local.categories)
    compare(.authors, incoming.authors, local.authors)
    compare(.visibility, incoming.visibility, local.visibility)
    compare(.summary, incoming.summary, local.summary)
    compare(.bodyMarkdown, incoming.bodyMarkdown, local.bodyMarkdown)
    compare(.scope, incoming.scope, local.scope)
    compare(.sourceDraft, incoming.sourceDraft, local.sourceDraft)
    compare(.frontMatter, incoming.frontMatter, local.frontMatter)
    compare(.customFrontMatterPresetFields, incoming.customFrontMatterPresetFields, local.customFrontMatterPresetFields)
    compare(.targetWordCount, incoming.targetWordCount, local.targetWordCount)
    compare(.editingActivity, incoming.editingActivity, local.editingActivity)
    if incoming.attachments != local.attachments || incoming.coverAttachmentID != local.coverAttachmentID {
      fields.append(.attachments)
    }
    return fields
  }

  private static func canonicalizedDraft(_ source: RPWorkspaceExchangeDraft) -> RPWorkspaceExchangeDraft {
    var canonical = source
    canonical.id = zeroUUID
    canonical.sourceProfileID = nil
    canonical.origin = nil
    canonical.createdAt = Date(timeIntervalSince1970: 0)
    canonical.updatedAt = Date(timeIntervalSince1970: 0)
    if canonical.customFrontMatterPresetFields?.isEmpty == true {
      canonical.customFrontMatterPresetFields = nil
    }
    canonical.editingActivity?.records.sort { $0.id < $1.id }
    let originalCoverID = source.coverAttachmentID
    canonical.attachments.sort { lhs, rhs in
      let leftPath = lhs.relativePublishPath.lowercased()
      let rightPath = rhs.relativePublishPath.lowercased()
      if leftPath != rightPath { return leftPath < rightPath }
      if lhs.relativePublishPath != rhs.relativePublishPath {
        return lhs.relativePublishPath < rhs.relativePublishPath
      }
      if lhs.sha256 != rhs.sha256 { return lhs.sha256 < rhs.sha256 }
      return lhs.id.uuidString < rhs.id.uuidString
    }
    var remappedCoverID = originalCoverID == nil ? nil : zeroUUID
    for index in canonical.attachments.indices {
      let normalizedID = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012x", index + 1))!
      if let originalCoverID, canonical.attachments[index].id == originalCoverID {
        remappedCoverID = normalizedID
      }
      canonical.attachments[index].id = normalizedID
      canonical.attachments[index].bytes = Data()
      canonical.attachments[index].altText = canonical.attachments[index].altText ?? ""
      canonical.attachments[index].caption = canonical.attachments[index].caption ?? ""
    }
    canonical.coverAttachmentID = remappedCoverID
    return canonical
  }

  private static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
