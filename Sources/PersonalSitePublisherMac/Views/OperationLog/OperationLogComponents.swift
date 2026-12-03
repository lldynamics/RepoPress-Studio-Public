import AppKit
import SwiftUI

struct OperationLogRow: View {
  let entry: OperationLogPresentation.Entry

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: entry.systemImage)
        .foregroundStyle(outcomeColor)
        .frame(width: 16)

      VStack(alignment: .leading, spacing: 3) {
        Text(entry.title)
          .lineLimit(1)
        if let targetLabel = entry.targetLabel {
          Text(targetLabel)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
        }
        HStack(spacing: 5) {
          Text(entry.outcomeDisplayName)
            .foregroundStyle(outcomeColor)
          Text(entry.occurredAt, format: .dateTime.hour().minute())
        }
        .font(.workbenchMetadata)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(entry.title)
    .accessibilityValue(operationLogAccessibilityValue(entry))
  }

  private var outcomeColor: Color {
    operationLogOutcomeColor(entry.outcome)
  }
}

struct OperationLogDetailView: View {
  let entry: OperationLogPresentation.Entry
  let openSyncWorkspace: () -> Void
  @State private var copiedEntryID: String?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        HStack(alignment: .top, spacing: 12) {
          Image(systemName: entry.systemImage)
            .font(.workbenchTitle2)
            .foregroundStyle(operationLogOutcomeColor(entry.outcome))
            .frame(width: 32)
          VStack(alignment: .leading, spacing: 4) {
            Text(entry.title)
              .font(.workbenchTitle2.weight(.semibold))
              .textSelection(.enabled)
            if let targetLabel = entry.targetLabel {
              Text(targetLabel)
                .foregroundStyle(.workbenchSecondary)
            }
          }
          Spacer(minLength: 0)
          VStack(alignment: .trailing, spacing: WorkbenchSpacing.tight) {
            Text(entry.outcomeDisplayName)
              .font(.workbenchBody.weight(.medium))
              .foregroundStyle(operationLogOutcomeColor(entry.outcome))
            Button {
              let entryID = entry.id
              ClipboardWriter.copy(
                entry.formattedClipboardSummary,
                successMessage: String(localized: "已复制活动摘要。"),
                announce: EditorAccessibilityAnnouncementCenter.announce
              ) { _ in
                copiedEntryID = entryID
                Task { @MainActor in
                  do {
                    try await Task.sleep(for: .milliseconds(1500))
                  } catch {
                    return
                  }
                  if copiedEntryID == entryID { copiedEntryID = nil }
                }
              }
            } label: {
              if copiedEntryID == entry.id {
                Label("已复制摘要", systemImage: "checkmark")
                  .foregroundStyle(WorkbenchTheme.success)
              } else {
                Label("复制摘要", systemImage: "doc.on.doc")
              }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("operation-log-copy-summary")
          }
        }

        detailSection("活动摘要") {
          Text(entry.summary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }

        detailSection("记录详情") {
          Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
            detailRow("类别", value: entry.categoryDisplayName)
            detailRow("结果", value: entry.outcomeDisplayName)
            detailRow("执行方", value: entry.actorDisplayName)
            detailRow(
              "时间",
              value: entry.occurredAt.formatted(.dateTime.year().month().day().hour().minute()))
          }
        }

        if entry.category == .publishing {
          detailSection("发布相关记录") {
            VStack(alignment: .leading, spacing: 10) {
              Text(entry.sourceLabel)
                .font(.workbenchBody)
                .foregroundStyle(.workbenchSecondary)
                .textSelection(.enabled)
              Button(action: openSyncWorkspace) {
                Label("前往同步工作区", systemImage: "arrow.right.circle")
              }
              .workbenchProminentActionStyle()
            }
          }
        }
      }
      .padding(WorkbenchSpacing.spacious)
      .frame(maxWidth: 880, alignment: .leading)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("operation-log-detail")
  }

  private func detailSection<Content: View>(
    _ title: LocalizedStringKey,
    @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(.workbenchHeadline)
      content()
    }
    .padding(WorkbenchSpacing.content)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel, style: .continuous)
        .strokeBorder(WorkbenchBorderStyle.hairline, lineWidth: 1)
    )
  }

  private func detailRow(_ title: LocalizedStringKey, value: String) -> some View {
    GridRow {
      Text(title)
        .foregroundStyle(.workbenchSecondary)
      Text(value)
        .textSelection(.enabled)
    }
  }
}

private func operationLogOutcomeColor(_ outcome: OperationLogPresentation.Outcome) -> Color {
  switch outcome {
  case .succeeded, .recorded, .observed:
    return WorkbenchTheme.success
  case .partial:
    return WorkbenchTheme.warning
  case .failed:
    return WorkbenchTheme.risk
  case .cancelled:
    return WorkbenchTheme.secondaryText
  }
}

private func operationLogAccessibilityValue(_ entry: OperationLogPresentation.Entry) -> String {
  let target = entry.targetLabel.map { " · \($0)" } ?? ""
  return
    "\(entry.outcomeDisplayName) · \(entry.occurredAt.formatted(.dateTime.hour().minute()))\(target)"
}
