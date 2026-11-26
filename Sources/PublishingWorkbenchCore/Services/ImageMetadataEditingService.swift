import Foundation
import PublishingMarkdownCore

public struct ImageMetadataUpdateResult: Equatable, Sendable {
  public var draft: ArticleDraft
  public var updatedMarkdownReferenceCount: Int

  public init(draft: ArticleDraft, updatedMarkdownReferenceCount: Int) {
    self.draft = draft
    self.updatedMarkdownReferenceCount = updatedMarkdownReferenceCount
  }
}

public struct ImageMetadataEditingService {
  public init() {}

  public func markdownReference(altText: String, imagePath: String) -> String {
    "![\(Self.normalizedMarkdownAlt(altText))](\(imagePath))"
  }

  public func updating(
    draft: ArticleDraft,
    attachmentID: UUID,
    altText: String,
    caption: String,
    isCover: Bool
  ) -> ImageMetadataUpdateResult? {
    guard let attachmentIndex = draft.attachments.firstIndex(where: { $0.id == attachmentID })
    else {
      return nil
    }

    var updated = draft
    let normalizedAlt = Self.normalizedAltText(altText)
    updated.attachments[attachmentIndex].altText = normalizedAlt
    updated.attachments[attachmentIndex].caption = caption.trimmedForPublishing

    if isCover {
      updated.coverAttachmentID = attachmentID
    } else if updated.coverAttachmentID == attachmentID {
      updated.coverAttachmentID = nil
    }

    let replacement = Self.replacingMarkdownAlt(
      in: updated.bodyMarkdown,
      imagePath: updated.attachments[attachmentIndex].relativePublishPath,
      altText: normalizedAlt,
      onlyIfEmpty: false
    )
    updated.bodyMarkdown = replacement.markdown

    return ImageMetadataUpdateResult(
      draft: updated,
      updatedMarkdownReferenceCount: replacement.count
    )
  }

  static func replacingMarkdownAlt(
    in markdown: String,
    imagePath: String,
    altText: String,
    onlyIfEmpty: Bool
  ) -> (markdown: String, count: Int) {
    let pattern =
      MarkdownPatterns.imagePrefixPattern
      + NSRegularExpression.escapedPattern(for: imagePath)
      + MarkdownPatterns.imageSuffixPattern
    guard let regex = try? NSRegularExpression(pattern: pattern) else {
      return (markdown, 0)
    }

    let source = markdown as NSString
    let matches = regex.matches(
      in: markdown,
      range: NSRange(location: 0, length: source.length)
    )
    let updated = NSMutableString(string: markdown)
    let escapedAlt = normalizedMarkdownAlt(altText)
    var replacementCount = 0
    for match in matches.reversed() {
      if onlyIfEmpty {
        let existingAlt = source.substring(with: match.range(at: 1))
        guard existingAlt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          continue
        }
      }
      updated.replaceCharacters(in: match.range(at: 1), with: escapedAlt)
      replacementCount += 1
    }
    let htmlUpdated = MarkdownImageSource.replacingHTMLImages(in: updated as String) { image in
      guard image.reference == imagePath, !onlyIfEmpty || image.altText.isEmpty else {
        return image
      }
      replacementCount += 1
      return MarkdownImageSource(
        reference: image.reference, altText: normalizedAltText(altText), title: image.title,
        widthPercent: image.widthPercent, alignment: image.alignment)
    }
    return (htmlUpdated, replacementCount)
  }

  private static func normalizedAltText(_ text: String) -> String {
    text
      .components(separatedBy: .whitespacesAndNewlines)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }

  private static func escapedMarkdownAlt(_ text: String) -> String {
    text
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "[", with: "\\[")
      .replacingOccurrences(of: "]", with: "\\]")
  }

  private static func normalizedMarkdownAlt(_ text: String) -> String {
    escapedMarkdownAlt(normalizedAltText(text))
  }
}
