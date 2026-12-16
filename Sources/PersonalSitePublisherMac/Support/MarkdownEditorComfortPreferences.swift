import Foundation
import SwiftUI

enum MarkdownEditorComfortPreferences {
  static let fontSizeKey = "markdownEditorFontSize"
  static let lineSpacingKey = "markdownEditorLineSpacing"
  static let bodyWidthKey = "markdownEditorBodyWidth"
  static let spellCheckEnabledKey = "markdownEditorSpellCheckEnabled"
  static let paragraphFocusEnabledKey = "markdownEditorParagraphFocusEnabled"
  static let warmPaperBackgroundEnabledKey = "markdownEditorWarmPaperBackgroundEnabled"
  static let automaticPairingEnabledKey = "markdownEditorAutomaticPairingEnabled"
  static let realtimeAnalysisEnabledKey = "markdownEditorRealtimeAnalysisEnabled"
  static let bodyFontStyleKey = "markdownEditorBodyFontStyle"
  static let liveBlockPreviewsEnabledKey = "markdownEditorLiveBlockPreviewsEnabled"

  static let defaultRealtimeAnalysisEnabled = true

  /// Preserve an explicitly enabled legacy writing aid without turning the
  /// old, default-on paragraph highlight into unexpected automatic scrolling.
  /// Once saved, the new preference wins even when the user switches it off.
  static func initialParagraphFocusEnabled(defaults: UserDefaults = .standard) -> Bool {
    if defaults.object(forKey: paragraphFocusEnabledKey) != nil {
      return defaults.bool(forKey: paragraphFocusEnabledKey)
    }
    let enabled =
      defaults.bool(forKey: "markdownEditorTypewriterModeEnabled")
      || defaults.bool(forKey: "markdownEditorParagraphSpotlightEnabled")
    defaults.set(enabled, forKey: paragraphFocusEnabledKey)
    return enabled
  }
}

/// Shared gate for work that may be triggered by editor input.
///
/// Manual commands are always allowed; persisted switches only control work
/// requested as a consequence of an input change or preference update.
enum MarkdownEditorAutomationPolicy {
  /// Background diagnostics and SSG data share the regular quiet window.
  static let automaticWorkIdleDelayMilliseconds = 1_200

  /// AppKit has already coalesced the document binding. A visible outline
  /// needs only a short extra pause before its disabled controls can refresh.
  static let visibleOutlineIdleDelay: Duration = .milliseconds(160)

  static var automaticWorkIdleDelay: Duration {
    .milliseconds(automaticWorkIdleDelayMilliseconds)
  }

  static func allows(isAutomatic: Bool, isEnabled: Bool) -> Bool {
    !isAutomatic || isEnabled
  }
}

/// Prose and code use different typefaces: long-form writing reads best in a
/// proportional face, while code spans and fences always stay monospaced.
enum MarkdownEditorBodyFontStyle: String, CaseIterable, Identifiable {
  case proportional
  case serif
  case monospaced

  static let defaultStyle = MarkdownEditorBodyFontStyle.proportional

  var id: String { rawValue }

  var title: String {
    switch self {
    case .proportional: String(localized: "无衬线")
    case .serif: String(localized: "衬线")
    case .monospaced: String(localized: "等宽")
    }
  }

  static func resolved(rawValue: String?) -> MarkdownEditorBodyFontStyle {
    rawValue.flatMap(Self.init(rawValue:)) ?? defaultStyle
  }

  var previewDesign: Font.Design {
    switch self {
    case .proportional: .default
    case .serif: .serif
    case .monospaced: .monospaced
    }
  }
}

struct MarkdownEditorComfortConfiguration: Equatable {
  static let fontSizeRange = 12.0...24.0
  static let lineSpacingRange = 0.0...12.0
  static let bodyWidthRange = 560.0...1_200.0

  static let defaultFontSize = 16.0
  static let defaultLineSpacing = 4.0
  // This is the default cap, not a fixed canvas width. Existing values under
  // bodyWidthKey still override it, including an explicitly chosen 720 pt.
  static let defaultBodyWidth = 1_080.0
  static let defaultSpellCheckEnabled = false
  static let defaultParagraphFocusEnabled = false
  static let defaultWarmPaperBackgroundEnabled = false
  static let defaultAutomaticPairingEnabled = true
  static let defaultRealtimeAnalysisEnabled = MarkdownEditorComfortPreferences
    .defaultRealtimeAnalysisEnabled

  let fontSize: Double
  let lineSpacing: Double
  let bodyWidth: Double
  let bodyFontStyle: MarkdownEditorBodyFontStyle
  let spellCheckEnabled: Bool
  let paragraphFocusEnabled: Bool
  var typewriterModeEnabled: Bool { paragraphFocusEnabled }
  var currentParagraphHighlightEnabled: Bool { paragraphFocusEnabled }
  let warmPaperBackgroundEnabled: Bool
  let automaticPairingEnabled: Bool
  let accessibilityReduceMotionEnabled: Bool

  init(
    fontSize: Double = defaultFontSize,
    lineSpacing: Double = defaultLineSpacing,
    bodyWidth: Double = defaultBodyWidth,
    bodyFontStyle: MarkdownEditorBodyFontStyle = .defaultStyle,
    spellCheckEnabled: Bool = defaultSpellCheckEnabled,
    paragraphFocusEnabled: Bool = defaultParagraphFocusEnabled,
    warmPaperBackgroundEnabled: Bool = defaultWarmPaperBackgroundEnabled,
    automaticPairingEnabled: Bool = defaultAutomaticPairingEnabled,
    accessibilityReduceMotionEnabled: Bool = false
  ) {
    self.fontSize = fontSize.clamped(to: Self.fontSizeRange)
    self.lineSpacing = lineSpacing.clamped(to: Self.lineSpacingRange)
    self.bodyWidth = bodyWidth.clamped(to: Self.bodyWidthRange)
    self.bodyFontStyle = bodyFontStyle
    self.spellCheckEnabled = spellCheckEnabled
    self.paragraphFocusEnabled = paragraphFocusEnabled
    self.warmPaperBackgroundEnabled = warmPaperBackgroundEnabled
    self.automaticPairingEnabled = automaticPairingEnabled
    self.accessibilityReduceMotionEnabled = accessibilityReduceMotionEnabled
  }
}

extension Double {
  fileprivate func clamped(to range: ClosedRange<Double>) -> Double {
    min(max(self, range.lowerBound), range.upperBound)
  }
}
