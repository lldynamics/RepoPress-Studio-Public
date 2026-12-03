import AppKit
import PublishingKnowledgeCore
import SwiftUI

/// A dedicated archive view for notes. It is intentionally separate from the
/// document recycle bin, whose empty action permanently deletes content.
struct KnowledgeArchivedNotesSheet: View {
  @ObservedObject var knowledge: KnowledgeStore
  @Environment(\.dismiss) private var dismiss
  @State private var notes: [KnowledgeNote] = []
  @State private var searchText = ""
  @State private var copiedNoteID: UUID?
  @State private var errorMessage: String?

  private var filteredNotes: [KnowledgeNote] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return notes }
    return notes.filter { note in
      note.title.localizedCaseInsensitiveContains(query)
        || note.markdown.localizedCaseInsensitiveContains(query)
        || note.tags.contains { $0.localizedCaseInsensitiveContains(query) }
    }
  }

  var body: some View {
    let countText = notes.count.formatted()
    return VStack(alignment: .leading, spacing: 14) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: WorkbenchSpacing.control) {
            Text("归档笔记")
              .font(.workbenchTitle2.weight(.semibold))
            if !notes.isEmpty {
              Text("\(countText) 条")
                .font(.workbenchMetadata.monospacedDigit())
                .foregroundStyle(.workbenchSecondary)
            }
          }
          Text("归档笔记不会进入资料回收站，可在这里恢复，也会包含在笔记导出中。")
            .foregroundStyle(.workbenchSecondary)
        }
        Spacer()
        if notes.count > 1 {
          Button("全部恢复") {
            restoreAll(filteredNotes)
          }
          .disabled(filteredNotes.isEmpty)
          .accessibilityIdentifier("knowledge-archived-notes-restore-all")
        }
        Button("完成") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }

      if !notes.isEmpty {
        HStack(spacing: WorkbenchSpacing.icon) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(.workbenchSecondary)
            .accessibilityHidden(true)
          TextField("搜索归档笔记标题、标签或正文", text: $searchText)
            .textFieldStyle(.plain)
            .accessibilityLabel("搜索归档笔记标题、标签或正文")
            .accessibilityIdentifier("knowledge-archived-notes-search")
          if !searchText.isEmpty {
            Button {
              searchText = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.workbenchSecondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("清空搜索词")
          }
        }
        .padding(.horizontal, WorkbenchSpacing.control)
        .padding(.vertical, WorkbenchSpacing.icon)
        .background(
          WorkbenchBackgroundStyle.control,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )
      }

      if notes.isEmpty {
        EmptyStateView(
          title: "没有归档笔记",
          message: "在笔记编辑器中选择“归档”后会显示在这里。",
          systemImage: "archivebox",
          density: .compactPane
        )
      } else if filteredNotes.isEmpty {
        EmptyStateView(
          title: "没有匹配的归档笔记",
          systemImage: "magnifyingglass",
          density: .compactPane,
          actionTitle: "清空搜索词",
          actionSystemImage: "xmark.circle"
        ) {
          searchText = ""
        }
      } else {
        List(filteredNotes) { note in
          VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
              Text(note.title.isEmpty ? "未命名笔记" : note.title)
                .font(.workbenchHeadline)
              Spacer()
              Text(note.updatedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
            }
            if !note.tags.isEmpty {
              Text(note.tags.joined(separator: " · "))
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
            }
            if !note.markdown.isEmpty {
              Text(note.markdown)
                .lineLimit(2)
                .foregroundStyle(.workbenchSecondary)
            }
            HStack {
              Spacer()
              if !note.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                  NSPasteboard.general.clearContents()
                  NSPasteboard.general.setString(note.markdown, forType: .string)
                  copiedNoteID = note.id
                } label: {
                  if copiedNoteID == note.id {
                    Label("已复制", systemImage: "checkmark")
                      .foregroundStyle(WorkbenchTheme.success)
                  } else {
                    Label("复制 Markdown", systemImage: "doc.on.doc")
                  }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
              }
              Button("恢复") { restore(note) }
                .workbenchProminentActionStyle()
                .controlSize(.small)
            }
          }
          .padding(.vertical, WorkbenchSpacing.tight)
        }
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(minWidth: 600, minHeight: 420)
    .onExitCommand { dismiss() }
    .task { await reload() }
    .alert(
      "归档笔记操作失败",
      isPresented: Binding(
        get: { errorMessage != nil },
        set: { if !$0 { errorMessage = nil } }
      )
    ) {
      Button("好", role: .cancel) {}
    } message: {
      Text(errorMessage ?? "")
    }
  }

  private func reload() async {
    notes = await knowledge.archivedNotes()
    errorMessage = knowledge.lastError
  }

  private func restore(_ note: KnowledgeNote) {
    var restored = note
    restored.isArchived = false
    Task {
      guard await knowledge.updateNote(restored) != nil else {
        errorMessage = knowledge.lastError ?? "无法恢复归档笔记。"
        return
      }
      await reload()
    }
  }

  private func restoreAll(_ candidates: [KnowledgeNote]) {
    Task {
      for var note in candidates {
        note.isArchived = false
        guard await knowledge.updateNote(note) != nil else {
          errorMessage = knowledge.lastError ?? "无法恢复归档笔记。"
          break
        }
      }
      await reload()
    }
  }
}
