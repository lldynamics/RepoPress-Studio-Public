import Foundation

extension ArticleDraft {
  public var metadataProjection: ArticleDraftMetadataProjection {
    ArticleDraftMetadataProjection(draft: self)
  }

  public var editorObservationProjection: ArticleDraftEditorObservationProjection {
    ArticleDraftEditorObservationProjection(draft: self)
  }

  public var listMetadataProjection: ArticleDraftListMetadataProjection {
    ArticleDraftListMetadataProjection(draft: self)
  }

  public func hasSameListMetadata(as other: ArticleDraft) -> Bool {
    id == other.id
      && siteProfileID == other.siteProfileID
      && scope == other.scope
      && generalDraftFolderName == other.generalDraftFolderName
      && title == other.title
      && date == other.date
      && articleDateIsTrusted == other.articleDateIsTrusted
      && slug == other.slug
      && tags == other.tags
      && categories == other.categories
      && summary == other.summary
      && draft == other.draft
      && visibility == other.visibility
      && status == other.status
  }

  /// Whether editor-owned metadata (including attachments) is unchanged.
  /// Repository CAS state remains outside this projection and therefore does
  /// not invalidate an editor's optimistic metadata revision.
  public func hasSameEditorMetadata(as other: ArticleDraft) -> Bool {
    metadataProjection == other.metadataProjection
  }
}
