import AppIntents
import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers

struct QueueWebpageForRepoPressIntent: AppIntent {
  static let title: LocalizedStringResource = "保存网页到 RepoPress"
  static var openAppWhenRun: Bool { true }
  static let description = IntentDescription("将 HTTPS 网页放入 RepoPress 资料库的待导入收件箱。")

  @Parameter(
    title: "网页地址",
    inputConnectionBehavior: .connectToPreviousIntentResult
  )
  var url: URL

  static var parameterSummary: some ParameterSummary {
    Summary("将 \(\.$url) 放入 RepoPress 收件箱")
  }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    guard
      url.scheme?.lowercased() == "https",
      url.host != nil,
      url.user == nil,
      url.password == nil,
      url.absoluteString.lengthOfBytes(using: .utf8) <= 16_384
    else {
      throw ShortcutIntakeError.invalidWebURL
    }
    try await ShortcutIntakeStore.stage(.webURL(url: url, title: nil))
    return .result(dialog: "已放入 RepoPress 待导入收件箱。")
  }
}

struct QueueDocumentForRepoPressIntent: AppIntent {
  static let title: LocalizedStringResource = "保存文件到 RepoPress"
  static var openAppWhenRun: Bool { true }
  static let description = IntentDescription("将受支持的文档或图片放入 RepoPress 资料库的待导入收件箱。")

  // This macOS 14 target uses identifier filtering because the typed API starts on macOS 15.
  @Parameter(
    title: "资料文件",
    supportedTypeIdentifiers: [
      "com.adobe.pdf",
      "public.plain-text",
      "public.html",
      "net.daringfireball.markdown",
      "public.jpeg",
      "public.png",
      "public.heic",
      "public.heif",
      "org.webmproject.webp",
    ],
    inputConnectionBehavior: .connectToPreviousIntentResult
  )
  var file: IntentFile

  static var parameterSummary: some ParameterSummary {
    Summary("将 \(\.$file) 放入 RepoPress 收件箱")
  }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let payload = try ShortcutIntakeStore.validatedFilePayload(from: file)
    try await ShortcutIntakeStore.stage(payload)
    return .result(dialog: "已放入 RepoPress 待导入收件箱。")
  }
}

struct QueueKnowledgeNoteForRepoPressIntent: AppIntent {
  static let title: LocalizedStringResource = "保存灵感到 RepoPress"
  static var openAppWhenRun: Bool { true }
  static let description = IntentDescription("将文本作为资料库原生笔记放入 RepoPress 的待导入收件箱。")

  @Parameter(title: "标题")
  var title: String

  @Parameter(
    title: "内容",
    inputConnectionBehavior: .connectToPreviousIntentResult
  )
  var text: String

  static var parameterSummary: some ParameterSummary {
    Summary("将 \(\.$title)：\(\.$text) 保存为 RepoPress 笔记")
  }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    try ShortcutIntakeStore.validateNote(text)
    try await ShortcutIntakeStore.stage(.note(text: text, title: title))
    return .result(dialog: "已放入 RepoPress 待导入收件箱。")
  }
}

struct RepoPressShortcutProvider: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: NewRepoPressArticleIntent(),
      phrases: ["在 \(.applicationName) 中新建文章"],
      shortTitle: "新建文章", systemImageName: "square.and.pencil"
    )
    AppShortcut(
      intent: PublishCurrentRepoPressArticleIntent(),
      phrases: ["用 \(.applicationName) 发布当前文章"],
      shortTitle: "发布当前文章", systemImageName: "paperplane"
    )
    AppShortcut(
      intent: OpenRepoPressSiteChecksIntent(),
      phrases: ["打开 \(.applicationName) 的站点检查"],
      shortTitle: "站点检查", systemImageName: "checkmark.shield"
    )
    AppShortcut(
      intent: QueueWebpageForRepoPressIntent(),
      phrases: [
        "用 \(.applicationName) 保存网页",
        "保存网页到 \(.applicationName)",
      ],
      shortTitle: "保存网页",
      systemImageName: "safari"
    )

    AppShortcut(
      intent: QueueDocumentForRepoPressIntent(),
      phrases: [
        "用 \(.applicationName) 保存资料文件",
        "保存文件到 \(.applicationName)",
      ],
      shortTitle: "保存文件",
      systemImageName: "doc.badge.plus"
    )

    AppShortcut(
      intent: QueueKnowledgeNoteForRepoPressIntent(),
      phrases: [
        "用 \(.applicationName) 保存灵感",
        "在 \(.applicationName) 中记录笔记",
      ],
      shortTitle: "保存灵感",
      systemImageName: "note.text.badge.plus"
    )

    AppShortcut(
      intent: SubscribeRSSFeedIntent(),
      phrases: [
        "在 \(.applicationName) 中订阅 RSS",
        "用 \(.applicationName) 订阅源",
      ],
      shortTitle: "订阅 RSS",
      systemImageName: "dot.radiowaves.left.and.right"
    )

    AppShortcut(
      intent: FetchUnreadRSSDigestIntent(),
      phrases: [
        "获取 \(.applicationName) 的 RSS 未读摘要",
        "查看 \(.applicationName) 未读文章",
      ],
      shortTitle: "RSS 未读摘要",
      systemImageName: "newspaper"
    )
  }
}

struct SubscribeRSSFeedIntent: AppIntent {
  static let title: LocalizedStringResource = "订阅 RSS 源"
  static let description = IntentDescription("向 RepoPress Studio 的 RSS 阅读器添加订阅源并打开。")
  static var openAppWhenRun: Bool { true }

  @Parameter(
    title: "订阅地址",
    inputConnectionBehavior: .connectToPreviousIntentResult
  )
  var url: URL

  static var parameterSummary: some ParameterSummary {
    Summary("在 RepoPress 中订阅 \(\.$url)")
  }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let validatedURL = try ShortcutIntakeStore.validatedRSSSubscriptionURL(url)
    try await openRSSSubscribeAction(feedURL: validatedURL)
    return .result(dialog: "已在 RepoPress 中发起 RSS 订阅。")
  }
}

struct FetchUnreadRSSDigestIntent: AppIntent {
  static let title: LocalizedStringResource = "获取 RSS 未读摘要"
  static let description = IntentDescription("读取 RepoPress 共享容器中的未读 RSS 摘要并返回近期未读列表。")
  static var openAppWhenRun: Bool { false }

  func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
    guard let snapshot = try ShortcutIntakeStore.loadSharedUnreadDigest() else {
      return .result(
        value: "",
        dialog: "暂无可用的 RSS 未读摘要，请先打开一次 RepoPress。"
      )
    }
    guard snapshot.totalUnreadCount > 0, !snapshot.topUnreadItems.isEmpty else {
      return .result(
        value: "",
        dialog: "当前没有未读 RSS 文章。"
      )
    }
    let header = String(
      format: String(localized: "共 %lld 篇未读 RSS 文章"),
      Int64(snapshot.totalUnreadCount)
    )
    let lines = snapshot.topUnreadItems.map { item in
      "- \(item.feedTitle): \(item.title)"
    }
    let summaryText = ([header] + lines).joined(separator: "\n")
    return .result(value: summaryText, dialog: "已获取 RSS 未读摘要。")
  }
}

struct NewRepoPressArticleIntent: AppIntent {
  static let title: LocalizedStringResource = "新建 RepoPress 文章"
  static let description = IntentDescription("打开 RepoPress Studio，在当前站点创建新草稿。")
  static var openAppWhenRun: Bool { true }

  func perform() async throws -> some IntentResult {
    try await openWorkbenchAction(host: "new-article")
    return .result()
  }
}

struct PublishCurrentRepoPressArticleIntent: AppIntent {
  static let title: LocalizedStringResource = "发布 RepoPress 当前文章"
  static let description = IntentDescription("打开当前窗口所选文章的发布检查与确认界面。")
  static var openAppWhenRun: Bool { true }

  func perform() async throws -> some IntentResult {
    try await openWorkbenchAction(host: "publish-current")
    return .result()
  }
}

struct OpenRepoPressSiteChecksIntent: AppIntent {
  static let title: LocalizedStringResource = "打开 RepoPress 站点检查"
  static let description = IntentDescription("打开 RepoPress Studio 当前站点的检查页面。")
  static var openAppWhenRun: Bool { true }

  func perform() async throws -> some IntentResult {
    try await openWorkbenchAction(host: "site-checks")
    return .result()
  }
}

@MainActor
private func openWorkbenchAction(host: String) throws {
  guard NSWorkspace.shared.open(try workbenchURL(host: host)) else {
    throw ShortcutIntakeError.workbenchUnavailable
  }
}

@MainActor
private func openRSSSubscribeAction(feedURL: URL) throws {
  var components = URLComponents()
  components.scheme = "repopress"
  components.host = "subscribe"
  components.queryItems = [URLQueryItem(name: "url", value: feedURL.absoluteString)]
  guard let url = components.url else {
    throw ShortcutIntakeError.invalidRSSFeedURL
  }
  guard NSWorkspace.shared.open(url) else {
    throw ShortcutIntakeError.workbenchUnavailable
  }
}

private func workbenchURL(host: String) throws -> URL {
  var components = URLComponents()
  components.scheme = "repopress"
  components.host = host
  guard let url = components.url else { throw ShortcutIntakeError.invalidWebURL }
  return url
}

private enum ShortcutIntakeStore {
  static let maximumFileByteCount = 50 * 1_024 * 1_024
  static let maximumImageByteCount = 25 * 1_024 * 1_024
  static let maximumTextByteCount = 1 * 1_024 * 1_024
  private static let appGroupIdentifier = "3H8UVVUCP3.com.jinfang.repopress.intake"
  private static let notificationName = Notification.Name("com.jinfang.repopress.intake.ready")
  private static let supportedFilenameExtensions: Set<String> = [
    "pdf", "md", "markdown", "mdx", "txt", "text", "html", "htm",
    "jpg", "jpeg", "png", "heic", "heif", "webp",
  ]

  static func validatedFilePayload(from file: IntentFile) throws -> ShortcutIntakePayload {
    let safeName = try validatedFileName(file.filename)
    guard isSupported(file) else {
      throw ShortcutIntakeError.unsupportedFile
    }
    let maximumByteCount = isImage(file) ? maximumImageByteCount : maximumFileByteCount

    if let fileURL = file.fileURL {
      let values = try fileURL.resourceValues(
        forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
      )
      guard values.isRegularFile == true, values.isSymbolicLink != true,
        let fileSize = values.fileSize, fileSize > 0, fileSize <= maximumByteCount
      else {
        throw ShortcutIntakeError.fileLimitExceeded
      }
      return .fileURL(url: fileURL, fileName: safeName, maximumByteCount: maximumByteCount)
    }

    let data = file.data
    guard !data.isEmpty, data.count <= maximumByteCount else {
      throw ShortcutIntakeError.fileLimitExceeded
    }
    return .file(data: data, fileName: safeName)
  }

  static func validateNote(_ text: String) throws {
    let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard
      !normalized.isEmpty,
      normalized.lengthOfBytes(using: .utf8) <= maximumTextByteCount
    else {
      throw ShortcutIntakeError.invalidNote
    }
  }

  static func validatedRSSSubscriptionURL(_ url: URL) throws -> URL {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased()
    else {
      throw ShortcutIntakeError.invalidRSSFeedURL
    }
    if scheme == "feed" {
      if components.host == nil,
        let nested = URL(string: components.path),
        let nestedScheme = nested.scheme?.lowercased(),
        nestedScheme == "http" || nestedScheme == "https"
      {
        return try validatedRSSSubscriptionURL(nested)
      }
      guard components.user == nil, components.password == nil, components.fragment == nil,
        let host = components.host, !host.isEmpty
      else {
        throw ShortcutIntakeError.invalidRSSFeedURL
      }
      var rewritten = components
      rewritten.scheme = "https"
      guard let candidate = rewritten.url else {
        throw ShortcutIntakeError.invalidRSSFeedURL
      }
      return try validatedRSSSubscriptionURL(candidate)
    }
    guard scheme == "http" || scheme == "https",
      let host = components.host, !host.isEmpty,
      components.user == nil, components.password == nil,
      let normalized = components.url,
      normalized.absoluteString.lengthOfBytes(using: .utf8) <= 16_384
    else {
      throw ShortcutIntakeError.invalidRSSFeedURL
    }
    return normalized
  }

  static func loadSharedUnreadDigest() throws -> ShortcutUnreadDigestSnapshot? {
    let fileManager = FileManager.default
    guard
      let groupURL = fileManager.containerURL(
        forSecurityApplicationGroupIdentifier: appGroupIdentifier
      )
    else {
      throw ShortcutIntakeError.appGroupUnavailable
    }
    let rssDirectoryURL = groupURL.appendingPathComponent("RSSReader", isDirectory: true)
    let digestURL = rssDirectoryURL.appendingPathComponent("unread_digest.json", isDirectory: false)
    guard fileManager.fileExists(atPath: digestURL.path) else {
      return nil
    }
    let dirValues = try rssDirectoryURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    let fileValues = try digestURL.resourceValues(
      forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
    )
    guard dirValues.isDirectory == true, dirValues.isSymbolicLink != true,
      fileValues.isRegularFile == true, fileValues.isSymbolicLink != true
    else {
      throw ShortcutIntakeError.appGroupUnavailable
    }
    if let fileSize = fileValues.fileSize, fileSize > maximumTextByteCount {
      throw ShortcutIntakeError.digestTooLarge
    }
    let data = try Data(contentsOf: digestURL)
    guard data.count <= maximumTextByteCount else {
      throw ShortcutIntakeError.digestTooLarge
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(ShortcutUnreadDigestSnapshot.self, from: data)
  }

  static func stage(_ payload: ShortcutIntakePayload) async throws {
    try await Task.detached(priority: .userInitiated) {
      try stageSynchronously(payload)
    }.value
  }

  private static func stageSynchronously(_ payload: ShortcutIntakePayload) throws {
    let fileManager = FileManager.default
    guard
      let groupURL = fileManager.containerURL(
        forSecurityApplicationGroupIdentifier: appGroupIdentifier
      )
    else {
      throw ShortcutIntakeError.appGroupUnavailable
    }

    let inboxURL = groupURL.appendingPathComponent("Inbox", isDirectory: true)
    let identifier = UUID().uuidString
    let pendingURL = inboxURL.appendingPathComponent(".\(identifier).pending", isDirectory: true)
    let finalURL = inboxURL.appendingPathComponent(identifier, isDirectory: true)

    do {
      try fileManager.createDirectory(at: inboxURL, withIntermediateDirectories: true)
      try fileManager.createDirectory(at: pendingURL, withIntermediateDirectories: false)

      let manifest: ShortcutIntakeManifest
      switch payload {
      case .webURL(let url, let title):
        manifest = .init(
          kind: .webURL, url: url.absoluteString, title: title.map { String($0.prefix(200)) })
      case .note(let text, let title):
        try validateNote(text)
        manifest = .init(kind: .note, title: title.map { String($0.prefix(200)) }, text: text)
      case .file(let data, let fileName):
        let safeName = try validatedFileName(fileName)
        guard !data.isEmpty, data.count <= maximumFileByteCount else {
          throw ShortcutIntakeError.fileLimitExceeded
        }
        let storedFileName = "payload.\((safeName as NSString).pathExtension.lowercased())"
        try data.write(
          to: pendingURL.appendingPathComponent(storedFileName, isDirectory: false),
          options: .atomic
        )
        manifest = .init(
          kind: .file,
          fileName: safeName,
          storedFileName: storedFileName
        )
      case .fileURL(let sourceURL, let fileName, let maximumByteCount):
        let safeName = try validatedFileName(fileName)
        let storedFileName = "payload.\((safeName as NSString).pathExtension.lowercased())"
        let destinationURL = pendingURL.appendingPathComponent(storedFileName, isDirectory: false)
        try copyRegularFileStream(
          from: sourceURL,
          to: destinationURL,
          maximumByteCount: maximumByteCount
        )
        manifest = .init(
          kind: .file,
          fileName: safeName,
          storedFileName: storedFileName
        )
      }

      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try encoder.encode(manifest).write(
        to: pendingURL.appendingPathComponent("manifest.json", isDirectory: false),
        options: .atomic
      )

      try fileManager.moveItem(at: pendingURL, to: finalURL)
      DistributedNotificationCenter.default().postNotificationName(
        notificationName,
        object: nil,
        userInfo: nil,
        deliverImmediately: true
      )
    } catch {
      do {
        try fileManager.removeItem(at: pendingURL)
      } catch {
        // Best-effort temporary cleanup on failure.
      }
      throw error
    }
  }

  private static func copyRegularFileStream(
    from sourceURL: URL,
    to destinationURL: URL,
    maximumByteCount: Int
  ) throws {
    let sourceFD = sourceURL.path.withCString {
      Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    }
    guard sourceFD >= 0 else { throw ShortcutIntakeError.unsupportedFile }
    defer { Darwin.close(sourceFD) }

    var sourceInfo = stat()
    guard Darwin.fstat(sourceFD, &sourceInfo) == 0,
      (sourceInfo.st_mode & S_IFMT) == S_IFREG,
      sourceInfo.st_size > 0,
      sourceInfo.st_size <= Int64(maximumByteCount)
    else {
      throw ShortcutIntakeError.fileLimitExceeded
    }

    let destFD = destinationURL.path.withCString {
      Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
    }
    guard destFD >= 0 else { throw ShortcutIntakeError.appGroupUnavailable }
    defer { Darwin.close(destFD) }

    var totalWritten = 0
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
      let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> ssize_t in
        guard let base = rawBuffer.baseAddress else { return -1 }
        return Darwin.read(sourceFD, base, rawBuffer.count)
      }
      if bytesRead < 0 {
        if errno == EINTR { continue }
        throw ShortcutIntakeError.unsupportedFile
      }
      if bytesRead == 0 { break }
      guard totalWritten + bytesRead <= maximumByteCount else {
        throw ShortcutIntakeError.fileLimitExceeded
      }
      var writtenOffset = 0
      while writtenOffset < bytesRead {
        let count = buffer.withUnsafeBytes { rawBuffer -> ssize_t in
          guard let base = rawBuffer.baseAddress else { return -1 }
          return Darwin.write(destFD, base.advanced(by: writtenOffset), bytesRead - writtenOffset)
        }
        if count < 0 {
          if errno == EINTR { continue }
          throw ShortcutIntakeError.appGroupUnavailable
        }
        writtenOffset += count
      }
      totalWritten += bytesRead
    }
    guard totalWritten > 0 else { throw ShortcutIntakeError.fileLimitExceeded }
  }

  private static func isSupported(_ file: IntentFile) -> Bool {
    let ext = (file.filename as NSString).pathExtension.lowercased()
    guard supportedFilenameExtensions.contains(ext) else {
      return false
    }
    if ext == "mdx" { return true }
    guard let type = file.type else { return true }
    return type.conforms(to: .pdf)
      || type.conforms(to: .plainText)
      || type.conforms(to: .html)
      || type.identifier == "net.daringfireball.markdown"
      || type.conforms(to: .jpeg)
      || type.conforms(to: .png)
      || type.conforms(to: .heic)
      || type.conforms(to: .heif)
      || type.conforms(to: .webP)
  }

  private static func isImage(_ file: IntentFile) -> Bool {
    if let type = file.type, type.conforms(to: .image) { return true }
    return ["jpg", "jpeg", "png", "heic", "heif", "webp"].contains(
      (file.filename as NSString).pathExtension.lowercased()
    )
  }

  private static func validatedFileName(_ fileName: String) throws -> String {
    let safeName = (fileName as NSString).lastPathComponent
    let extensionName = (safeName as NSString).pathExtension.lowercased()
    guard
      !safeName.isEmpty,
      safeName != ".",
      safeName != "..",
      supportedFilenameExtensions.contains(extensionName)
    else {
      throw ShortcutIntakeError.unsupportedFile
    }
    return safeName
  }
}

private enum ShortcutIntakePayload: Sendable {
  case webURL(url: URL, title: String?)
  case file(data: Data, fileName: String)
  case fileURL(url: URL, fileName: String, maximumByteCount: Int)
  case note(text: String, title: String?)
}

private struct ShortcutIntakeManifest: Encodable {
  enum Kind: String, Encodable {
    case webURL
    case file
    case note
  }

  let version = 1
  let kind: Kind
  let url: String?
  let title: String?
  let text: String?
  let fileName: String?
  let storedFileName: String?
  let createdAt: Date

  init(
    kind: Kind,
    url: String? = nil,
    title: String? = nil,
    text: String? = nil,
    fileName: String? = nil,
    storedFileName: String? = nil,
    createdAt: Date = Date()
  ) {
    self.kind = kind
    self.url = url
    self.title = title
    self.text = text
    self.fileName = fileName
    self.storedFileName = storedFileName
    self.createdAt = createdAt
  }
}

private struct ShortcutUnreadDigestSnapshot: Decodable {
  struct Item: Decodable {
    let id: String
    let title: String
    let feedTitle: String
    let publishedAt: Date?
  }

  let updatedAt: Date?
  let totalUnreadCount: Int
  let topUnreadItems: [Item]
}

private enum ShortcutIntakeError: LocalizedError {
  case appGroupUnavailable
  case digestTooLarge
  case fileLimitExceeded
  case invalidNote
  case invalidRSSFeedURL
  case invalidWebURL
  case unsupportedFile
  case workbenchUnavailable

  var errorDescription: String? {
    switch self {
    case .appGroupUnavailable:
      return String(localized: "无法访问 RepoPress 共享收件箱。")
    case .digestTooLarge:
      return String(localized: "RSS 未读摘要文件体积过大，无法读取。")
    case .fileLimitExceeded:
      return String(localized: "文件为空或超过 50 MB；图片不得超过 25 MB，未加入收件箱。")
    case .invalidNote:
      return String(localized: "备忘不能为空，且正文不能超过 1 MB。")
    case .invalidRSSFeedURL:
      return String(localized: "只支持无账号信息且不超过 16 KB 的 HTTP、HTTPS 或 feed:// 订阅地址。")
    case .invalidWebURL:
      return String(localized: "只支持无账号信息且不超过 16 KB 的 HTTPS 网页地址。")
    case .unsupportedFile:
      return String(localized: "仅支持 PDF、Markdown、文本、HTML 和常见图片文件。")
    case .workbenchUnavailable:
      return String(localized: "无法打开 RepoPress Studio。请确认应用已安装并重试。")
    }
  }
}
