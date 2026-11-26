import CryptoKit
import Foundation
import PublishingKnowledgeCore

@MainActor
extension ExternalKnowledgeImportCoordinator {
  static func applyingPreferredTitle(
    _ preferredTitle: String?,
    to preview: KnowledgeImportPreview
  ) -> KnowledgeImportPreview {
    guard let rawTitle = preferredTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
      !rawTitle.isEmpty
    else {
      return preview
    }
    var updated = preview
    if !updated.candidates.isEmpty {
      updated.candidates[0].title = String(rawTitle.prefix(200))
    }
    return updated
  }

  func resultSummary(_ result: KnowledgeImportResult) -> String {
    String(
      format: String(localized: "资料库已保存：新增 %lld，更新 %lld，跳过 %lld。"),
      Int64(result.insertedCount),
      Int64(result.updatedCount),
      Int64(result.skippedCount)
    )
  }

  func validatedFileName(_ fileName: String) throws -> String {
    let name = (fileName as NSString).lastPathComponent
    let ext = (name as NSString).pathExtension.lowercased()
    let supported = Set([
      "pdf", "md", "markdown", "mdx", "txt", "text", "html", "htm",
      "jpg", "jpeg", "png", "heic", "heif", "webp",
    ])
    guard !name.isEmpty, name != ".", name != "..", supported.contains(ext) else {
      throw ExternalKnowledgeImportError.unsupportedFile
    }
    return name
  }

  static func sharedImportIdentity(
    inboxID: UUID,
    manifest: Data,
    fileData: Data? = nil
  ) async throws -> KnowledgeSharedImportIdentity {
    try await Task.detached(priority: .userInitiated) {
      let canonicalManifest = try JSONSerialization.data(
        withJSONObject: JSONSerialization.jsonObject(with: manifest), options: [.sortedKeys])
      var hasher = SHA256()
      hasher.update(data: canonicalManifest)
      if let fileData { hasher.update(data: fileData) }
      return KnowledgeSharedImportIdentity(
        inboxID: inboxID,
        payloadHash: hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }.value
  }
}

struct InboxManifest: Decodable {
  enum Kind: String, Decodable {
    case webURL
    case rssSubscription
    case file
    case note
  }

  let version: Int
  let kind: Kind
  let url: String?
  let title: String?
  let text: String?
  let fileName: String?
  let storedFileName: String?
  let tags: [String]?
  let folderID: String?
  let folderName: String?
  let unfiled: Bool?
  let annotation: String?
}

enum ExternalKnowledgeImportError: LocalizedError {
  case dataRootUnavailable
  case invalidWebURL
  case invalidNote
  case unsupportedFile
  case fileLimitExceeded
  case invalidInboxItem
  case libraryWriteFailed(String)

  var errorDescription: String? {
    switch self {
    case .dataRootUnavailable:
      String(localized: "请先打开 RepoPress 并设置数据文件夹。")
    case .invalidWebURL:
      String(localized: "只支持无账号信息且不超过 16 KB 的 HTTPS 网页地址。")
    case .invalidNote:
      String(localized: "备忘不能为空，且正文不能超过 1 MB。")
    case .unsupportedFile:
      String(localized: "此文件类型不受资料库支持。")
    case .fileLimitExceeded:
      String(localized: "文件为空或超过 50 MB。")
    case .invalidInboxItem:
      String(localized: "系统共享暂存内容不完整或不受支持。")
    case .libraryWriteFailed(let detail):
      detail
    }
  }
}
