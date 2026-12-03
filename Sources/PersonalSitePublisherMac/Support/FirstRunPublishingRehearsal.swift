import Foundation
import PublishingGitCore
import PublishingMarkdownCore

struct FirstRunPublishingRehearsal: Sendable {
  struct Review: Equatable, Sendable {
    fileprivate let articleSource: String
    let filePath: String
    let diff: String
  }

  struct Receipt: Equatable, Sendable {
    let commit: String
  }

  enum Failure: LocalizedError {
    case invalidMarkdown
    case missingGit
    case gitFailed(String)
    case reviewChanged

    var errorDescription: String? {
      switch self {
      case .invalidMarkdown:
        return String(localized: "请输入示例正文，最多可使用 32 KB。")
      case .missingGit:
        return FirstRunPublishingReadiness.gitUnavailable
      case .gitFailed(let detail):
        return String(format: String(localized: "示例仓库操作未完成：%@"), detail)
      case .reviewChanged:
        return String(localized: "示例文件的差异已变化，请返回重新审阅。")
      }
    }
  }

  static let maximumMarkdownBytes = 32 * 1024
  static let title = String(localized: "我的第一篇文章")
  static let startingMarkdown = String(
    localized: "这是我的第一篇文章。\n\n## 写下一点新内容\n\n预览这篇文章，然后看看 Git 会记录哪些改动。"
  )
  static let slug = "first-post"
  private static let filePath = "content/posts/first-post.md"
  private static let theme = """
    :root { color-scheme: light dark; font: 16px -apple-system, system-ui, sans-serif; }
    body { margin: 0; background: Canvas; color: CanvasText; }
    main { max-width: 38rem; padding: 1.5rem 2rem; margin: auto; overflow-wrap: anywhere; }
    h1 { border-bottom: 2px solid #438370; padding-bottom: .6em; }
    p, li { line-height: 1.65; }
    pre { overflow: auto; padding: .8em; background: color-mix(in srgb, CanvasText 8%, Canvas); }
    """

  var temporaryDirectory = FileManager.default.temporaryDirectory
  private let git = GitCommandRunner(timeout: 8, maximumOutputBytes: 131_072)

  static func canReview(_ markdown: String) -> Bool {
    markdown.utf8.count <= maximumMarkdownBytes
      && !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !markdown.utf8.contains(0)
  }

  static func previewHTML(markdown: String) -> String {
    let body = MarkdownHTMLRenderingService.renderBody(markdown)
    return """
      <!doctype html><html><head><meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy"
        content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
      <style>\(theme)</style></head><body><main>
      <h1>\(MarkupEscaping.html(title))</h1>\(body)
      </main></body></html>
      """
  }

  func prepare(markdown: String) async throws -> Review {
    guard Self.canReview(markdown) else { throw Failure.invalidMarkdown }
    let source = Self.renderSource(markdown: markdown)
    return try await withRepository { root in
      let diff = try await stage(articleSource: source, in: root)
      return Review(articleSource: source, filePath: Self.filePath, diff: diff)
    }
  }

  func confirm(_ review: Review) async throws -> Receipt {
    try await withRepository { root in
      guard review.filePath == Self.filePath,
        try await stage(articleSource: review.articleSource, in: root) == review.diff
      else { throw Failure.reviewChanged }
      _ = try await run(
        ["commit", "--quiet", "-m", "Rehearse publishing the sample article"], in: root)
      let commit = try await run(["rev-parse", "--short", "HEAD"], in: root)
        .trimmingCharacters(in: .newlines)
      return Receipt(commit: commit)
    }
  }

  private func withRepository<Result>(
    _ operation: (URL) async throws -> Result
  ) async throws -> Result {
    try Task.checkCancellation()
    let files = FileManager.default
    guard files.isExecutableFile(atPath: git.executableURL.path) else { throw Failure.missingGit }
    let root = temporaryDirectory.appendingPathComponent(
      "repopress-publish-rehearsal-\(UUID().uuidString)", isDirectory: true)
    try files.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer {
      do {
        try files.removeItem(at: root)
      } catch {
        // Temporary rehearsal directory cleanup is best-effort.
      }
    }

    _ = try await run(["init", "--quiet", "--initial-branch=main", "--template="], in: root)
    let template = """
      <!doctype html><html><head><meta charset="utf-8">
      <link rel="stylesheet" href="/theme.css"></head><body><main>
      {% block content %}<h1>Sample site</h1>{% endblock content %}
      </main></body></html>
      """
    let articleTemplate = """
      {% extends "index.html" %}{% block content %}
      <h1>{{ page.title }}</h1>{{ page.content | safe }}{% endblock content %}
      """
    for (path, text) in [
      ("zola.toml", "base_url = \"https://rehearsal.invalid\"\n"),
      ("templates/index.html", template),
      ("templates/page.html", articleTemplate),
      ("static/theme.css", Self.theme),
    ] {
      try write(text, to: path, in: root)
    }
    _ = try await run(["add", "--", "zola.toml", "templates", "static"], in: root)
    _ = try await run(["commit", "--quiet", "-m", "Create sample site"], in: root)
    return try await operation(root)
  }

  private func stage(articleSource: String, in root: URL) async throws -> String {
    try write(articleSource, to: Self.filePath, in: root)
    _ = try await run(["add", "--", Self.filePath], in: root)
    return try await run(
      ["diff", "--cached", "--no-color", "--no-ext-diff", "--no-textconv", "--", Self.filePath],
      in: root)
  }

  private func write(_ text: String, to path: String, in root: URL) throws {
    try Task.checkCancellation()
    let destination = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: destination, options: .atomic)
  }

  private func run(_ arguments: [String], in root: URL) async throws -> String {
    try Task.checkCancellation()
    let result = await git.runInDisposableRepository(arguments, rootURL: root)
    try Task.checkCancellation()
    guard result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated else {
      if result.terminationStatus == 127 || result.output.contains("xcode-select") {
        throw Failure.missingGit
      }
      let detail = result.output.isEmpty ? String(result.terminationStatus) : result.output
      throw Failure.gitFailed(String(detail.prefix(400)))
    }
    return result.standardOutput
  }
}
