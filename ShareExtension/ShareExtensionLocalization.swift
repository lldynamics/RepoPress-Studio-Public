import Foundation

enum ShareL10n {
  // The extension runs inside another app's process; Bundle.main may be the host.
  static var resourceBundle: Bundle { Bundle(for: ShareViewController.self) }

  static func text(_ key: String, bundle: Bundle = resourceBundle) -> String {
    bundle.localizedString(forKey: key, value: key, table: "Localizable")
  }

  static func format(
    _ key: String, _ arguments: CVarArg..., bundle: Bundle = resourceBundle
  ) -> String {
    String(format: text(key, bundle: bundle), locale: Locale.current, arguments: arguments)
  }
}
