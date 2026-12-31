import Combine
import Foundation
import PublishingWorkbenchCore
import SwiftUI

struct TranslationRelationshipSection: View {
  @Binding var draft: ArticleDraft
  let store: WorkbenchStore
  let link: AITranslationDraftLink

  var body: some View {
    let source = store.drafts.first(where: { $0.id == link.sourceDraftID })
    let sourceProfile = source.map { store.profile(for: $0) }
    let freshness = draft.translationFreshness(source: source, profile: sourceProfile)
    InspectorStatRow(
      title: String(localized: "关联译文"),
      value: "\(link.targetLanguageCode) · \(statusText(freshness))",
      systemImage: freshness == .current
        ? "globe" : "exclamationmark.arrow.triangle.2.circlepath"
    )
    if let source {
      Button {
        store.selectDraft(source.id)
      } label: {
        Label("查看原稿：\(source.title)", systemImage: "arrow.up.left")
      }
      .buttonStyle(.link)
      .accessibilityIdentifier("metadata-open-translation-source")
      if freshness == .stale {
        Button {
          var reviewed = draft
          let currentSource = store.drafts.first(where: { $0.id == link.sourceDraftID })
          let currentProfile = currentSource.map { store.profile(for: $0) }
          if reviewed.markTranslationReviewed(source: currentSource, profile: currentProfile) {
            store.updateDraftMetadataFromEditor(reviewed)
          }
        } label: {
          Label("已核对，标记为最新", systemImage: "checkmark.circle")
        }
        .buttonStyle(.link)
        .accessibilityIdentifier("metadata-mark-translation-current")
      }
    }
  }

  private func statusText(_ freshness: ArticleTranslationFreshness?) -> String {
    switch freshness {
    case .current: return String(localized: "与原稿一致")
    case .stale: return String(localized: "原稿已变化，译文待核对")
    case .sourceMissing: return String(localized: "找不到原稿")
    case .none: return String(localized: "状态未知")
    }
  }
}

struct InspectorSection<Content: View>: View {
  let title: String
  @ViewBuilder var content: Content

  init(_ title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(LocalizedStringKey(title))
        .font(.workbenchCardTitle)
        .foregroundStyle(.primary)
        .accessibilityAddTraits(.isHeader)
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
  }
}

struct InspectorDisclosureSection<Content: View>: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let title: String
  let detail: String?
  @Binding var isExpanded: Bool
  @ViewBuilder var content: Content

  init(
    _ title: String,
    detail: String? = nil,
    isExpanded: Binding<Bool>,
    @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.detail = detail
    _isExpanded = isExpanded
    self.content = content()
  }

  var body: some View {
    // Scope the transaction to a user's toggle. Programmatic navigation and
    // article switches must not animate an old inspector into a new document.
    let expansion = Binding(
      get: { isExpanded },
      set: { value in
        withTransaction(WorkbenchMotion.disclosureTransaction(reduceMotion: reduceMotion)) {
          isExpanded = value
        }
      })
    DisclosureGroup(isExpanded: expansion) {
      VStack(alignment: .leading, spacing: 9) {
        content
      }
      .padding(.top, WorkbenchSpacing.control)
      .frame(maxWidth: .infinity, alignment: .leading)
    } label: {
      HStack(spacing: WorkbenchSpacing.control) {
        Text(LocalizedStringKey(title))
          .font(.workbenchCardTitle)
          .foregroundStyle(.primary)
        Spacer(minLength: WorkbenchSpacing.control)
        if let detail, !detail.isEmpty {
          Text(detail)
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
  }
}

struct InspectorStatRow: View {
  let title: String
  let value: String
  let systemImage: String

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: systemImage)
        .foregroundStyle(.workbenchSecondary)
        .frame(width: 16)
      Text(LocalizedStringKey(title))
        .foregroundStyle(.workbenchSecondary)
      Spacer()
      Text(value)
        .workbenchTruncatedIdentity(value)
    }
    .font(.workbenchSupporting)
  }
}

struct WorkspaceTaskInspectorSocialImagePresentation: Equatable {
  let value: String
  let warning: String?
}

enum WorkspaceTaskInspectorPresentation {
  static func summaryAIUnavailableReason(
    availability: AIPublishingActionAvailabilityPresentation,
    requiresAPIKey: Bool,
    hasAPIKey: Bool
  ) -> String? {
    guard !availability.isEnabled else { return nil }
    if requiresAPIKey && !hasAPIKey {
      return String(localized: "未配置 API Key")
    }
    return availability.unavailableReason
  }

  static func seoCharacterCountText(_ count: Int) -> String {
    "\(count) \(String(localized: "字符"))"
  }

  static func socialImagePresentation(
    imagePath: String?,
    imageDimensions: ImageDimensions?
  ) -> WorkspaceTaskInspectorSocialImagePresentation {
    let value =
      imageDimensions?.workbenchDimensionText
      ?? (imagePath == nil ? String(localized: "未设置") : String(localized: "已设置"))
    let warning: String?
    if let imageDimensions,
      imageDimensions.width < 1200 || imageDimensions.height < 630
    {
      warning = String(localized: "尺寸偏小，建议至少 1200×630")
    } else {
      warning = nil
    }
    return WorkspaceTaskInspectorSocialImagePresentation(value: value, warning: warning)
  }
}

@ViewBuilder
func actionMessage(_ message: String?) -> some View {
  if let message, !message.isEmpty {
    Text(message)
      .font(.workbenchSupporting)
      .foregroundStyle(.workbenchSecondary)
      .padding(WorkbenchSpacing.control)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
  }
}

extension PublishFileDiffStatus {
  var systemImage: String {
    switch self {
    case .added:
      return "plus.circle"
    case .modified:
      return "pencil.circle"
    case .deleted:
      return "trash.circle"
    case .unchanged:
      return "equal.circle"
    case .missingSource:
      return "photo.badge.exclamationmark"
    case .unsafePath:
      return "xmark.octagon"
    }
  }

  var color: Color {
    switch self {
    case .added:
      return WorkbenchTheme.success
    case .modified:
      return WorkbenchTheme.warning
    case .deleted:
      return WorkbenchTheme.risk
    case .unchanged:
      return WorkbenchTheme.neutral
    case .missingSource, .unsafePath:
      return WorkbenchTheme.risk
    }
  }
}

/// Window-local state for the checks tab; kept here with inspector components
/// so the section view can redraw without rebuilding a preflight result.
@MainActor
final class ArticleInspectorPreflightModel: ObservableObject {
  typealias Debounce = @Sendable (Duration) async throws -> Void

  enum State: Equatable {
    case idle
    case loading
    case available
    case unavailable
  }

  @Published private(set) var requestKey: DraftScopedPreflightRequestKey?
  @Published private(set) var result: DraftPreflightResult?
  @Published private(set) var state: State = .idle

  private var generation = 0
  private let debounce: Debounce

  init(
    clock: any Clock<Duration> = ContinuousClock(),
    debounce: Debounce? = nil
  ) {
    self.debounce = debounce ?? { duration in try await clock.sleep(for: duration) }
  }

  func refresh(
    requestKey: DraftScopedPreflightRequestKey,
    draftID: UUID,
    debounceDuration: Duration? = nil,
    loader: @escaping @MainActor () async -> DraftPreflightResult?
  ) async {
    generation += 1
    let refreshGeneration = generation
    self.requestKey = requestKey
    state = .loading

    if let debounceDuration {
      do {
        try await debounce(debounceDuration)
        try Task.checkCancellation()
      } catch {
        return
      }
    }

    let loadedResult = await loader()
    guard !Task.isCancelled,
      generation == refreshGeneration,
      self.requestKey == requestKey
    else {
      return
    }

    guard let loadedResult, loadedResult.context.draftID == draftID else {
      state = .unavailable
      return
    }
    result = loadedResult
    state = .available
  }
}

struct ArticleBacklinksSection: View {
  let draft: ArticleDraft
  let store: WorkbenchStore
  @State private var isExpanded = false
  @State private var showsOrphans = false

  struct Request: Equatable, Sendable {
    let draftID: UUID
    let profile: SiteProfile
    let revision: UInt64
    let includePrivate: Bool

    init?(draft: ArticleDraft, profile: SiteProfile, revision: UInt64, includePrivate: Bool) {
      guard !draft.isGeneralDraft, draft.softwareGuideID == nil,
        draft.belongs(toSiteProfileID: profile.id), includePrivate || !draft.isPrivate
      else { return nil }
      draftID = draft.id
      self.profile = profile
      self.revision = revision
      self.includePrivate = includePrivate
    }

    func load(drafts: [ArticleDraft]) async -> SiteBacklinksGraphReport {
      let worker = Task.detached(priority: .utility) {
        ArticleBacklinksGraphService().report(
          drafts: drafts, profile: profile, includePrivateArticles: includePrivate)
      }
      return await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
    }
  }

  @State private var loaded: (request: Request, report: SiteBacklinksGraphReport)?
  @State private var observedRevision: UInt64?

  private var request: Request? {
    guard let current = store.draft(for: draft.id) else { return nil }
    return Request(
      draft: current, profile: store.profile(for: current),
      revision: max(observedRevision ?? 0, store.draftMutationRevision),
      includePrivate: !store.privacySettings.masksPrivateContent)
  }

  var body: some View {
    if let input = request {
      InspectorDisclosureSection("双向内链与孤岛", isExpanded: $isExpanded) {
        if isExpanded {
          Group {
            if let loaded, loaded.request == input,
              let summary = loaded.report.summary(for: draft.id)
            {
              links(summary: summary, report: loaded.report)
            } else {
              ProgressView().controlSize(.small)
            }
          }
          .onReceive(store.$draftMutationRevision) { revision in
            if observedRevision != revision { observedRevision = revision }
          }
          .task(id: input) { await load(input) }
        }
      }
      .accessibilityIdentifier("article-backlinks-section")
    }
  }

  private func load(_ input: Request) async {
    guard loaded?.request != input, store.draftMutationRevision == input.revision else { return }
    let report = await input.load(drafts: store.drafts)
    guard !Task.isCancelled, isExpanded, request == input,
      store.draftMutationRevision == input.revision
    else { return }
    loaded = (input, report)
  }

  private func links(summary: ArticleBacklinksSummary, report: SiteBacklinksGraphReport)
    -> some View
  {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      summaryHeader(summary: summary, report: report)

      if !summary.incomingLinks.isEmpty {
        linkList(
          title: String(localized: "反向引用（\(Int64(summary.incomingLinks.count))）"),
          edges: summary.incomingLinks,
          isIncoming: true
        )
      }

      if !summary.outgoingLinks.isEmpty {
        linkList(
          title: String(localized: "站内出链（\(Int64(summary.outgoingLinks.count))）"),
          edges: summary.outgoingLinks,
          isIncoming: false
        )
      }

      if !summary.brokenOutgoingLinks.isEmpty {
        Text(
          String(
            format: String(localized: "存在 %lld 处失效内链，可在发布检查中定位修复。"),
            Int64(summary.brokenOutgoingLinks.count)
          )
        )
        .font(.workbenchMetadata)
        .foregroundStyle(WorkbenchTheme.warning)
      }

      if !report.orphanArticles.isEmpty {
        Button {
          showsOrphans.toggle()
        } label: {
          Label(
            showsOrphans
              ? String(localized: "收起全站孤岛文章（\(Int64(report.orphanArticles.count))）")
              : String(localized: "查看全站孤岛文章（\(Int64(report.orphanArticles.count))）"),
            systemImage: showsOrphans ? "chevron.up" : "circle.dashed"
          )
          .font(.workbenchMetadata)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("article-backlinks-toggle-orphans")

        if showsOrphans {
          orphanList(report.orphanArticles)
        }
      }
    }
  }

  private func summaryHeader(
    summary: ArticleBacklinksSummary,
    report: SiteBacklinksGraphReport
  ) -> some View {
    HStack(spacing: WorkbenchSpacing.control) {
      let incomingLabel = String(
        format: String(localized: "反链 %lld"), Int64(summary.incomingLinks.count))
      let outgoingLabel = String(
        format: String(localized: "出链 %lld"), Int64(summary.outgoingLinks.count))
      Text(verbatim: "\(incomingLabel) · \(outgoingLabel)")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      Spacer()
      if summary.isIsolated {
        Text("孤岛文章")
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.warning)
      } else if summary.isOrphan {
        Text("尚无入链")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      } else {
        Text(
          String(
            format: String(localized: "全站 %lld 条内链"),
            Int64(report.totalInternalLinkCount)
          )
        )
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      }
    }
  }

  private func linkList(
    title: String,
    edges: [ArticleBacklinkEdge],
    isIncoming: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      Text(title)
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(.workbenchSecondary)
      ForEach(edges.prefix(8)) { edge in
        let destinationID = isIncoming ? edge.sourceDraftID : edge.targetDraftID
        let label = isIncoming ? edge.sourceTitle : (edge.targetTitle ?? edge.target)
        Button {
          if let destinationID {
            store.selectDraft(destinationID)
          }
        } label: {
          HStack(spacing: WorkbenchSpacing.tight) {
            Image(systemName: isIncoming ? "arrow.turn.down.left" : "arrow.up.right")
              .font(.system(size: WorkbenchIconSize.inline))
              .foregroundStyle(.workbenchSecondary)
            Text(label)
              .font(.workbenchBody)
              .lineLimit(1)
            Spacer(minLength: 0)
          }
        }
        .buttonStyle(.borderless)
        .disabled(destinationID == nil)
      }
    }
  }

  private func orphanList(_ orphans: [SiteOrphanArticle]) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      ForEach(orphans.prefix(12)) { orphan in
        Button {
          store.selectDraft(orphan.draftID)
        } label: {
          HStack(spacing: WorkbenchSpacing.tight) {
            Image(systemName: orphan.isCompletelyIsolated ? "circle.dashed" : "link.badge.plus")
              .font(.system(size: WorkbenchIconSize.inline))
              .foregroundStyle(.workbenchSecondary)
            Text(orphan.title)
              .font(.workbenchMetadata)
              .lineLimit(1)
            Spacer(minLength: 0)
          }
        }
        .buttonStyle(.borderless)
      }
    }
    .padding(WorkbenchSpacing.tight)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
  }
}
