import AppKit
import PublishingWorkbenchCore
import SwiftUI

enum DraftRecoveryAction: Equatable {
  case restore
  case deferHandling
  case discard

  var requiresConfirmation: Bool {
    self == .discard
  }
}

struct DraftRecoveryPanel: View {
  @ObservedObject var store: WorkbenchStore
  var includesRecord: ((DraftRecoveryRecord) -> Bool)? = nil

  private var records: [DraftRecoveryRecord] {
    guard let includesRecord else { return store.pendingDraftRecoveries }
    return store.pendingDraftRecoveries.filter(includesRecord)
  }
  @Environment(\.dismiss) private var dismiss
  @State private var discardCandidate: DraftRecoveryRecord?
  @State private var copiedRecordID: UUID?

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 4) {
        Text("发现未保存草稿")
          .font(.workbenchTitle3.weight(.semibold))
        Text("这些内容来自上次异常结束前的编辑缓冲区。恢复已有草稿时，如果当前内容已经变化，会自动创建恢复副本。")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      if records.isEmpty {
        EmptyStateView(
          title: "没有待恢复草稿",
          message: "当前工作台没有可恢复的未保存编辑。",
          systemImage: "checkmark.circle",
          density: .compactPane
        )
      } else {
        List(records) { record in
          DraftRecoveryRow(
            record: record,
            profileName: store.profiles.first(where: { $0.id == record.siteProfileID })?.name,
            isCopied: copiedRecordID == record.id,
            restore: {
              _ = store.restoreDraftRecovery(record)
              if records.isEmpty {
                dismiss()
              }
            },
            copyBody: {
              ClipboardWriter.copy(
                record.recoveredBodyMarkdown,
                successMessage: String(localized: "已复制恢复草稿正文。")
              ) {
                EditorAccessibilityAnnouncementCenter.announce($0)
              }
              copiedRecordID = record.id
              Task { @MainActor in
                do { try await Task.sleep(for: .seconds(1.5)) } catch {}
                if copiedRecordID == record.id { copiedRecordID = nil }
              }
            },
            discard: {
              discardCandidate = record
            }
          )
        }
        .listStyle(.inset)
      }

      HStack {
        Button("稍后处理") {
          dismiss()
        }
        .keyboardShortcut(.cancelAction)

        Spacer()

        if records.count > 1 {
          Button("全部恢复") {
            let snapshots = records
            for record in snapshots {
              _ = store.restoreDraftRecovery(record)
            }
            if records.isEmpty {
              dismiss()
            }
          }
          .workbenchProminentActionStyle()
          .accessibilityIdentifier("draft-recovery-restore-all")
        }
      }
    }
    .padding(WorkbenchSpacing.page)
    .frame(minWidth: 580, idealWidth: 680, minHeight: 380, idealHeight: 500)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("未保存草稿恢复")
    .confirmationDialog(
      String(localized: "永久丢弃恢复内容？"),
      isPresented: discardConfirmationPresented,
      titleVisibility: .visible,
      presenting: discardCandidate
    ) { record in
      Button(String(localized: "丢弃恢复内容"), role: .destructive) {
        discardCandidate = nil
        store.discardDraftRecovery(record)
        if records.isEmpty {
          dismiss()
        }
      }
      Button(String(localized: "保留并稍后处理"), role: .cancel) {}
    } message: { record in
      Text("“\(record.title)”的未保存恢复内容将从恢复记录中移除，之后无法从此面板找回。")
    }
  }

  private var discardConfirmationPresented: Binding<Bool> {
    Binding(
      get: { discardCandidate != nil },
      set: { isPresented in
        if !isPresented {
          discardCandidate = nil
        }
      }
    )
  }
}

private struct DraftRecoveryRow: View {
  let record: DraftRecoveryRecord
  let profileName: String?
  let isCopied: Bool
  let restore: () -> Void
  let copyBody: () -> Void
  let discard: () -> Void

  private var trimmedRecoveredBody: String {
    record.recoveredBodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var body: some View {
    let charCountText = trimmedRecoveredBody.count.formatted()
    return VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(record.title)
          .font(.workbenchHeadline)
          .lineLimit(2)
        Spacer(minLength: 8)
        Text("约 \(charCountText) 字")
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
        Text(record.capturedAt, style: .relative)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      HStack(spacing: 8) {
        Label(profileName ?? String(localized: "未命名站点"), systemImage: "globe")
        if let repositoryPath = record.repositoryPath {
          Text(repositoryPath)
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)

      if !trimmedRecoveredBody.isEmpty {
        DisclosureGroup("预览未保存正文") {
          Text(trimmedRecoveredBody)
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(8)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, WorkbenchSpacing.tight)
        }
        .font(.workbenchMetadata)
      }

      HStack(spacing: WorkbenchSpacing.control) {
        Button("恢复") {
          restore()
        }
        .workbenchProminentActionStyle()
        .accessibilityLabel(String(localized: "恢复 \(record.title)"))

        Button(action: copyBody) {
          if isCopied {
            Label("已复制正文", systemImage: "checkmark")
              .foregroundStyle(WorkbenchTheme.success)
          } else {
            Label("复制正文", systemImage: "doc.on.doc")
          }
        }
        .buttonStyle(.bordered)
        .disabled(trimmedRecoveredBody.isEmpty)
        .accessibilityIdentifier("draft-recovery-copy-\(record.id.uuidString)")

        Button("丢弃恢复内容") {
          discard()
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(String(localized: "丢弃 \(record.title) 的恢复内容"))
        .accessibilityHint(String(localized: "需要再次确认；也可以选择稍后处理以保留内容"))
      }
    }
    .padding(.vertical, WorkbenchSpacing.icon)
  }
}
