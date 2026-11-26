import AppKit
import SwiftUI

enum WorkbenchAccentPalette: String, CaseIterable, Identifiable {
  static let storageKey = "workbenchAccentPaletteV1"

  case system
  case emerald
  case blue
  case violet
  case amber
  case rose
  case graphite

  var id: String { rawValue }

  var title: String {
    switch self {
    case .system:
      return String(localized: "跟随 macOS")
    case .emerald:
      return String(localized: "薄荷绿")
    case .blue:
      return String(localized: "海湾蓝")
    case .violet:
      return String(localized: "紫罗兰")
    case .amber:
      return String(localized: "琥珀黄")
    case .rose:
      return String(localized: "玫瑰红")
    case .graphite:
      return String(localized: "石墨灰")
    }
  }

  var color: Color {
    switch self {
    case .system:
      return Color(nsColor: .controlAccentColor)
    case .emerald:
      return Self.adaptive(
        light: (0.04, 0.56, 0.42),
        dark: (0.36, 0.82, 0.66),
        lightHighContrast: (0.00, 0.43, 0.31),
        darkHighContrast: (0.49, 0.93, 0.78)
      )
    case .blue:
      return Self.adaptive(
        light: (0.12, 0.47, 0.84),
        dark: (0.38, 0.68, 0.96),
        lightHighContrast: (0.02, 0.34, 0.68),
        darkHighContrast: (0.54, 0.78, 1.00)
      )
    case .violet:
      return Self.adaptive(
        light: (0.46, 0.27, 0.82),
        dark: (0.72, 0.59, 0.95),
        lightHighContrast: (0.34, 0.16, 0.68),
        darkHighContrast: (0.82, 0.72, 1.00)
      )
    case .amber:
      return Self.adaptive(
        light: (0.72, 0.40, 0.00),
        dark: (0.94, 0.67, 0.29),
        lightHighContrast: (0.57, 0.29, 0.00),
        darkHighContrast: (1.00, 0.77, 0.39)
      )
    case .rose:
      return Self.adaptive(
        light: (0.75, 0.22, 0.38),
        dark: (0.94, 0.48, 0.61),
        lightHighContrast: (0.61, 0.10, 0.27),
        darkHighContrast: (1.00, 0.61, 0.72)
      )
    case .graphite:
      return Self.adaptive(
        light: (0.42, 0.44, 0.47),
        dark: (0.72, 0.74, 0.77),
        lightHighContrast: (0.28, 0.30, 0.33),
        darkHighContrast: (0.84, 0.86, 0.89)
      )
    }
  }

  /// Scene-level tint. `.system` returns nil so native controls keep the macOS
  /// accent; tinting with a bridged `controlAccentColor` renders pop-up
  /// indicators in the wrong color.
  var tint: Color? {
    self == .system ? nil : color
  }

  /// Dark-safe fill for primary filled CTA buttons whose label is white in both
  /// light and dark appearances. Follows the user's selected accent palette so
  /// primary actions never clash with navigation and focus accents.
  var prominentActionFill: Color {
    switch self {
    case .system:
      return Self.systemProminentActionFill
    case .emerald:
      return WorkbenchTheme.primaryActionFill
    case .blue:
      return Self.adaptive(
        light: (0.10, 0.38, 0.72),
        dark: (0.13, 0.36, 0.68),
        lightHighContrast: (0.04, 0.28, 0.58),
        darkHighContrast: (0.09, 0.30, 0.58)
      )
    case .violet:
      return Self.adaptive(
        light: (0.40, 0.23, 0.72),
        dark: (0.37, 0.22, 0.66),
        lightHighContrast: (0.30, 0.14, 0.58),
        darkHighContrast: (0.28, 0.16, 0.56)
      )
    case .amber:
      return Self.adaptive(
        light: (0.58, 0.31, 0.00),
        dark: (0.52, 0.28, 0.02),
        lightHighContrast: (0.46, 0.22, 0.00),
        darkHighContrast: (0.42, 0.20, 0.00)
      )
    case .rose:
      return Self.adaptive(
        light: (0.66, 0.18, 0.33),
        dark: (0.58, 0.17, 0.31),
        lightHighContrast: (0.52, 0.09, 0.24),
        darkHighContrast: (0.46, 0.11, 0.24)
      )
    case .graphite:
      return Self.adaptive(
        light: (0.30, 0.32, 0.35),
        dark: (0.31, 0.33, 0.37),
        lightHighContrast: (0.20, 0.22, 0.25),
        darkHighContrast: (0.23, 0.25, 0.29)
      )
    }
  }

  private static let systemProminentActionFill = Color(
    nsColor: NSColor(name: nil) { appearance in
      var resolved = NSColor.controlAccentColor
      appearance.performAsCurrentDrawingAppearance {
        resolved = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? NSColor.controlAccentColor
      }
      guard let srgb = resolved.usingColorSpace(.sRGB) else {
        return NSColor(srgbRed: 0.10, green: 0.38, blue: 0.72, alpha: 1)
      }
      // Darken bright system accents (e.g. Yellow / Green) so white button labels stay >= 4.5:1.
      let luminance =
        0.2126 * srgb.redComponent + 0.7152 * srgb.greenComponent + 0.0722 * srgb.blueComponent
      if luminance > 0.34 {
        let scale = 0.34 / luminance
        return NSColor(
          srgbRed: srgb.redComponent * scale,
          green: srgb.greenComponent * scale,
          blue: srgb.blueComponent * scale,
          alpha: 1
        )
      }
      return srgb
    }
  )

  static func resolved(rawValue: String?) -> WorkbenchAccentPalette {
    rawValue.flatMap(WorkbenchAccentPalette.init(rawValue:)) ?? .emerald
  }

  static func selected(in defaults: UserDefaults = .standard) -> WorkbenchAccentPalette {
    resolved(rawValue: defaults.string(forKey: storageKey))
  }

  private static func adaptive(
    light: (red: CGFloat, green: CGFloat, blue: CGFloat),
    dark: (red: CGFloat, green: CGFloat, blue: CGFloat),
    lightHighContrast: (red: CGFloat, green: CGFloat, blue: CGFloat),
    darkHighContrast: (red: CGFloat, green: CGFloat, blue: CGFloat)
  ) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let components: (red: CGFloat, green: CGFloat, blue: CGFloat)
        switch appearance.bestMatch(from: [
          .accessibilityHighContrastAqua,
          .accessibilityHighContrastDarkAqua,
          .aqua,
          .darkAqua,
        ]) {
        case .accessibilityHighContrastDarkAqua:
          components = darkHighContrast
        case .accessibilityHighContrastAqua:
          components = lightHighContrast
        case .darkAqua:
          components = dark
        default:
          components = light
        }
        return NSColor(
          srgbRed: components.red,
          green: components.green,
          blue: components.blue,
          alpha: 1
        )
      }
    )
  }
}

private struct WorkbenchAccentColorKey: EnvironmentKey {
  static let defaultValue = WorkbenchAccentPalette.selected().color
}

private struct WorkbenchProminentActionFillKey: EnvironmentKey {
  static let defaultValue = WorkbenchAccentPalette.selected().prominentActionFill
}

extension EnvironmentValues {
  var workbenchAccentColor: Color {
    get { self[WorkbenchAccentColorKey.self] }
    set { self[WorkbenchAccentColorKey.self] = newValue }
  }

  var workbenchProminentActionFill: Color {
    get { self[WorkbenchProminentActionFillKey.self] }
    set { self[WorkbenchProminentActionFillKey.self] = newValue }
  }
}
