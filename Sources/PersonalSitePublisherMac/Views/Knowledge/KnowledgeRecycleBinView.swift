import PublishingKnowledgeCore
import SwiftUI

struct KnowledgeRecycleBinView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var knowledge: KnowledgeStore
  @State private var selection = Set<UUID>()
  @State private var searchText = ""
  @State private var isPermanentDeleteConfirmationPresented = false
  @State private var confirmedRecycledAt: [UUID: Date] = [:]

  private var filteredDocuments: [KnowledgeRecycledDocument] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return knowledge.recycledDocuments }
    return knowledge.recycledDocuments.filter {
      $0.document.title.localizedCaseInsensitiveContains(query)
        || $0.document.sourceName.localizedCaseInsensitiveContains(query)
    }
  }

  private var totalRecycledBytesText: String {
    let total = knowledge.recycledDocuments.reduce(Int64(0)) {
      $0 + max(0, $1.document.sourceByteCount)
    }
    return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
  }

  private var selectedAllVisible: Bool {
    !filteredDocuments.isEmpty
      && filteredDocuments.allSatisfy { selection.contains($0.id) }
  }

  var body: some View {
    let countText = knowledge.recycledDocuments.count.formatted()
    return VStack(spacing: 0) {
      HStack(spacing: 10) {
        Label("资料回收站", systemImage: "trash")
          .font(.workbenchHeadline)
        Text("\(countText) 条 · \(totalRecycledBytesText)")
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
        Spacer()
        if !knowledge.recycledDocuments.isEmpty {
          Button(role: .destructive) {
            confirmPermanentDeletion(of: Set(knowledge.recycledDocuments.map(\.id)))
          } label: {
            Label("清空回收站…", systemImage: "trash.slash")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .disabled(knowledge.isBusy)
          .accessibilityIdentifier("knowledge-recycle-empty-all")
        }
      }
      .padding(WorkbenchSpacing.content)

      if !knowledge.recycledDocuments.isEmpty {
        HStack(spacing: WorkbenchSpacing.control) {
          HStack(spacing: WorkbenchSpacing.icon) {
            Image(systemName: "magnifyingglass")
              .foregroundStyle(.workbenchSecondary)
              .accessibilityHidden(true)
            TextField("搜索回收站资料", text: $searchText)
              .textFieldStyle(.plain)
              .accessibilityLabel("搜索回收站资料")
              .accessibilityIdentifier("knowledge-recycle-search")
            if !searchText.isEmpty {
              Button {
                searchText = ""
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .foregroundStyle(.workbenchSecondary)
              }
              .buttonStyle(.borderless)
              .accessibilityLabel("清空搜索词")
              .accessibilityIdentifier("knowledge-recycle-search-clear")
            }
          }
          .padding(.horizontal, WorkbenchSpacing.control)
          .padding(.vertical, WorkbenchSpacing.icon)
          .background(
            WorkbenchBackgroundStyle.control,
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          )

          Button(selectedAllVisible ? "取消全选" : "选择全部") {
            if selectedAllVisible {
              selection.subtract(filteredDocuments.map(\.id))
            } else {
              selection.formUnion(filteredDocuments.map(\.id))
            }
          }
          .buttonStyle(.borderless)
          .disabled(filteredDocuments.isEmpty || knowledge.isBusy)
          .accessibilityIdentifier("knowledge-recycle-select-all")
        }
        .padding(.horizontal, WorkbenchSpacing.content)
        .padding(.bottom, WorkbenchSpacing.control)
      }

      Divider()

      if knowledge.recycledDocuments.isEmpty {
        EmptyStateView(
          title: "回收站为空",
          message: "从资料库移除的内容会先保留在这里，只有永久删除才会清理本地副本。",
          systemImage: "trash",
          density: .fullPage
        )
      } else if filteredDocuments.isEmpty {
        EmptyStateView(
          title: "没有匹配的回收站资料",
          systemImage: "magnifyingglass",
          density: .compactPane,
          actionTitle: "清空搜索词",
          actionSystemImage: "xmark.circle"
        ) {
          searchText = ""
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List(selection: $selection) {
          ForEach(filteredDocuments) { recycled in
            recycledRow(recycled)
              .tag(recycled.id)
              .contextMenu {
                Button("恢复") { restore([recycled.id]) }
                Divider()
                Button("永久删除…", role: .destructive) {
                  selection = [recycled.id]
                  confirmPermanentDeletion(of: selection)
                }
              }
          }
        }
        .accessibilityLabel("资料回收站列表")
        .accessibilityValue(
          String(
            localized: "共 \(knowledge.recycledDocuments.count) 条，已选择 \(selection.count) 条"
          )
        )
      }

      Divider()
      HStack {
        Label("回收站资料不会参与全文搜索或语义检索", systemImage: "info.circle")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Spacer()
      }
      .padding(WorkbenchSpacing.card)

      Divider()

      HStack {
        Button("取消") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Spacer()
        Text("已选择 \(selection.count) 条")
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
        Button("永久删除…", role: .destructive) {
          confirmPermanentDeletion(of: selection)
        }
        .disabled(selection.isEmpty || knowledge.isBusy)
        Button("恢复所选") { restoreSelection() }
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
          .disabled(selection.isEmpty || knowledge.isBusy)
      }
      .padding(WorkbenchSpacing.content)
    }
    .frame(minWidth: 680, idealWidth: 780, minHeight: 480, idealHeight: 620)
    .onExitCommand { dismiss() }
    .confirmationDialog(
      "永久删除所选资料？",
      isPresented: $isPermanentDeleteConfirmationPresented,
      titleVisibility: .visible
    ) {
      Button("永久删除 \(confirmedRecycledAt.count) 条资料", role: .destructive) {
        permanentlyDeleteSelection()
      }
      Button("取消", role: .cancel) { confirmedRecycledAt = [:] }
    } message: {
      Text("这会清理资料库正文、网页归档、所有版本、标注、反向链接和检索索引。磁盘上的外部原始文件不会被删除，此操作无法撤销。")
    }
  }

  private func recycledRow(_ recycled: KnowledgeRecycledDocument) -> some View {
    HStack(spacing: 10) {
      Image(systemName: recycled.document.kind.systemImage)
        .foregroundStyle(.workbenchSecondary)
        .frame(width: 20)
      VStack(alignment: .leading, spacing: 3) {
        Text(recycled.document.title)
          .workbenchTruncatedTitle(recycled.document.title)
        Text(
          "移除于 \(recycled.deletedAt.formatted(date: .abbreviated, time: .shortened))"
        )
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      }
      Spacer()
      Text(
        ByteCountFormatter.string(
          fromByteCount: recycled.document.sourceByteCount,
          countStyle: .file
        )
      )
      .font(.workbenchMetadata.monospacedDigit())
      .foregroundStyle(.workbenchSecondary)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      "\(recycled.document.title)，移除于 \(recycled.deletedAt.formatted(date: .abbreviated, time: .shortened))"
    )
  }

  private func restoreSelection() {
    restore(selection)
  }

  private func restore(_ documentIDs: Set<UUID>) {
    let count = documentIDs.count
    Task {
      guard await knowledge.restoreFromRecycleBin(documentIDs) else { return }
      selection.subtract(documentIDs)
      EditorAccessibilityAnnouncementCenter.announce(
        "已从回收站恢复 \(count) 条资料。",
        priority: .medium
      )
    }
  }

  private func confirmPermanentDeletion(of ids: Set<UUID>) {
    confirmedRecycledAt = Dictionary(
      uniqueKeysWithValues: knowledge.recycledDocuments
        .filter { ids.contains($0.id) }.map { ($0.id, $0.deletedAt) })
    isPermanentDeleteConfirmationPresented = !confirmedRecycledAt.isEmpty
  }

  private func permanentlyDeleteSelection() {
    let confirmed = confirmedRecycledAt
    confirmedRecycledAt = [:]
    Task {
      let summary = await knowledge.permanentlyDeleteRecycledDocuments(confirmed: confirmed)
      selection.formIntersection(knowledge.recycledDocuments.map(\.id))
      EditorAccessibilityAnnouncementCenter.announce(
        "已永久删除 \(summary.removedDocumentCount) 条资料。",
        priority: .medium
      )
    }
  }
}
