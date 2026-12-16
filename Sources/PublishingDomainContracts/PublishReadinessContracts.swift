import Foundation

/// The atomic destination named by a publish-readiness finding. This remains
/// independent of SwiftUI so every caller can make the same routing decision.
public enum PublishReadinessTarget: Equatable, Sendable {
  case body(query: String?, range: NSRange? = nil)
  case metadata(field: String?)
  case images(attachmentID: UUID?)
  case seo
  case repository
}

/// The workspace-level consequence of a readiness target. Article repair
/// always keeps the selected draft in Writing; only repository configuration
/// belongs in the Site workspace.
public enum ArticlePublishRepairRoute: Equatable, Sendable {
  case article(PublishReadinessTarget)
  case repository

  public var workspaceSection: WorkspaceSection {
    switch self {
    case .article:
      return .writing
    case .repository:
      return .sync
    }
  }

  public var keepsArticleContext: Bool {
    if case .article = self { return true }
    return false
  }
}

public enum ArticlePublishRepairRoutePolicy {
  public static func route(for target: PublishReadinessTarget) -> ArticlePublishRepairRoute {
    switch target {
    case .repository:
      return .repository
    case .body, .metadata, .images, .seo:
      return .article(target)
    }
  }
}
