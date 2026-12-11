import Foundation
import RepoPressCore

public enum SlugService {
  public static func fallbackSlug(date: Date = Date()) -> String {
    RPSlugService.fallbackSlug(date: date, style: .dateDashed)
  }

  /// Recognizes the timestamp format used for a new article's provisional URL.
  /// This is only a presentation hint; a matching slug remains valid and is never replaced
  /// implicitly.
  public static func isFallbackSlug(_ slug: String) -> Bool {
    RPSlugService.isFallbackSlug(slug)
  }

  public static func slug(from text: String) -> String {
    RPSlugService.slug(from: text, fallbackStyle: .dateDashed)
  }

  public static func isValid(_ slug: String, rule: SiteSlugValidationRule) -> Bool {
    RPSlugService.isValid(slug, rule: rule)
  }
}
