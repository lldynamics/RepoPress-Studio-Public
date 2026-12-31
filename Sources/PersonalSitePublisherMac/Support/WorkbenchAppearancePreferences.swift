import SwiftUI

/// Local toolbar and palette state may be empty or from an older app.
/// Callers choose their defaults. A failed encode never writes partial JSON.
enum WorkbenchPreferenceJSON {
  static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) -> Value? {
    guard !data.isEmpty else { return nil }
    do {
      return try JSONDecoder().decode(type, from: data)
    } catch {
      return nil
    }
  }

  static func encode(_ value: some Encodable) -> Data? {
    do {
      return try JSONEncoder().encode(value)
    } catch {
      return nil
    }
  }
}

/// Fallback for non-sensitive UI preferences when the preferences service
/// accepts a change in memory but fails to persist it across launches.
enum WorkbenchPreferenceRecovery {
  static func location(home: URL, bundleID: String?, name: String) -> URL {
    home.appendingPathComponent("Library/Application Support", isDirectory: true)
      .appendingPathComponent(bundleID ?? "RepoPress", isDirectory: true)
      .appendingPathComponent(name)
  }

  static func read(_ url: URL) -> String? {
    do {
      return try String(contentsOf: url, encoding: .utf8)
    } catch {
      return nil
    }
  }

  static func record(_ value: String, at url: URL, flushed: Bool) {
    if flushed {
      _ = unlink(url.path)
      return
    }
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try value.write(to: url, atomically: true, encoding: .utf8)
    } catch {
      NSLog("Could not persist the interface preference. The current session retains it.")
    }
  }
}

enum WorkbenchTextScalePreference: String, CaseIterable, Identifiable {
  static let storageKey = "workbenchTextScaleV1"

  // A preferences service that refuses a write still reflects it in memory.
  // Keep only the last unsaved scale, scoped to this app and its current home.
  static let recoveryURL = recoveryLocation(
    home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
    bundleID: Bundle.main.bundleIdentifier)

  static func recoveryLocation(home: URL, bundleID: String?) -> URL {
    WorkbenchPreferenceRecovery.location(
      home: home, bundleID: bundleID, name: "unsaved-text-scale")
  }

  // Register once, before either AppStorage or the font tokens read the key.
  // Launch arguments and successfully persisted preferences take precedence.
  static let registeredStorageKey: String = {
    UserDefaults.standard.register(defaults: [storageKey: recoveredScale(at: recoveryURL).rawValue])
    return storageKey
  }()

  static func recoveredScale(at url: URL) -> Self {
    resolved(rawValue: WorkbenchPreferenceRecovery.read(url))
  }

  @MainActor
  static func recoverableSelection(
    _ selection: Binding<String>, recoveryURL: URL = recoveryURL,
    flush: @escaping () -> Bool = UserDefaults.standard.synchronize
  ) -> Binding<String> {
    Binding(
      get: { selection.wrappedValue },
      set: { value in
        guard let scale = Self(rawValue: value) else { return }
        selection.wrappedValue = value
        WorkbenchPreferenceRecovery.record(scale.rawValue, at: recoveryURL, flushed: flush())
      })
  }

  case standard
  case large
  case extraLarge
  case largest

  var id: String { rawValue }

  var scale: CGFloat {
    switch self {
    case .standard: return 1
    case .large: return 1.15
    case .extraLarge: return 1.3
    case .largest: return 1.5
    }
  }

  var title: String {
    (Double(scale)).formatted(.percent.precision(.fractionLength(0)))
  }

  static func resolved(rawValue: String?) -> Self {
    rawValue.flatMap(Self.init(rawValue:)) ?? .standard
  }
}

enum WorkbenchAppearanceMode: String, CaseIterable, Identifiable {
  static let storageKey = "workbenchAppearanceModeV1"

  case system
  case light
  case dark

  var id: String { rawValue }

  var title: String {
    switch self {
    case .system:
      return String(localized: "跟随系统")
    case .light:
      return String(localized: "浅色")
    case .dark:
      return String(localized: "深色")
    }
  }

  var iconName: String {
    switch self {
    case .system:
      return "circle.righthalf.filled"
    case .light:
      return "sun.max"
    case .dark:
      return "moon"
    }
  }

  var colorScheme: ColorScheme? {
    switch self {
    case .system:
      return nil
    case .light:
      return .light
    case .dark:
      return .dark
    }
  }

  static func resolved(rawValue: String?) -> WorkbenchAppearanceMode {
    rawValue.flatMap(Self.init(rawValue:)) ?? .system
  }
}

enum WorkbenchInterfaceDensity: String, CaseIterable, Identifiable {
  static let storageKey = "workbenchInterfaceDensityV1"

  case comfortable
  case compact

  var id: String { rawValue }

  var title: String {
    switch self {
    case .comfortable:
      return String(localized: "舒适")
    case .compact:
      return String(localized: "紧凑")
    }
  }

  var controlSize: ControlSize {
    switch self {
    case .comfortable:
      return .regular
    case .compact:
      return .small
    }
  }

  static func resolved(rawValue: String?) -> WorkbenchInterfaceDensity {
    rawValue.flatMap(Self.init(rawValue:)) ?? .comfortable
  }
}
