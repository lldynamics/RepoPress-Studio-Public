import PublishingDomainContracts
import SwiftUI

/// A popover keeps the attachment checklist open while the user makes several
/// selections. A menu closes after every button activation, which makes a
/// multi-image choice needlessly repetitive with a pointer.
struct AIChatImageAttachmentPicker: View {
  let attachments: [DraftAttachment]
  let selectedIDs: Set<UUID>
  let onToggle: (UUID) -> Void
  let onClear: () -> Void
  @State private var isPresented = false

  @Environment(\.workbenchAccentColor) private var workbenchAccentColor

  var body: some View {
    Button {
      isPresented = true
    } label: {
      HStack(spacing: WorkbenchSpacing.tight) {
        Image(systemName: "paperclip")
        if !selectedIDs.isEmpty {
          Text("\(selectedIDs.count)")
            .font(.workbenchMetadata.monospacedDigit().weight(.semibold))
            .foregroundStyle(workbenchAccentColor)
            .padding(.horizontal, WorkbenchSpacing.tight)
            .background(
              workbenchAccentColor.opacity(WorkbenchOpacity.accentBackground),
              in: Capsule()
            )
        }
      }
      .frame(minWidth: 24, minHeight: 24)
      .contentShape(Rectangle())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
    .fixedSize()
    .accessibilityLabel(
      selectedIDs.isEmpty
        ? String(localized: "添加图片")
        : String(localized: "图片 \(selectedIDs.count)")
    )
    .accessibilityIdentifier("ai-chat-image-attachment-picker")
    .popover(isPresented: $isPresented, arrowEdge: .bottom) {
      VStack(alignment: .leading, spacing: 10) {
        Text("添加图片")
          .font(.workbenchHeadline)

        if attachments.isEmpty {
          Text("当前文章没有可发送的图片")
            .foregroundStyle(.workbenchSecondary)
        } else {
          ScrollView {
            VStack(alignment: .leading, spacing: 8) {
              ForEach(attachments) { attachment in
                let knownFailureReason = AIChatImageAttachmentSelectionPolicy.knownFailureReason(
                  for: attachment
                )
                Toggle(
                  isOn: Binding(
                    get: { selectedIDs.contains(attachment.id) },
                    set: { _ in onToggle(attachment.id) }
                  )
                ) {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(attachment.originalFilename)
                      .lineLimit(1)
                      .truncationMode(.middle)
                      .help(attachment.originalFilename)
                    if let knownFailureReason {
                      Text(knownFailureReason)
                        .font(.workbenchMetadata)
                        .foregroundStyle(.workbenchSecondary)
                    }
                  }
                }
                .toggleStyle(.checkbox)
                .disabled(!selectedIDs.contains(attachment.id) && knownFailureReason != nil)
              }
            }
          }
          .frame(maxHeight: 280)

          Divider()
          HStack {
            Button("清空图片选择", action: onClear)
              .disabled(selectedIDs.isEmpty)
            Spacer()
            Button("完成") { isPresented = false }
              .keyboardShortcut(.defaultAction)
          }
        }
      }
      .padding(WorkbenchSpacing.content)
      .frame(minWidth: 280)
    }
  }
}
