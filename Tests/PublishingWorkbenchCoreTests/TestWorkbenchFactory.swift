import Foundation
import PublishingTestSupport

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
