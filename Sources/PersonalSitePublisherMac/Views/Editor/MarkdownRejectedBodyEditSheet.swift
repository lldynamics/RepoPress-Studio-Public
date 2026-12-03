import AppKit
import SwiftUI

struct MarkdownRejectedBodyEditSheet: View {
  let edit: MarkdownRejectedBodyEdit
  let draftTitle: String?
  var pasteboard: NSPasteboard = .general
  var retrySave: (() -> Bool)? = nil
  @Environment(\.dismiss) private var dismiss
  @State private var copyMessage = ""
  @State private var didPersist = false

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      Text("未采用的正文修改")
        .font(.workbenchTitle3.weight(.semibold))
      if let draftTitle {
        Text(verbatim: draftTitle)
          .font(.workbenchHeadline)
      }
      Text(
        edit.isPersisted || didPersist
          ? String(localized: "重启后，可在写作区的“仅本地草稿”中找到这份恢复副本。")
          : String(localized: "恢复副本尚未写入磁盘，仍在当前工作区。请在退出前重试保存，或复制下方正文。")
      )
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
      .fixedSize(horizontal: false, vertical: true)
      ScrollView {
        Text(verbatim: edit.bodyMarkdown)
          .font(.workbenchBody.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .topLeading)
          .padding(WorkbenchSpacing.card)
      }
      .background(.background, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
      .overlay(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control).stroke(.quaternary))
      .accessibilityIdentifier("markdown-rejected-body-source")
      HStack {
        if !edit.isPersisted && !didPersist, let retrySave {
          Button("重试保存恢复副本") {
            didPersist = retrySave()
            copyMessage =
              didPersist
              ? String(localized: "恢复副本已保存，可从“仅本地草稿”找回。")
              : String(localized: "恢复副本仍未保存，请重试或复制正文。")
            EditorAccessibilityAnnouncementCenter.announce(copyMessage)
          }
          .accessibilityIdentifier("markdown-rejected-body-retry-save")
        }
        Button("复制正文") {
          pasteboard.clearContents()
          copyMessage =
            pasteboard.setString(edit.bodyMarkdown, forType: .string)
            ? String(localized: "已复制未采用的正文。")
            : String(localized: "复制失败，请重试。")
          EditorAccessibilityAnnouncementCenter.announce(copyMessage)
        }
        .accessibilityIdentifier("markdown-rejected-body-copy")
        Text(verbatim: copyMessage)
          .font(.workbenchMetadata)
        Spacer()
        Button("关闭") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
    }
    .padding(WorkbenchSpacing.page)
    .frame(minWidth: 600, idealWidth: 720, minHeight: 380, idealHeight: 500)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
  }
}

extension MacMarkdownComposerView {
  @ViewBuilder var rejectedBodyEditSheet: some View {
    if let candidate = editorSessionState.rejectedBodyEdit {
      MarkdownRejectedBodyEditSheet(
        edit: candidate,
        draftTitle: store.draft(for: candidate.draftID)?.title,
        retrySave: candidate.recoveryDraftID.map { recoveryDraftID in
          {
            let result = store.retryRejectedDraftBodyRecoverySave(
              draftID: recoveryDraftID, expectedBodyMarkdown: candidate.bodyMarkdown)
            editorSessionState.rejectedBodyEdit?.recoveryDraftID =
              result?.draftID ?? recoveryDraftID
            editorSessionState.rejectedBodyEdit?.isPersisted = result?.isPersisted ?? false
            return result?.isPersisted ?? false
          }
        }
      )
    }
  }
}
