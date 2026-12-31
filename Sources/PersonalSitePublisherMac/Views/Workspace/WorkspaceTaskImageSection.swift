import AppKit
import PublishingDomainContracts
import PublishingWorkbenchCore
import SwiftUI

struct WorkspaceTaskImageState {
  let report: ImageWorkbenchReport?
  let actionMessage: String?
  let focusedAttachmentID: UUID?
}

struct WorkspaceTaskImageActions {
  let fillMissingMetadataForCurrentDraft: () -> Void
  let optimizeJPEGForCurrentDraft: () -> Void
  let openImageWorkbench: () -> Void
  let refreshReport: () -> Void
}

extension DraftAttachment {
  fileprivate var isArticleCoverCandidate: Bool {
    // mediaKind distinguishes videos from everything else, including non-image assets.
    let path = repositoryPath.nilIfEmpty ?? relativePublishPath.nilIfEmpty ?? originalFilename
    return mediaKind == .image && AssetResourceFileSupport.kind(for: path) == .image
  }
}

@MainActor
struct ArticleCoverSelection {
  @Binding var draft: ArticleDraft
  let onChange: () -> Void

  func select(_ id: UUID?, for draftID: UUID) {
    guard draft.id == draftID, draft.coverAttachmentID != id else { return }
    if let id, !draft.attachments.contains(where: { $0.id == id && $0.isArticleCoverCandidate }) {
      return
    }
    draft.coverAttachmentID = id
    onChange()
  }
}

struct ArticleCoverPicker: View {
  @Binding var draft: ArticleDraft
  let onChange: () -> Void

  var body: some View {
    let draftID = draft.id
    let selection = ArticleCoverSelection(draft: $draft, onChange: onChange)
    let images = draft.attachments.filter(\.isArticleCoverCandidate)
    let current = images.first { $0.id == draft.coverAttachmentID }
    if !images.isEmpty {
      Divider()
      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        HStack {
          Text("封面")
            .font(.workbenchBody.weight(.semibold))
          Spacer()
          Menu {
            ForEach(images) { image in
              Button {
                selection.select(image.id, for: draftID)
              } label: {
                if image.id == current?.id {
                  Label(image.originalFilename, systemImage: "checkmark")
                } else {
                  Text(verbatim: image.originalFilename)
                }
              }
            }
            if draft.coverAttachmentID != nil {
              Divider()
              Button("无封面") { selection.select(nil, for: draftID) }
            }
          } label: {
            Text(current == nil ? String(localized: "选择封面") : String(localized: "更换"))
          }
          .menuStyle(.borderlessButton)
          .fixedSize()
          .accessibilityIdentifier("article-cover-picker")
          .accessibilityValue(current?.originalFilename ?? String(localized: "无封面"))
        }

        if let current {
          if let path = current.sourceFilePath, path.hasPrefix("/") {
            Color.clear.aspectRatio(1200.0 / 630, contentMode: .fit)
              .overlay {
                WorkbenchThumbnailView(
                  fileURL: URL(fileURLWithPath: path), maxPixelSize: 768, contentMode: .fit
                )
                .id(current.id)
              }
              .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
              .accessibilityElement(children: .ignore)
              .accessibilityLabel(current.altText.nilIfEmpty ?? current.originalFilename)
              .help(current.originalFilename)
          } else {
            Label(current.originalFilename, systemImage: "photo")
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
      }
    }
  }
}

struct WorkspaceTaskImageSection: View {
  @WorkspaceModuleVisibilityStorage private var moduleVisibility
  @Binding var draft: ArticleDraft
  let state: WorkspaceTaskImageState
  let actions: WorkspaceTaskImageActions

  var body: some View {
    let report = state.report

    return VStack(alignment: .leading, spacing: 14) {
      InspectorSection("当前文章") {
        if let report {
          InspectorStatRow(title: "图片", value: "\(report.items.count)", systemImage: "photo")
          InspectorStatRow(
            title: "缺 alt", value: "\(report.missingAltTextCount)", systemImage: "text.quote")
          InspectorStatRow(
            title: "缺源图", value: "\(report.missingSourceCount)", systemImage: "xmark.octagon")
          InspectorStatRow(
            title: "可压缩 JPEG", value: "\(report.optimizableJPEGCount)",
            systemImage: "arrow.down.forward")
          Label(
            report.coverStatus.state.localizedDisplayName,
            systemImage: report.coverStatus.state.systemImage
          )
          .font(.workbenchMetadata)
          .foregroundStyle(report.coverStatus.state.color)
          .lineLimit(2)
        } else {
          ProgressView {
            Text("正在读取当前文章图片…")
          }
          .controlSize(.small)
        }
      }

      InspectorSection("图片元数据") {
        if draft.attachments.isEmpty {
          Text("当前文章还没有图片附件。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        } else {
          ForEach(draft.attachments) { attachment in
            ImageMetadataEditorRow(
              attachment: attachment,
              item: report?.items.first { $0.attachmentID == attachment.id },
              altText: attachmentStringBinding(for: attachment.id, keyPath: \.altText),
              caption: attachmentStringBinding(for: attachment.id, keyPath: \.caption),
              isCover: attachmentCoverBinding(for: attachment.id),
              isFocused: state.focusedAttachmentID == attachment.id
            )
            .id(attachment.id)
          }
        }
      }

      if moduleVisibility.imagesEnabled {
        InspectorSection("图片工作台") {
          Button {
            actions.openImageWorkbench()
          } label: {
            Label("打开图片工作台", systemImage: "photo.on.rectangle")
          }
          .controlSize(.small)
        }
      }

      actionMessage(state.actionMessage)
    }
  }

  private func attachmentStringBinding(
    for attachmentID: UUID,
    keyPath: WritableKeyPath<DraftAttachment, String>
  ) -> Binding<String> {
    Binding(
      get: {
        draft.attachments.first { $0.id == attachmentID }?[keyPath: keyPath] ?? ""
      },
      set: { value in
        guard let index = draft.attachments.firstIndex(where: { $0.id == attachmentID }) else {
          return
        }
        draft.attachments[index][keyPath: keyPath] = value
        actions.refreshReport()
      }
    )
  }

  private func attachmentCoverBinding(for attachmentID: UUID) -> Binding<Bool> {
    let draftID = draft.id
    let picker = ArticleCoverSelection(draft: $draft, onChange: actions.refreshReport)
    return Binding(
      get: { draft.coverAttachmentID == attachmentID },
      set: { isCover in
        guard isCover || draft.coverAttachmentID == attachmentID else { return }
        picker.select(isCover ? attachmentID : nil, for: draftID)
      }
    )
  }
}

private struct ImageMetadataEditorRow: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let attachment: DraftAttachment
  let item: ImageWorkbenchItem?
  @Binding var altText: String
  @Binding var caption: String
  @Binding var isCover: Bool
  let isFocused: Bool

  @FocusState private var isAltFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(alignment: .firstTextBaseline) {
        Text(attachment.originalFilename)
          .font(.workbenchBody.weight(.medium))
          .workbenchTruncatedIdentity(attachment.originalFilename)

        if item?.isCover == true {
          Image(systemName: "star.fill")
            .foregroundStyle(.workbenchSecondary)
        }

        Spacer()

        Image(systemName: item?.fileExists == false ? "xmark.octagon" : "checkmark.circle")
          .foregroundStyle(item?.fileExists == false ? WorkbenchTheme.risk : WorkbenchTheme.neutral)
      }

      Text(attachment.relativePublishPath)
        .font(.workbenchMetadata.monospaced())
        .foregroundStyle(.workbenchSecondary)
        .workbenchTruncatedIdentity(attachment.relativePublishPath, lineLimit: 2)

      TextField("简短描述图片内容（Alt）", text: $altText)
        .textFieldStyle(.roundedBorder)
        .focused($isAltFocused)
        .accessibilityLabel("图片 Alt 文本")
        .accessibilityValue(altText.isEmpty ? String(localized: "未填写") : altText)

      TextField("图片图注说明（选填）", text: $caption)
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel("图片 Caption")
        .accessibilityValue(caption.isEmpty ? String(localized: "未填写") : caption)

      Toggle("设为文章封面", isOn: $isCover)
        .disabled(!isCover && !attachment.isArticleCoverCandidate)
        .toggleStyle(.checkbox)
        .controlSize(.small)
    }
    .padding(WorkbenchSpacing.control)
    .background(
      isFocused ? workbenchAccentColor.opacity(0.10) : Color.clear,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
    .overlay {
      if isFocused {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .stroke(workbenchAccentColor.opacity(0.45), lineWidth: 1)
      }
    }
    .onAppear {
      if isFocused {
        isAltFocused = true
      }
    }
    .onChange(of: isFocused) { _, shouldFocus in
      if shouldFocus {
        isAltFocused = true
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("图片元数据 \(attachment.originalFilename)")
    .accessibilityValue(item?.fileExists == false ? "源图缺失" : "源图可用")
  }
}

/// An explicit cover change never edits Markdown or removes the previous asset.
@MainActor
struct ArticleCoverImport {
  @Binding var draft: ArticleDraft
  let store: WorkbenchStore

  func save(_ data: Data) async throws {
    let original = draft
    let site = store.profile(for: original)
    guard !store.isPersistenceRecoveryWriteProtected,
      !store.privateContentDisplay(for: original).isMasked,
      store.draft(for: original.id)?.editorMetadataRevision == original.editorMetadataRevision
    else { throw CocoaError(.userCancelled) }
    let fileStore = store.managedAttachmentFileStore
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cover-\(UUID()).png")
    try data.write(to: url, options: .withoutOverwriting)
    defer {
      do {
        try FileManager.default.removeItem(at: url)
      } catch let error as CocoaError where error.code == .fileNoSuchFile {
        // The temporary copy is already gone.
      } catch {
        // Keep the import result and avoid logging the draft title or file path.
        NSLog("Could not remove the temporary share cover (code %ld).", (error as NSError).code)
      }
    }
    var attachment = try await store.makeAttachment(
      from: url, draft: original, fileStore: fileStore)
    attachment.altText = original.title
    var updated = original
    updated.attachments.append(attachment)
    updated.coverAttachmentID = attachment.id
    guard draft.id == original.id, draft.siteProfileID == original.siteProfileID,
      draft.title == original.title, draft.coverAttachmentID == original.coverAttachmentID,
      draft.attachments == original.attachments, !store.privateContentDisplay(for: draft).isMasked,
      store.profile(for: draft).name == site.name, !store.isPersistenceRecoveryWriteProtected,
      !Task.isCancelled, store.updateDraftMetadataFromEditor(updated)
    else {
      if let path = attachment.sourceFilePath,
        !store.drafts.contains(where: { $0.attachments.contains { $0.sourceFilePath == path } })
      {
        try fileStore.discardStoredFile(at: URL(fileURLWithPath: path))
      }
      throw CocoaError(.userCancelled)
    }
    guard let saved = store.draft(for: original.id) else { return }
    store.scheduleImageWorkbenchCachesRefresh(for: saved, force: true)
    store.refreshSEOSocialPreview(for: saved)
  }
}

struct ArticleShareCoverButton: View {
  @Binding var draft: ArticleDraft
  let store: WorkbenchStore
  @State private var showsCoverSheet = false
  @State private var feedback = WorkbenchActionFeedback()

  var body: some View {
    Button {
      showsCoverSheet = true
    } label: {
      Label {
        Text("制作分享封面")
      } icon: {
        WorkbenchCompletionIcon(
          symbol: feedback.succeeded ? "checkmark.circle.fill" : "photo.badge.plus",
          revision: feedback.revision, succeeded: feedback.succeeded)
      }
    }
    .buttonStyle(.link)
    .disabled(store.isPersistenceRecoveryWriteProtected)
    .workbenchFeedbackExpiry($feedback)
    .sheet(isPresented: $showsCoverSheet) {
      StudioCoverSheet(title: draft.title, site: store.profile(for: draft).name) { data in
        try await ArticleCoverImport(draft: $draft, store: store).save(data)
        feedback.record(success: true)
      }
    }
  }
}

extension ImageCoverPublishState {
  var systemImage: String {
    switch self {
    case .ready:
      return "star.circle.fill"
    case .disabled:
      return "star.slash"
    case .privateSuppressed:
      return "lock.shield"
    case .missingCover:
      return "star"
    case .missingAttachment:
      return "xmark.octagon"
    case .missingPublishPath:
      return "exclamationmark.triangle"
    case .missingSource:
      return "photo.badge.exclamationmark"
    }
  }

  var color: Color {
    switch self {
    case .ready:
      return WorkbenchTheme.success
    case .disabled, .privateSuppressed:
      return WorkbenchTheme.neutral
    case .missingCover, .missingPublishPath:
      return WorkbenchTheme.warning
    case .missingAttachment, .missingSource:
      return WorkbenchTheme.risk
    }
  }
}
