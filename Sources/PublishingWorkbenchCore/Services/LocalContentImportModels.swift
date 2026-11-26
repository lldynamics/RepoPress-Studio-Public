import Foundation
import PublishingCoreSupport

public struct LocalContentImportResult: Codable, Hashable, Sendable {
  public var importedDrafts: [ArticleDraft]
  public var skippedPaths: [String]
  public var issues: [LocalContentImportIssue]

  public init(
    importedDrafts: [ArticleDraft],
    skippedPaths: [String],
    issues: [LocalContentImportIssue] = []
  ) {
    self.importedDrafts = importedDrafts
    self.skippedPaths = skippedPaths
    self.issues = issues
  }
}

public struct LocalContentImportIssue: Codable, Hashable, Sendable {
  public enum Kind: String, Codable, Hashable, Sendable {
    case invalidPath
    case inaccessibleFile
    case unreadableDocument
    case repositoryAccessUnavailable
  }

  public var path: String
  public var kind: Kind
  public var message: String

  public init(path: String, kind: Kind, message: String) {
    self.path = path
    self.kind = kind
    self.message = message
  }
}

public struct LocalContentImportMergeSummary: Codable, Hashable, Sendable {
  public var insertedCount: Int
  public var updatedCount: Int
  public var skippedCount: Int

  public init(insertedCount: Int, updatedCount: Int, skippedCount: Int) {
    self.insertedCount = insertedCount
    self.updatedCount = updatedCount
    self.skippedCount = skippedCount
  }

  public var changedCount: Int {
    insertedCount + updatedCount
  }
}

public enum LocalContentImportProjectDocumentError: LocalizedError, Equatable, Sendable {
  case invalidRepositoryPath(String)
  case roundTripPathMismatch(String)

  public var errorDescription: String? {
    switch self {
    case .invalidRepositoryPath(let path):
      return CoreL10n.format("路径不是站点内容目录中的安全 Markdown 路径：%@", path)
    case .roundTripPathMismatch(let path):
      return CoreL10n.format("文章路径与当前站点发布规则不一致，无法建立项目文件绑定：%@", path)
    }
  }
}

/// The result of one content-import operation, including the outcome that
/// belongs to that exact invocation. Keeping this beside the merge summary
/// prevents operation history from inferring a result from the shared publish
/// banner, which may already describe a different action.
public struct LocalContentImportOperationResult: Hashable, Sendable {
  public let summary: LocalContentImportMergeSummary
  public let outcome: WorkbenchOperationLogOutcome

  public init(
    summary: LocalContentImportMergeSummary,
    outcome: WorkbenchOperationLogOutcome
  ) {
    self.summary = summary
    self.outcome = outcome
  }

  public static func empty(
    outcome: WorkbenchOperationLogOutcome
  ) -> LocalContentImportOperationResult {
    LocalContentImportOperationResult(
      summary: LocalContentImportMergeSummary(
        insertedCount: 0,
        updatedCount: 0,
        skippedCount: 0
      ),
      outcome: outcome
    )
  }
}
