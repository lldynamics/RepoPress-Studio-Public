import Foundation

// Supplies class metadata for the production helper without starting AppKit or an extension.
final class ShareViewController: NSObject {}

let arguments = CommandLine.arguments
let bundleURL = URL(fileURLWithPath: arguments[1])
let expected = try JSONDecoder().decode(
  [String: [String: String]].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[2])))
let requestedLanguage = arguments[3]
let language = requestedLanguage == "fr" ? "zh-Hans" : requestedLanguage
let bundle = Bundle(url: bundleURL)!
let localizedBundle = Bundle(
  url: bundleURL.appendingPathComponent("Contents/Resources/\(language).lproj"))!

for (key, values) in expected {
  precondition(ShareL10n.text(key, bundle: localizedBundle) == values[language])
  precondition(ShareL10n.text(key, bundle: bundle) == values[language])
}
let progress = ShareL10n.format(
  "正在保存第 %1$lld 项，共 %2$lld 项…", 2, 20, bundle: localizedBundle)
precondition(progress == (language == "en" ? "Saving 2 of 20…" : "正在保存第 2 项，共 20 项…"))
let message = "underlying error: 50% %@"
let partial = ShareL10n.format(
  "已暂存 %1$lld 项；其余内容未暂存：%2$@", 2, message, bundle: localizedBundle)
precondition(partial.contains("2") && partial.contains(message))
let success = ShareL10n.format(
  "%lld 项资料已放入待导入收件箱。打开 RepoPress 后会完成导入。", 20, bundle: localizedBundle)
precondition(success.contains("20") && !success.contains("%lld"))
precondition(
  ShareL10n.text("Missing localization fallback", bundle: localizedBundle)
    == "Missing localization fallback")
print("\(expected.count) keys; formatting and fallback passed (\(requestedLanguage))")
