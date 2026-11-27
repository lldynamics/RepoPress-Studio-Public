import PublishingWorkbenchCore
import SwiftUI

extension PublishReadinessTarget {
  var title: String {
    switch self {
    case .body: String(localized: "定位正文")
    case .metadata: String(localized: "编辑元数据")
    case .images: String(localized: "查看图片")
    case .seo: String(localized: "打开 SEO 与社交预览")
    case .repository: String(localized: "打开项目配置")
    }
  }

  var inspectorTab: ArticleInspectorTab? {
    switch self {
    case .metadata: .metadata
    case .seo: .seo
    case .images: .images
    case .body, .repository: nil
    }
  }
}

struct PublishReadinessNavigationRequest: Equatable, Identifiable {
  let id = UUID()
  let draftID: UUID
  let target: PublishReadinessTarget
}

private struct PublishReadinessNavigationRequestKey: EnvironmentKey {
  static let defaultValue: PublishReadinessNavigationRequest? = nil
}

private struct ShowPublishChecksActionKey: EnvironmentKey {
  static let defaultValue: (@MainActor () -> Void)? = nil
}

extension EnvironmentValues {
  var publishReadinessNavigationRequest: PublishReadinessNavigationRequest? {
    get { self[PublishReadinessNavigationRequestKey.self] }
    set { self[PublishReadinessNavigationRequestKey.self] = newValue }
  }

  /// Switches the window inspector to 发布检查, the single list of article issues.
  var showPublishChecks: (@MainActor () -> Void)? {
    get { self[ShowPublishChecksActionKey.self] }
    set { self[ShowPublishChecksActionKey.self] = newValue }
  }
}

/// Only anchors that exist in the metadata form are returned.
enum PublishMetadataFieldAnchor {
  static func id(for field: String?) -> String {
    let supported = ["title", "slug", "summary", "tags", "date", "draft"]
    return "publish-metadata-" + (field.flatMap { supported.contains($0) ? $0 : nil } ?? "title")
  }
}

/// A draft whose flag was cleared for a formal publish. It returns to a draft
/// unless that publish is confirmed.
struct PublishDraftFlagRestoration {
  private(set) var draftID: UUID?

  @MainActor
  mutating func clearDraftFlag(of draftID: UUID, in store: WorkbenchStore) {
    guard store.draft(for: draftID)?.articleState == .draft else { return }
    store.setArticleState(.ready, for: draftID)
    self.draftID = draftID
  }

  mutating func commit() { draftID = nil }

  @MainActor
  mutating func restore(in store: WorkbenchStore) {
    guard let draftID else { return }
    self.draftID = nil
    if store.draft(for: draftID)?.articleState == .ready {
      store.setArticleState(.draft, for: draftID)
    }
  }
}
