import SwiftUI

struct BrowserWorkbenchMenuStatusLabel: View {
  @ObservedObject var browser: BrowserWorkbenchController

  var body: some View {
    let remoteOnline = browser.onlineRemoteDeviceCount
    HStack(spacing: 2) {
      Image(systemName: browser.menuBarSystemImage)
      if remoteOnline > 0 {
        Text(verbatim: "\(remoteOnline)")
          .font(.workbenchMetadata.monospacedDigit())
      }
    }
    .accessibilityLabel(Text("RepoPress Studio"))
    .accessibilityValue(Text(verbatim: statusDescription(remoteOnline: remoteOnline)))
  }

  private func statusDescription(remoteOnline: Int) -> String {
    if browser.starting { return String(localized: "服务正在启动…") }
    guard browser.running else { return String(localized: "已停止") }
    if remoteOnline > 0 {
      return String(localized: "\(remoteOnline.formatted()) 台远程设备在线")
    }
    return browser.activeRemoteOrigin != nil
      ? String(localized: "已启用远程访问") : String(localized: "仅本机可用")
  }
}

struct BrowserWorkbenchSiteHeader<SiteSource: ObservableObject>: View {
  @ObservedObject var siteSource: SiteSource
  let siteName: KeyPath<SiteSource, String>
  let activeSiteID: KeyPath<SiteSource, UUID>
  let sites: () -> [(id: UUID, name: String)]
  let selectSite: (UUID) -> Void

  var body: some View {
    let name = siteSource[keyPath: siteName]
    let currentID = siteSource[keyPath: activeSiteID]
    let profiles = sites()
    HStack(spacing: WorkbenchSpacing.control) {
      Label {
        Text(verbatim: name)
          .lineLimit(1)
          .truncationMode(.tail)
      } icon: {
        Image(systemName: "globe")
      }
      .font(.workbenchHeadline)
      .help(name)
      .accessibilityLabel(Text("当前站点"))
      .accessibilityValue(Text(verbatim: name))
      .accessibilityIdentifier("browser-workbench-current-site")

      Spacer(minLength: WorkbenchSpacing.tight)

      if profiles.count > 1 {
        Menu {
          ForEach(profiles, id: \.id) { profile in
            Button {
              selectSite(profile.id)
            } label: {
              if profile.id == currentID {
                Label(profile.name, systemImage: "checkmark")
              } else {
                Text(verbatim: profile.name)
              }
            }
            .accessibilityIdentifier("browser-workbench-switch-site-" + profile.id.uuidString)
          }
        } label: {
          Label("切换站点", systemImage: "arrow.left.arrow.right")
            .labelStyle(.titleAndIcon)
            .font(.workbenchMetadata)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel(Text("切换站点"))
        .accessibilityIdentifier("browser-workbench-site-switcher")
      }
    }
  }
}

struct BrowserWorkbenchActivityBanner<ActivitySource: ObservableObject>: View {
  @ObservedObject var activity: ActivitySource
  let isPublishing: KeyPath<ActivitySource, Bool>
  let saveError: KeyPath<ActivitySource, String?>

  var body: some View {
    if activity[keyPath: isPublishing] {
      HStack(spacing: WorkbenchSpacing.icon) {
        ProgressView()
          .controlSize(.small)
          .accessibilityHidden(true)
        Text("正在提交并推送站点内容…")
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.progress)
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.tight)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .fill(WorkbenchTheme.progress.opacity(0.10))
      )
      .accessibilityIdentifier("browser-workbench-publishing-banner")
    } else if let errorText = activity[keyPath: saveError], !errorText.isEmpty {
      HStack(alignment: .top, spacing: WorkbenchSpacing.icon) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: WorkbenchIconSize.inline))
          .foregroundStyle(WorkbenchTheme.risk)
          .accessibilityHidden(true)
        Text(verbatim: errorText)
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.risk)
          .lineLimit(2)
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.tight)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .fill(WorkbenchTheme.risk.opacity(0.10))
      )
      .accessibilityIdentifier("browser-workbench-save-error-banner")
    }
  }
}

struct BrowserWorkbenchQuickWorkspaceSection<SiteSource: ObservableObject>: View {
  @ObservedObject var siteSource: SiteSource
  let activeSiteID: KeyPath<SiteSource, UUID>
  let recentDrafts: (UUID) -> [(id: UUID, title: String)]
  let captureQuickNote: (String, Bool) -> UUID?
  let enqueueShortcut: (WorkbenchShortcutRequest) -> Void
  let openMainWindow: () -> Void
  @State private var showingQuickNote = false
  @State private var quickNoteText = ""
  @State private var quickNoteIsPrivate = false
  @State private var quickNoteFeedback: (message: String, isError: Bool, createdID: UUID?)?
  @State private var feedbackDismissTask: Task<Void, Never>?

  var body: some View {
    let siteID = siteSource[keyPath: activeSiteID]
    let recent = recentDrafts(siteID)
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.control) {
        Button {
          enqueueShortcut(.newArticle)
          openMainWindow()
        } label: {
          Label("新建文章", systemImage: "plus.square")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("browser-workbench-new-article")

        Button {
          showingQuickNote.toggle()
        } label: {
          Label("速记", systemImage: showingQuickNote ? "chevron.up" : "bolt.horizontal")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("browser-workbench-toggle-quick-note")

        Spacer(minLength: WorkbenchSpacing.tight)

        if !recent.isEmpty {
          Menu {
            ForEach(recent, id: \.id) { draft in
              let title =
                draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(localized: "无标题草稿") : draft.title
              Button {
                enqueueShortcut(.openArticle(draft.id))
                openMainWindow()
              } label: {
                Text(verbatim: title)
              }
              .accessibilityIdentifier("browser-workbench-recent-draft-" + draft.id.uuidString)
            }
          } label: {
            Label("最近草稿", systemImage: "clock")
              .font(.workbenchMetadata)
          }
          .menuStyle(.borderlessButton)
          .fixedSize()
          .accessibilityLabel(Text("最近草稿"))
          .accessibilityIdentifier("browser-workbench-recent-drafts-menu")
        }
      }

      if showingQuickNote {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          TextField("1 秒速记微笔记…", text: $quickNoteText, axis: .vertical)
            .lineLimit(1...3)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("速记微笔记")
            .onChange(of: quickNoteText) { _, newValue in
              if !newValue.isEmpty { quickNoteFeedback = nil }
            }
            .accessibilityIdentifier("browser-workbench-quick-note-input")

          HStack(spacing: WorkbenchSpacing.control) {
            Toggle("私密", isOn: $quickNoteIsPrivate)
              .toggleStyle(.checkbox)
              .font(.workbenchMetadata)
              .accessibilityIdentifier("browser-workbench-quick-note-private")
            Spacer()
            Button("记入") {
              submitQuickNote()
            }
            .workbenchProminentActionStyle()
            .controlSize(.small)
            .disabled(quickNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("browser-workbench-quick-note-submit")
          }
        }
      }

      if let feedback = quickNoteFeedback {
        HStack(spacing: WorkbenchSpacing.control) {
          Text(verbatim: feedback.message)
            .font(.workbenchMetadata)
            .foregroundStyle(feedback.isError ? WorkbenchTheme.risk : WorkbenchTheme.success)
            .accessibilityIdentifier("browser-workbench-quick-note-feedback")
          Spacer()
          if let createdID = feedback.createdID {
            Button("在主窗口打开") {
              enqueueShortcut(.openArticle(createdID))
              openMainWindow()
            }
            .buttonStyle(.borderless)
            .font(.workbenchMetadata)
            .accessibilityIdentifier("browser-workbench-open-captured-note")
          }
        }
      }
    }
    .onDisappear {
      feedbackDismissTask?.cancel()
    }
  }

  private func submitQuickNote() {
    let trimmed = quickNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    feedbackDismissTask?.cancel()
    if let createdID = captureQuickNote(trimmed, quickNoteIsPrivate) {
      quickNoteText = ""
      showingQuickNote = false
      quickNoteFeedback = (String(localized: "已保存速记。"), false, createdID)
      feedbackDismissTask = Task { @MainActor in
        do { try await Task.sleep(for: .seconds(4)) } catch { return }
        guard !Task.isCancelled else { return }
        if quickNoteFeedback?.createdID == createdID {
          quickNoteFeedback = nil
        }
      }
    } else {
      quickNoteFeedback = (String(localized: "速记保存失败，请在主窗口检查仓库状态。"), true, nil)
    }
  }
}

@MainActor
enum BrowserWorkbenchMenuInsertionBinding {
  static func effective(
    preference: Binding<Bool>,
    menuOnlyAtLaunch: Bool
  ) -> Binding<Bool> {
    Binding(
      get: { menuOnlyAtLaunch || preference.wrappedValue },
      set: { requested in
        guard !menuOnlyAtLaunch, preference.wrappedValue != requested else { return }
        preference.wrappedValue = requested
      }
    )
  }
}
