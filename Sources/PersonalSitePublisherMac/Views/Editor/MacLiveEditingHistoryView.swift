import Foundation
import SwiftUI

struct MacLiveEditingHistoryRow: Identifiable, Equatable {
  let id: UUID
  let authorID: String
  let authorName: String
  let isAssistant: Bool
  let timestamp: Date
  let insertedCharacters: Int
  let removedCharacters: Int
  let canUndo: Bool
  let isUndone: Bool
  let conflictReason: String?
  var canReveal: Bool = true
}

struct MacLiveEditingHistoryView: View {
  let rows: [MacLiveEditingHistoryRow]
  let onUndo: (UUID) -> Void
  let onUndoAuthor: (String) -> Void
  let onReveal: (UUID) -> Void

  @Environment(\.workbenchAccentColor) private var accentColor
  @State private var selectedAuthorID: String?
  @State private var undoableOnly = false

  private var orderedRows: [MacLiveEditingHistoryRow] {
    rows.sorted { $0.timestamp > $1.timestamp }
  }

  private var authors: [MacLiveEditingHistoryRow] {
    var seen = Set<String>()
    return orderedRows.filter { seen.insert($0.authorID).inserted }
  }

  private var showsUndoableFilter: Bool {
    orderedRows.count > 3
      && orderedRows.contains(where: available)
      && orderedRows.contains(where: { !available($0) })
  }

  private var visibleRows: [MacLiveEditingHistoryRow] {
    orderedRows.filter { row in
      (selectedAuthorID == nil || row.authorID == selectedAuthorID)
        && (!undoableOnly || available(row))
    }
  }

  private func available(_ row: MacLiveEditingHistoryRow) -> Bool {
    row.canUndo && !row.isUndone && row.conflictReason == nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        Text("编辑历史").font(.workbenchHeadline)
        if !rows.isEmpty {
          Text("仅显示本次会话的编辑记录。")
            .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
        }
      }
      HStack(spacing: WorkbenchSpacing.control) {
        Picker("作者", selection: $selectedAuthorID) {
          Text("全部作者").tag(String?.none)
          ForEach(authors) { author in
            Text(author.authorName).tag(Optional(author.authorID))
          }
        }
        .accessibilityIdentifier("liveEditingHistory.authorFilter")
        if showsUndoableFilter {
          Toggle("仅可撤销", isOn: $undoableOnly)
            .toggleStyle(.checkbox)
            .font(.workbenchMetadata)
            .accessibilityIdentifier("liveEditingHistory.undoableOnly")
        }
        if let authorID = selectedAuthorID,
          let latest = orderedRows.first(where: { $0.authorID == authorID && available($0) })
        {
          Button {
            onUndoAuthor(authorID)
          } label: {
            Image(systemName: "arrow.uturn.backward")
          }
          .help("撤销该作者最近的可撤销编辑")
          .accessibilityLabel(Text("撤销 \(latest.authorName) 最近的可撤销编辑"))
          .accessibilityIdentifier("liveEditingHistory.undoAuthor")
        }
      }
      if visibleRows.isEmpty {
        Group {
          if rows.isEmpty {
            Text("本次会话还没有编辑记录。")
          } else {
            Text("此作者没有编辑记录。")
          }
        }
        .foregroundStyle(.workbenchSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, WorkbenchSpacing.content)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
            ForEach(visibleRows) { row in
              historyRow(row)
              Divider()
            }
          }
        }
        .frame(maxHeight: 360)
      }
    }
    .padding(WorkbenchSpacing.content)
    .frame(minWidth: 320, idealWidth: 400, maxWidth: 480)
  }

  private func historyRow(_ row: MacLiveEditingHistoryRow) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
      HStack(alignment: .firstTextBaseline) {
        Label {
          Text(row.authorName).foregroundStyle(.primary)
        } icon: {
          Image(systemName: row.isAssistant ? "sparkles" : "person.fill")
            .foregroundStyle(
              row.isAssistant
                ? AnyShapeStyle(accentColor) : AnyShapeStyle(WorkbenchSecondaryTextStyle()))
        }
        .accessibilityLabel(
          row.isAssistant ? Text("\(row.authorName)，AI") : Text("\(row.authorName)，作者")
        )
        Spacer()
        Text(row.timestamp, style: .time).font(.workbenchSupporting).foregroundStyle(
          .workbenchSecondary)
      }
      Text(
        String(
          format: String(localized: "新增 %lld 字符，删除 %lld 字符"),
          Int64(row.insertedCharacters), Int64(row.removedCharacters))
      )
      .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
      HStack {
        Button("定位") { onReveal(row.id) }
          .disabled(!row.canReveal)
          .accessibilityLabel(Text("定位 \(row.authorName) 的编辑"))
          .accessibilityIdentifier("liveEditingHistory.reveal.\(row.id.uuidString)")
        Button("撤销") { onUndo(row.id) }
          .disabled(!available(row))
          .accessibilityLabel(Text("撤销 \(row.authorName) 的编辑"))
          .accessibilityIdentifier("liveEditingHistory.undo.\(row.id.uuidString)")
      }
      if row.isUndone {
        Text("已执行撤销").font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
      } else if let reason = row.conflictReason {
        Text(reason).font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
      } else if !row.canUndo {
        Text("此编辑当前无法撤销。").font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
      }
    }
  }
}
