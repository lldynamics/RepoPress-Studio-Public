import PublishingGitCore

public struct KeychainTokenCleanupIssue: Hashable, Sendable {
  public var credential: String
  public var message: String

  public init(credential: String, message: String) {
    self.credential = credential
    self.message = message
  }
}

public struct KeychainTokenMutationReport: Hashable, Sendable {
  public var cleanupIssues: [KeychainTokenCleanupIssue]

  public init(cleanupIssues: [KeychainTokenCleanupIssue] = []) {
    self.cleanupIssues = cleanupIssues
  }

  public var hasWarnings: Bool {
    !cleanupIssues.isEmpty
  }
}

public enum KeychainTokenScope: Hashable, Sendable {
  case repository(RepositoryProvider)
  case deployment(DeploymentProvider)

  var accountComponent: String {
    switch self {
    case .repository(let provider):
      return "repository-\(provider.rawValue)"
    case .deployment(let provider):
      return "deployment-\(provider.rawValue)"
    }
  }
}

public enum KeychainCredentialServices {
  #if DEBUG
    public static let ai = "PersonalSitePublisherMac.LocalDevelopment.AIProvider"
    public static let repository = "PersonalSitePublisherMac.LocalDevelopment.RepositoryProvider"
    public static let deployment = "PersonalSitePublisherMac.LocalDevelopment.DeploymentProvider"
  #else
    public static let ai = "PersonalSitePublisherMac.AIProvider"
    public static let repository = "PersonalSitePublisherMac.RepositoryProvider"
    public static let deployment = "PersonalSitePublisherMac.DeploymentProvider"
  #endif
}
