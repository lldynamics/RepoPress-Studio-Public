import Foundation

/// The validation policy applied to a publishing profile's article slugs.
public enum SiteSlugValidationRule: String, Codable, CaseIterable, Identifiable, Sendable {
  case lowercaseKebab
  case relaxed
  case disabled

  public var id: String { rawValue }

  /// Validates a raw slug string against this policy.
  public func isValid(_ value: String) -> Bool {
    RPSlugService.isValid(value, rule: self)
  }
}

/// The timestamp format emitted when a title yields no slug-safe characters.
public enum RPSlugFallbackStyle: String, Codable, CaseIterable, Sendable {
  case postCompact
  case dateDashed
}

/// Deterministic cross-platform slug generation, validation, and fallback recognition.
public enum RPSlugService {
  /// Generates a deterministic, URL-safe slug from `title`, falling back when empty.
  public static func slug(
    from title: String,
    date: Date = Date(),
    fallbackStyle: RPSlugFallbackStyle = .postCompact,
    timeZone: TimeZone = .current
  ) -> String {
    let posixLocale = Locale(identifier: "en_US_POSIX")
    let folded =
      title
      .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: posixLocale)
      .lowercased(with: posixLocale)

    let scalars = folded.unicodeScalars.map { scalar -> Character in
      if isLowercaseASCIIAlphanumeric(scalar) || isCJKSlugScalar(scalar) {
        return Character(scalar)
      }
      return "-"
    }

    let raw = String(scalars)
      .split(separator: "-")
      .joined(separator: "-")
      .trimmingCharacters(in: CharacterSet(charactersIn: "-"))

    return raw.isEmpty
      ? fallbackSlug(date: date, style: fallbackStyle, timeZone: timeZone)
      : raw
  }

  /// Generates a timestamped provisional slug using the selected platform fallback style.
  public static func fallbackSlug(
    date: Date = Date(),
    style: RPSlugFallbackStyle = .postCompact,
    timeZone: TimeZone = .current
  ) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = timeZone
    switch style {
    case .postCompact:
      formatter.dateFormat = "yyyyMMdd-HHmm"
      return "post-\(formatter.string(from: date))"
    case .dateDashed:
      formatter.dateFormat = "yyyy-MM-dd-HHmm"
      return formatter.string(from: date)
    }
  }

  /// Recognizes both Mac (`yyyy-MM-dd-HHmm`) and iOS (`post-yyyyMMdd-HHmm`) provisional slugs.
  public static func isFallbackSlug(_ slug: String) -> Bool {
    let trimmed = slug.trimmingCharacters(in: .whitespacesAndNewlines)
    let bytes = Array(trimmed.utf8)
    return isDateDashedFallback(bytes) || isPostCompactFallback(bytes)
  }

  /// Validates `value` against the specified `SiteSlugValidationRule`.
  public static func isValid(_ value: String, rule: SiteSlugValidationRule) -> Bool {
    switch rule {
    case .lowercaseKebab:
      return isValidSlug(
        value,
        allowsUppercase: false,
        allowsUnderscore: false,
        allowsRepeatedSeparators: false
      )
    case .relaxed:
      return isValidSlug(
        value,
        allowsUppercase: true,
        allowsUnderscore: true,
        allowsRepeatedSeparators: true
      )
    case .disabled:
      return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
  }

  /// Low-level slug validator configurable for case, underscores, and repeated separators.
  public static func isValidSlug(
    _ value: String,
    allowsUppercase: Bool,
    allowsUnderscore: Bool,
    allowsRepeatedSeparators: Bool
  ) -> Bool {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return false
    }

    var previousWasSeparator = false
    var hasSlugCharacter = false

    for scalar in trimmed.unicodeScalars {
      if isAllowedSlugBodyScalar(scalar, allowsUppercase: allowsUppercase) {
        previousWasSeparator = false
        hasSlugCharacter = true
        continue
      }

      if scalar == "-" || (allowsUnderscore && scalar == "_") {
        if !hasSlugCharacter || (!allowsRepeatedSeparators && previousWasSeparator) {
          return false
        }
        previousWasSeparator = true
        continue
      }

      return false
    }

    return hasSlugCharacter && !previousWasSeparator
  }

  private static func isDateDashedFallback(_ bytes: [UInt8]) -> Bool {
    guard bytes.count == 15 else { return false }
    let hyphen: UInt8 = 45
    return isASCIIDigits(bytes[0..<4])
      && bytes[4] == hyphen
      && isASCIIDigits(bytes[5..<7])
      && bytes[7] == hyphen
      && isASCIIDigits(bytes[8..<10])
      && bytes[10] == hyphen
      && isASCIIDigits(bytes[11..<15])
  }

  private static func isPostCompactFallback(_ bytes: [UInt8]) -> Bool {
    guard bytes.count == 18 else { return false }
    let prefix: [UInt8] = [112, 111, 115, 116, 45]  // "post-"
    let hyphen: UInt8 = 45
    return Array(bytes[0..<5]) == prefix
      && isASCIIDigits(bytes[5..<13])
      && bytes[13] == hyphen
      && isASCIIDigits(bytes[14..<18])
  }

  private static func isASCIIDigits(_ slice: ArraySlice<UInt8>) -> Bool {
    !slice.isEmpty && slice.allSatisfy { (48...57).contains($0) }
  }

  private static func isAllowedSlugBodyScalar(
    _ scalar: Unicode.Scalar,
    allowsUppercase: Bool
  ) -> Bool {
    isLowercaseASCIIAlphanumeric(scalar)
      || (allowsUppercase && isUppercaseASCIILetter(scalar))
      || isCJKSlugScalar(scalar)
  }

  private static func isLowercaseASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
    let value = scalar.value
    return (48...57).contains(value) || (97...122).contains(value)
  }

  private static func isUppercaseASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
    (65...90).contains(scalar.value)
  }

  private static func isCJKSlugScalar(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x3040...0x30FF,  // Hiragana and Katakana
      0x3400...0x4DBF,     // CJK Unified Ideographs Extension A
      0x4E00...0x9FFF,     // CJK Unified Ideographs
      0xAC00...0xD7AF,     // Hangul Syllables
      0xF900...0xFAFF,     // CJK Compatibility Ideographs
      0x1100...0x11FF,     // Hangul Jamo
      0x3130...0x318F,     // Hangul Compatibility Jamo
      0x20000...0x2A6DF,   // CJK Extension B
      0x2A700...0x2B73F,   // CJK Extension C
      0x2B740...0x2B81F,   // CJK Extension D
      0x2B820...0x2CEAF,   // CJK Extension E
      0x2CEB0...0x2EBEF,   // CJK Extension F
      0x30000...0x323AF:   // CJK Extensions G–H
      return true
    default:
      return false
    }
  }
}
