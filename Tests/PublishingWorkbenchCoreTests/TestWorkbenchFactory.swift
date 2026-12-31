import CoreGraphics
import Foundation
import ImageIO
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingKnowledgeCore
import PublishingTestSupport
import XCTest

@testable import PublishingWorkbenchCore

enum TestWorkbenchFactory {
  static func temporaryDirectoryURL(prefix: String = "PersonalSitePublisherMacTests") throws -> URL
  {
    let directory = TestTemporaryDirectory.rootURL
      .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  static func temporaryPersistenceURL(prefix: String = "PersonalSitePublisherMacTests") throws
    -> URL
  {
    try temporaryDirectoryURL(prefix: prefix).appendingPathComponent("workbench.json")
  }

  static func persistence(
    fileURL: URL? = nil,
    prefix: String = "PersonalSitePublisherMacTests"
  ) throws -> WorkbenchPersistence {
    if let fileURL {
      return WorkbenchPersistence(fileURL: fileURL)
    }
    return WorkbenchPersistence(fileURL: try temporaryPersistenceURL(prefix: prefix))
  }

  @MainActor
  static func makeStore(
    fileURL: URL? = nil,
    prefix: String = "PersonalSitePublisherMacTests"
  ) throws -> WorkbenchStore {
    WorkbenchStore(
      persistence: try persistence(fileURL: fileURL, prefix: prefix),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
  }

  static func makePNG(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard
      let context = CGContext(
        data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else { throw CocoaError(.fileWriteUnknown) }
    context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
    guard let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data, "public.png" as CFString, 1, nil
      )
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return data as Data
  }

  static func repositoryReportWithDeploymentAndGitIssues() -> RepositoryScanReport {
    RepositoryScanReport(
      rootPath: "/tmp/site-backup",
      detectedKind: .hugo,
      expectedKind: .zola,
      hasGitDirectory: false,
      contentRootExists: false,
      assetRootExists: false,
      markdownFileCount: 0,
      imageFileCount: 0,
      changedFiles: [],
      preflightIssues: [
        .init(
          severity: .warning, title: "站点类型可能不一致", message: "配置为 Zola，扫描到 Hugo。", field: "siteKind"),
        .init(
          severity: .warning, title: "未发现 .git", message: "当前目录不是 Git 工作树。", field: "repository"),
        .init(severity: .error, title: "内容目录不存在", message: "content", field: "contentRoot"),
        .init(severity: .warning, title: "图片目录不存在", message: "static", field: "assetRoot"),
      ]
    )
  }

  static func commitKnowledgeDocument(
    title: String,
    text: String,
    sourceURL: URL? = nil,
    allowsRemoteAIUse: Bool,
    library: KnowledgeLibraryService
  ) async throws -> UUID {
    let hash = KnowledgeChunkingService.contentHash(for: text)
    let candidate = KnowledgeImportCandidate(
      kind: .markdown,
      title: title,
      sourceURL: sourceURL,
      sourceName: "\(title).md",
      allowsRemoteAIUse: allowsRemoteAIUse,
      originalContentHash: hash,
      normalizedText: text,
      normalizedContentHash: hash,
      sections: [KnowledgeExtractedSection(headingPath: title, text: text)]
    )
    let preview = KnowledgeImportPreview(sourceName: "fixture", candidates: [candidate])
    let result = try await library.commit(preview)
    return try XCTUnwrap(result.documentIDs.first)
  }
}

/// Test credential stores never read or write the developer's login Keychain;
/// `check_test_isolation.py` requires them wherever production defaults would.
extension KeychainTokenStore {
  static func inMemoryAI() -> KeychainTokenStore {
    inMemory(accountPrefix: "ai-provider")
  }

  static func inMemoryRepository() -> KeychainTokenStore {
    inMemory(accountPrefix: "repository-provider")
  }

  static func inMemoryDeployment() -> KeychainTokenStore {
    inMemory(accountPrefix: "deployment-provider")
  }

  private static func inMemory(accountPrefix: String) -> KeychainTokenStore {
    KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.\(accountPrefix).\(UUID().uuidString)",
      accountPrefix: accountPrefix, inMemory: true)
  }
}

func temporaryDirectoryURL(prefix: String = "PersonalSitePublisherMacTests") throws -> URL {
  try TestWorkbenchFactory.temporaryDirectoryURL(prefix: prefix)
}

func temporaryPersistenceURL(prefix: String = "PersonalSitePublisherMacTests") throws -> URL {
  try TestWorkbenchFactory.temporaryPersistenceURL(prefix: prefix)
}
