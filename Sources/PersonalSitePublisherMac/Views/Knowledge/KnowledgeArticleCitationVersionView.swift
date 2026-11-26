import PublishingCoreSupport
import PublishingKnowledgeCore
import SwiftUI

struct KnowledgeArticleCitationVersionPresentation {
  let snapshot: KnowledgeCitationVersionSnapshot?

  var status: String {
    switch snapshot?.state {
    case .current: String(localized: "与当前本地版相同")
    case .different: String(localized: "资料库已有不同本地版")
    case .unavailable: String(localized: "资料不可用，版本状态未知")
    case .unknown, nil: String(localized: "版本状态未知")
    }
  }

  var citedVersion: String {
    guard let revision = snapshot?.citedRevision else { return String(localized: "引用本地版：未知") }
    return String(localized: "引用本地版：\(Self.versionLabel(revision))")
  }

  var canCompare: Bool { snapshot?.state == .different }

  static func versionLabel(_ revision: KnowledgeDocumentRevision) -> String {
    "\(revision.importedAt.formatted(date: .numeric, time: .shortened)) · \(revision.id.uuidString.prefix(8))"
  }
}

/// Revision identity includes the accepted library projection generation.
/// A note archive can change availability without creating a content revision.
struct KnowledgeArticleCitationVersionLoadIdentity: Hashable {
  let documentID: UUID
  let libraryGeneration: UInt64
  let document: KnowledgeDocument?
  let backlinks: [KnowledgeBacklink]
}

struct KnowledgeArticleCitationRows: View {
  let documentID: UUID
  let backlinks: [KnowledgeBacklink]
  @ObservedObject var knowledge: KnowledgeStore
  @State private var snapshots: [UUID: KnowledgeCitationVersionSnapshot] = [:]
  @State private var loadedIdentity: KnowledgeArticleCitationVersionLoadIdentity?
  @State private var loadFailed = false

  private var loadIdentity: KnowledgeArticleCitationVersionLoadIdentity {
    .init(
      documentID: documentID, libraryGeneration: knowledge.navigationRevision,
      document: knowledge.documents.first { $0.id == documentID }, backlinks: backlinks)
  }

  var body: some View {
    let currentSnapshots = loadedIdentity == loadIdentity ? snapshots : [:]
    VStack(alignment: .leading, spacing: 7) {
      if loadedIdentity == loadIdentity && loadFailed {
        Text("无法读取本地引用版本，请稍后重试。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      ForEach(backlinks) { backlink in
        VStack(alignment: .leading, spacing: 3) {
          Text(backlink.chunkLocator?.nilIfEmpty ?? "资料正文")
            .font(.workbenchMetadata.weight(.medium))
          if let excerpt = backlink.chunkExcerpt?.nilIfEmpty {
            Text(excerpt)
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(2)
          }
          KnowledgeArticleCitationVersionView(
            knowledge: knowledge,
            snapshot: currentSnapshots[backlink.id])
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .task(id: loadIdentity) {
      let identity = loadIdentity
      snapshots = [:]
      loadedIdentity = nil
      loadFailed = false
      do {
        let loaded = try await knowledge.citationVersionSnapshots(
          documentID: documentID, revisionIDs: backlinks.map(\.revisionID))
        guard !Task.isCancelled, identity == loadIdentity else { return }
        snapshots = Dictionary(uniqueKeysWithValues: zip(backlinks.map(\.id), loaded))
        loadedIdentity = identity
      } catch {
        guard !Task.isCancelled, identity == loadIdentity else { return }
        loadFailed = true
        loadedIdentity = identity
      }
    }
  }
}

struct KnowledgeArticleCitationVersionView: View {
  @ObservedObject var knowledge: KnowledgeStore
  let snapshot: KnowledgeCitationVersionSnapshot?
  @State private var comparisonRequest: KnowledgeArticleCitationComparisonRequest?

  var body: some View {
    let presentation = KnowledgeArticleCitationVersionPresentation(snapshot: snapshot)
    VStack(alignment: .leading, spacing: 4) {
      Text(presentation.citedVersion)
        .font(.workbenchMetadata)
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(presentation.status)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        if presentation.canCompare, let snapshot {
          Button("查看本地差异") {
            comparisonRequest = KnowledgeArticleCitationComparisonRequest(snapshot: snapshot)
          }
          .font(.workbenchMetadata)
        }
      }
    }
    .sheet(item: $comparisonRequest) { request in
      KnowledgeArticleCitationComparisonView(knowledge: knowledge, snapshot: request.snapshot)
    }
  }
}

private struct KnowledgeArticleCitationComparisonRequest: Identifiable {
  let id = UUID()
  let snapshot: KnowledgeCitationVersionSnapshot
}

private struct KnowledgeArticleCitationComparisonView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var knowledge: KnowledgeStore
  let snapshot: KnowledgeCitationVersionSnapshot
  @State private var difference: KnowledgeRevisionDifference?
  @State private var failed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("引用版与当前本地版")
          .font(.workbenchHeadline)
        Spacer()
        Button("完成") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      Text("只读比较本机保存的版本；不会修改文章。远程来源：未检查。")
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
      if let difference {
        Text(
          CoreL10n.format(
            "增加 %lld 行 · 移除 %lld 行", difference.addedLineCount, difference.removedLineCount)
        )
        .font(.workbenchMetadata)
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            excerpt(
              title: String(localized: "引用本地版（差异附近节选）"),
              revision: snapshot.citedRevision, text: difference.previousExcerpt)
            excerpt(
              title: String(localized: "当前本地版（读取时，差异附近节选）"),
              revision: snapshot.currentRevision, text: difference.currentExcerpt)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      } else if failed {
        Text("无法比较本地版本。资料可能已变化或版本内容不可用，请关闭后重试。")
          .foregroundStyle(.workbenchSecondary)
      } else {
        ProgressView("正在读取本地版本…")
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(minWidth: 620, idealWidth: 760, minHeight: 420)
    .task {
      do {
        let loaded = try await knowledge.citationRevisionDifference(snapshot: snapshot)
        guard !Task.isCancelled else { return }
        difference = loaded
      } catch {
        guard !Task.isCancelled else { return }
        failed = true
      }
    }
  }

  private func excerpt(title: String, revision: KnowledgeDocumentRevision?, text: String)
    -> some View
  {
    VStack(alignment: .leading, spacing: 6) {
      Text(title)
        .font(.workbenchSupporting.weight(.medium))
      if let revision {
        Text(KnowledgeArticleCitationVersionPresentation.versionLabel(revision))
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      Text(text.isEmpty ? String(localized: "（此处没有内容）") : text)
        .font(.workbenchMetadata.monospaced())
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(WorkbenchSpacing.control)
        .background(Color(nsColor: .textBackgroundColor))
    }
  }
}
