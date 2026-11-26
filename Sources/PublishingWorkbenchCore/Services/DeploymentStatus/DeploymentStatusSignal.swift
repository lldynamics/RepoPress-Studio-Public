import Foundation

public struct DeploymentStatusSignal: Identifiable, Codable, Hashable, Sendable {
  public var id: UUID
  public var level: DeploymentStatusLevel
  public var title: String
  public var message: String
  public var urlText: String?
  public var logExcerpt: [DeploymentLogEntry]
  public var expectedBranch: String?
  public var expectedCommitSHA: String?
  public var observedBranch: String?
  public var observedCommitSHA: String?
  public var attributionVerified: Bool?
  public var verifiedRenderedSourceDocumentDigest: String?
  public var verifiedSourceDocumentDigest: String?
  /// A stable machine-readable reason for signals that need a specific follow-up.
  /// Optional so snapshots written before this field was introduced remain valid.
  public var diagnostic: DeploymentStatusSignalDiagnostic?

  private enum CodingKeys: String, CodingKey {
    case id
    case level
    case title
    case message
    case urlText
    case logExcerpt
    case expectedBranch
    case expectedCommitSHA
    case observedBranch
    case observedCommitSHA
    case attributionVerified
    case verifiedRenderedSourceDocumentDigest
    case verifiedSourceDocumentDigest
    case diagnostic
  }

  public init(
    id: UUID = UUID(),
    level: DeploymentStatusLevel,
    title: String,
    message: String,
    urlText: String? = nil,
    logExcerpt: [DeploymentLogEntry] = [],
    expectedBranch: String? = nil,
    expectedCommitSHA: String? = nil,
    observedBranch: String? = nil,
    observedCommitSHA: String? = nil,
    attributionVerified: Bool? = nil,
    verifiedSourceDocumentDigest: String? = nil,
    verifiedRenderedSourceDocumentDigest: String? = nil,
    diagnostic: DeploymentStatusSignalDiagnostic? = nil
  ) {
    self.id = id
    self.level = level
    self.title = title
    self.message = DeploymentLogExcerptPolicy.redactedAndBoundedMessage(message)
    self.urlText = urlText
    self.logExcerpt = DeploymentLogExcerptPolicy.boundedEntries(logExcerpt)
    self.expectedBranch = expectedBranch
    self.expectedCommitSHA = expectedCommitSHA
    self.observedBranch = observedBranch
    self.observedCommitSHA = observedCommitSHA
    self.attributionVerified = attributionVerified
    self.verifiedRenderedSourceDocumentDigest = verifiedRenderedSourceDocumentDigest
    self.verifiedSourceDocumentDigest = verifiedSourceDocumentDigest
    self.diagnostic = diagnostic
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(UUID.self, forKey: .id)
    level = try container.decode(DeploymentStatusLevel.self, forKey: .level)
    title = try container.decode(String.self, forKey: .title)
    message = DeploymentLogExcerptPolicy.redactedAndBoundedMessage(
      try container.decode(String.self, forKey: .message)
    )
    urlText = try container.decodeIfPresent(String.self, forKey: .urlText)
    logExcerpt = DeploymentLogExcerptPolicy.boundedEntries(
      try container.decodeIfPresent([DeploymentLogEntry].self, forKey: .logExcerpt) ?? []
    )
    expectedBranch = try container.decodeIfPresent(String.self, forKey: .expectedBranch)
    expectedCommitSHA = try container.decodeIfPresent(String.self, forKey: .expectedCommitSHA)
    observedBranch = try container.decodeIfPresent(String.self, forKey: .observedBranch)
    observedCommitSHA = try container.decodeIfPresent(String.self, forKey: .observedCommitSHA)
    attributionVerified = try container.decodeIfPresent(Bool.self, forKey: .attributionVerified)
    verifiedRenderedSourceDocumentDigest = try container.decodeIfPresent(
      String.self, forKey: .verifiedRenderedSourceDocumentDigest)
    verifiedSourceDocumentDigest = try container.decodeIfPresent(
      String.self, forKey: .verifiedSourceDocumentDigest)
    diagnostic = try container.decodeIfPresent(
      DeploymentStatusSignalDiagnostic.self, forKey: .diagnostic)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(level, forKey: .level)
    try container.encode(title, forKey: .title)
    try container.encode(message, forKey: .message)
    try container.encodeIfPresent(urlText, forKey: .urlText)
    try container.encode(logExcerpt, forKey: .logExcerpt)
    try container.encodeIfPresent(expectedBranch, forKey: .expectedBranch)
    try container.encodeIfPresent(expectedCommitSHA, forKey: .expectedCommitSHA)
    try container.encodeIfPresent(observedBranch, forKey: .observedBranch)
    try container.encodeIfPresent(observedCommitSHA, forKey: .observedCommitSHA)
    try container.encodeIfPresent(attributionVerified, forKey: .attributionVerified)
    try container.encodeIfPresent(
      verifiedRenderedSourceDocumentDigest, forKey: .verifiedRenderedSourceDocumentDigest)
    try container.encodeIfPresent(
      verifiedSourceDocumentDigest, forKey: .verifiedSourceDocumentDigest)
    try container.encodeIfPresent(diagnostic, forKey: .diagnostic)
  }
}
