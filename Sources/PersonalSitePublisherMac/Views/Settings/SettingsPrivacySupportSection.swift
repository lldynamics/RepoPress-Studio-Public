import SwiftUI

struct SettingsPrivacySupportSection: View {
  var body: some View {
    Section("隐私与支持") {
      if let privacyPolicyURL = Self.privacyPolicyURL {
        Link(destination: privacyPolicyURL) {
          Label("隐私政策", systemImage: "hand.raised")
        }
        .help("在浏览器中打开隐私政策")
      }

      if let supportURL = Self.supportURL {
        Link(destination: supportURL) {
          Label("技术支持", systemImage: "questionmark.circle")
        }
        .help("在浏览器中打开技术支持页面")
      }
    }
  }

  private static var privacyPolicyURL: URL? {
    let path =
      usesChineseSupportPages
      ? "https://apps.chengjinfang.com/personal-site-publisher/privacy/"
      : "https://apps.chengjinfang.com/personal-site-publisher/privacy/en/"
    return URL(string: path)
  }

  private static var supportURL: URL? {
    let path =
      usesChineseSupportPages
      ? "https://apps.chengjinfang.com/personal-site-publisher/"
      : "https://apps.chengjinfang.com/personal-site-publisher/en/"
    return URL(string: path)
  }

  private static var usesChineseSupportPages: Bool {
    Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
  }
}
