import Foundation
import PublishingDomainContracts

/// Publication and recorded editing are separate quantities. Color uses the
/// stronger normalized signal, with a bounded four-step theme-color scale.
struct WritingCalendarDayCellPresentation {
  static let publicationSaturationCount = 5
  static let editingSaturationUnits = 2_000

  let day: WritingCalendarDay
  let locale: Locale

  enum EditingNumberStyle: CaseIterable {
    case full, compact, scientific
  }

  var publicationText: String? {
    guard !day.archivedArticles.isEmpty else { return nil }
    return String(localized: "\(formatted(day.archivedArticles.count)) 篇")
  }

  var addedText: String? {
    addedText(style: .full)
  }

  var removedText: String? {
    removedText(style: .full)
  }

  func addedText(style: EditingNumberStyle) -> String? {
    signedText(day.observedAddedWritingUnits, sign: "+", style: style)
  }

  func removedText(style: EditingNumberStyle) -> String? {
    signedText(day.observedRemovedWritingUnits, sign: "−", style: style)
  }

  private func signedText(_ value: Int?, sign: String, style: EditingNumberStyle) -> String? {
    guard let value, value > 0 else { return nil }
    let number: String
    switch style {
    case .full:
      number = formatted(value)
    case .compact:
      number = value.formatted(
        .number.notation(.compactName).precision(.significantDigits(1...2)).locale(locale))
    case .scientific:
      number = value.formatted(
        .number.notation(.scientific).precision(.significantDigits(1)).locale(locale))
    }
    return sign + number
  }

  var accessibilityValue: String {
    var parts = [publicationText].compactMap { $0 }
    if let added = day.observedAddedWritingUnits, added > 0 {
      parts.append(String(localized: "已记录新增 \(formatted(added)) 字/词"))
    }
    if let removed = day.observedRemovedWritingUnits, removed > 0 {
      parts.append(String(localized: "已记录删除 \(formatted(removed)) 字/词"))
    }
    if day.hasUnquantifiedEditingActivity {
      parts.append(String(localized: "部分编辑记录缺少增删明细。"))
    }
    return parts.joined(separator: "；")
  }

  var intensityLevel: Int {
    Self.intensityLevel(
      publicationCount: day.archivedArticles.count,
      addedWritingUnits: day.observedAddedWritingUnits,
      removedWritingUnits: day.observedRemovedWritingUnits
    )
  }

  var backgroundOpacity: Double {
    switch intensityLevel {
    case 0: return 0.04
    case 1: return 0.07
    case 2: return 0.10
    case 3: return 0.14
    default: return 0.18
    }
  }

  static func intensityLevel(
    publicationCount: Int, addedWritingUnits: Int?, removedWritingUnits: Int?
  ) -> Int {
    let publicationRatio =
      Double(min(max(0, publicationCount), publicationSaturationCount))
      / Double(publicationSaturationCount)
    // Clamp each operand before adding, including synthetic extreme counts.
    let added = min(max(0, addedWritingUnits ?? 0), editingSaturationUnits)
    let removed = min(max(0, removedWritingUnits ?? 0), editingSaturationUnits)
    let editingRatio = min(1, Double(added + removed) / Double(editingSaturationUnits))
    let ratio = max(publicationRatio, editingRatio)
    guard ratio > 0 else { return 0 }
    return min(4, Int(ceil(ratio * 4)))
  }

  private func formatted(_ value: Int) -> String {
    value.formatted(.number.locale(locale))
  }
}
