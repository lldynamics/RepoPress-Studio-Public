import Foundation
import SwiftUI

/// Only the user's intended next action crosses the data-root bootstrap.
enum FirstRunWritingStart {
  case folder(URL)
  case clone
  case localDraft
  case retryLocalDraft(String)
}

struct FirstRunWelcomeView: View {
  @Environment(\.workbenchAccentColor) private var accent
  let start: (FirstRunWritingStart) -> Void
  let rehearse: () -> Void
  private var folder: FirstRunSetupPath { .connectExistingRepository }
  private var clone: FirstRunSetupPath { .cloneRemoteRepository }
  private var local: FirstRunSetupPath { .localDrafts }
  @State private var isTargeted = false
  @State private var isChoosing = false
  @State private var invalidDrop = false

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      HStack(spacing: WorkbenchSpacing.content) {
        StudioIllustration(asset: .notebook, size: 64, fallback: "square.and.pencil")
        VStack(alignment: .leading, spacing: 4) {
          Text("从哪里开始写作？")
            .font(.workbenchTitle2.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
          Text("先写本地草稿，或连接已有站点。")
            .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      FirstRunWritingExperiencePicker()
      Button(action: chooseFolder) {
        VStack(spacing: WorkbenchSpacing.control) {
          StudioIllustration(asset: .box, size: 56, fallback: folder.systemImage)
          Text(folder.title)
            .font(.workbenchHeadline)
          Text("自动识别站点和文章目录，确认后再连接。")
            .font(.workbenchSupporting)
            .foregroundStyle(.workbenchSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 104)
        .padding(WorkbenchSpacing.card)
        .background(accent.opacity(isTargeted ? 0.14 : 0.05), in: panel)
        .overlay {
          panel.stroke(
            accent.opacity(isTargeted ? 0.9 : 0.45),
            style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        }
        .contentShape(panel)
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.card))
      .accessibilityLabel(Text(folder.title))
      .accessibilityHint(Text(folder.detail))
      .accessibilityIdentifier("first-run-choose-blog-folder")
      .keyboardShortcut(.defaultAction)
      .dropDestination(for: URL.self) { urls, _ in
        guard !isChoosing else { return false }
        guard urls.count == 1, let url = urls.first, url.isFileURL else {
          invalidDrop = true
          return false
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
          invalidDrop = true
          return false
        }
        invalidDrop = false
        start(.folder(url))
        return true
      } isTargeted: {
        isTargeted = $0
      }
      if invalidDrop {
        AccessibleStatusMessage(
          message: String(localized: "请一次拖入一个本地博客文件夹。"), severity: .warning)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: WorkbenchSpacing.control) { writingActions }
        VStack(spacing: WorkbenchSpacing.control) { writingActions }
      }
      Button {
        start(.clone)
      } label: {
        Label(clone.title, systemImage: clone.systemImage)
      }
      .buttonStyle(.link)
      .accessibilityHint(Text(clone.detail))
      .accessibilityIdentifier("first-run-open-clone")
    }
    .disabled(isChoosing)
  }

  private var panel: RoundedRectangle {
    RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
  }

  @ViewBuilder
  private var writingActions: some View {
    Button {
      start(.localDraft)
    } label: {
      Label(local.title, systemImage: local.systemImage)
        .frame(maxWidth: .infinity)
    }
    .accessibilityHint(Text(local.detail))
    .accessibilityIdentifier("first-run-write-local-draft")
    Button(action: rehearse) {
      HStack(spacing: 6) {
        StudioIllustration(asset: .world, size: 24, fallback: "play.rectangle")
        Text("练习首次发布")
      }
      .frame(maxWidth: .infinity)
    }
    .accessibilityHint("演练使用临时示例仓库。提交只在本机完成，退出后清除示例内容。")
    .accessibilityIdentifier("first-run-open-publishing-rehearsal")
  }

  private func chooseFolder() {
    guard !isChoosing else { return }
    isChoosing = true
    Task { @MainActor in
      defer { isChoosing = false }
      guard let url = await RepositorySelectionPanel.chooseDirectory() else { return }
      invalidDrop = false
      start(.folder(url))
    }
  }
}
