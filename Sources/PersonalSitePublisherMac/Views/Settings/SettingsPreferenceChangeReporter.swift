import SwiftUI

/// Reports an applied preference, without claiming that UserDefaults has
/// synchronously committed it to disk.
struct SettingsPreferenceChangeAction: Sendable {
  let perform: @MainActor @Sendable () -> Void
}

private struct SettingsPreferenceChangeActionKey: EnvironmentKey {
  static let defaultValue: SettingsPreferenceChangeAction? = nil
}

extension EnvironmentValues {
  var settingsPreferenceChangeAction: SettingsPreferenceChangeAction? {
    get { self[SettingsPreferenceChangeActionKey.self] }
    set { self[SettingsPreferenceChangeActionKey.self] = newValue }
  }
}

private struct SettingsPreferenceChangeReporter<Value: Equatable>: ViewModifier {
  @Environment(\.settingsPreferenceChangeAction) private var action
  let value: Value

  func body(content: Content) -> some View {
    content.onChange(of: value) { _, _ in action?.perform() }
  }
}

extension View {
  func reportSettingsPreferenceChanges<Value: Equatable>(_ value: Value) -> some View {
    modifier(SettingsPreferenceChangeReporter(value: value))
  }
}
