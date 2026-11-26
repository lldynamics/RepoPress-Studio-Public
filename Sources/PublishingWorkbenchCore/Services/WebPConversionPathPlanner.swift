import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

/// Plans public paths before parallel encoders run. Managed output files already
/// have UUID names, but their public/repository destinations need separate ownership.
enum WebPConversionPathPlanner {
  struct Paths: Equatable, Sendable {
    let publish: String
    let repository: String
    let filename: String
  }

  /// Separate sites may use the same relative URL. A duplicated profile can
  /// still write to the original repository, so profile IDs alone are not a
  /// sufficient destination boundary.
  static func reservationDrafts(
    for selectedDrafts: [ArticleDraft], among drafts: [ArticleDraft], profiles: [SiteProfile]
  ) -> [ArticleDraft] {
    let selectedIDs = Set(selectedDrafts.map(\.siteProfileID))
    let selectedProfiles = profiles.filter { selectedIDs.contains($0.id) }
    guard selectedProfiles.count == selectedIDs.count else { return drafts }
    return drafts.filter { draft in
      if selectedIDs.contains(draft.siteProfileID) { return true }
      guard let profile = profiles.first(where: { $0.id == draft.siteProfileID }) else {
        // Retain reservations with unresolved ownership conservatively.
        return true
      }
      return selectedProfiles.contains { sharesDestination(profile, $0) }
    }
  }

  private static func sharesDestination(_ lhs: SiteProfile, _ rhs: SiteProfile) -> Bool {
    if let leftRoot = lhs.resolvedLocalRepositoryRootURL,
      let rightRoot = rhs.resolvedLocalRepositoryRootURL,
      leftRoot.resolvingSymlinksInPath() == rightRoot.resolvingSymlinksInPath()
    {
      return true
    }
    let left = DraftRepositoryIdentity(profile: lhs)
    let right = DraftRepositoryIdentity(profile: rhs)
    return !left.owner.isEmpty && !left.repository.isEmpty && left == right
  }

  static func plan(
    drafts: [ArticleDraft],
    reservingPathsIn otherDrafts: [ArticleDraft] = [],
    includedAttachmentIDsByDraftID: [UUID: Set<UUID>] = [:]
  ) throws -> [UUID: [UUID: Paths]] {
    let attachments = (drafts + otherDrafts).flatMap(\.attachments)
    var reserved = Set(
      attachments.flatMap { [key($0.relativePublishPath), key($0.repositoryPath)] })
    var result: [UUID: [UUID: Paths]] = [:]
    for draft in drafts {
      let includedIDs = includedAttachmentIDsByDraftID[draft.id]
      var assignedPaths: [UUID: Paths] = [:]
      for attachment in draft.attachments {
        guard includedIDs?.contains(attachment.id) != false,
          attachment.mediaKind == .image,
          ["jpg", "jpeg", "png", "heic", "tif", "tiff", "avif"].contains(
            URL(fileURLWithPath: attachment.sourceFilePath ?? attachment.originalFilename)
              .pathExtension.lowercased())
        else { continue }

        // One old URL cannot be rewritten into two different images. Leave an
        // already ambiguous draft intact instead of assigning its links arbitrarily.
        let sourcePath = key(attachment.relativePublishPath)
        guard draft.attachments.filter({ key($0.relativePublishPath) == sourcePath }).count == 1
        else { throw ImageWorkbenchError.conflictingImagePath(attachment.relativePublishPath) }

        var ordinal = 1
        var candidate = paths(for: attachment, ordinal: ordinal)
        while reserved.contains(key(candidate.publish))
          || reserved.contains(key(candidate.repository))
        {
          ordinal += 1
          candidate = paths(for: attachment, ordinal: ordinal)
        }
        reserved.insert(key(candidate.publish))
        reserved.insert(key(candidate.repository))
        assignedPaths[attachment.id] = candidate
      }
      result[draft.id] = assignedPaths
    }
    return result
  }

  /// The workbench can change while encoding. Recheck newly assigned paths
  /// against the current workspace before publishing any draft updates.
  static func validateApplication(
    updates: [UUID: ArticleDraft], currentDrafts: [ArticleDraft]
  ) throws {
    let merged = currentDrafts.map { updates[$0.id] ?? $0 }
    let counts = merged.flatMap(\.attachments).reduce(into: [String: Int]()) { counts, attachment in
      // A publish URL and repository path may intentionally be identical.
      for path in Set([key(attachment.relativePublishPath), key(attachment.repositoryPath)]) {
        counts[path, default: 0] += 1
      }
    }
    for original in currentDrafts {
      guard let updated = updates[original.id] else { continue }
      for attachment in updated.attachments {
        guard let old = original.attachments.first(where: { $0.id == attachment.id }) else {
          continue
        }
        for (before, after) in [
          (old.relativePublishPath, attachment.relativePublishPath),
          (old.repositoryPath, attachment.repositoryPath),
        ] where key(before) != key(after) {
          guard counts[key(after), default: 0] == 1 else {
            throw ImageWorkbenchError.conflictingImagePath(after)
          }
        }
      }
    }
  }

  static func validateInsertion(
    attachments: [DraftAttachment], reservingPathsIn drafts: [ArticleDraft]
  ) throws {
    var reserved = Set(
      drafts.flatMap(\.attachments).flatMap {
        [key($0.relativePublishPath), key($0.repositoryPath)]
      })
    for attachment in attachments {
      let paths = [attachment.relativePublishPath, attachment.repositoryPath]
      for path in paths where reserved.contains(key(path)) {
        throw ImageWorkbenchError.conflictingImagePath(path)
      }
      reserved.formUnion(paths.map(key))
    }
  }

  private static func paths(for attachment: DraftAttachment, ordinal: Int) -> Paths {
    func converted(_ path: String) -> String {
      let stem = (path.trimmedForPublishing as NSString).deletingPathExtension
      return stem + (ordinal == 1 ? "" : "-\(ordinal)") + ".webp"
    }
    return Paths(
      publish: converted(attachment.relativePublishPath),
      repository: converted(attachment.repositoryPath),
      filename: converted(attachment.originalFilename)
    )
  }

  private static func key(_ path: String) -> String {
    let decoded = path.trimmedForPublishing.removingPercentEncoding ?? path.trimmedForPublishing
    var components: [Substring] = []
    for component in decoded.split(separator: "/") {
      if component == "." { continue }
      if component == "..", !components.isEmpty {
        components.removeLast()
      } else {
        components.append(component)
      }
    }
    return components.joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()
  }
}
