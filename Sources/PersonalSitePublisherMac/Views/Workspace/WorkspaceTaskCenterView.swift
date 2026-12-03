import AppKit
import PublishingWorkbenchCore
import SwiftUI

struct WorkspaceTaskCenterView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var activityStatus: WorkbenchActivityStatusFacade
  /// Action routing intentionally retains the full store without observing it.
  /// Task and history panes observe their own facades, so editor and unrelated
  /// workspace mutations do not invalidate them.
  private let store: WorkbenchStore
  private let windowSession: WorkspaceWindowSession
  @State private var retryingTaskID: String?
  @State private var duplicateChargeConfirmationTask: WorkbenchTaskItem?
  @State private var expandedTaskIDs = Set<String>()
  @State private var copiedDiagnosticTaskID: String?
  @State private var statusFilter: WorkspaceTaskCenterPresentation.StatusFilter = .all
  @State private var searchText = ""
  @State private var taskActionFeedback: String?
  @State private var focusedReleaseRecord: TaskCenterReleaseRecordFocus?

  init(store: WorkbenchStore, windowSession: WorkspaceWindowSession) {
    self.store = store
    self.windowSession = windowSession
    _activityStatus = ObservedObject(wrappedValue: store.activityStatus)
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      WorkspaceBackupStatusHost(scheduler: store.workspaceBackupScheduler)
        .padding(.horizontal, WorkbenchSpacing.card)
        .padding(.bottom, WorkbenchSpacing.card)
      TabView {
        taskList
          .tabItem { Label("任务", systemImage: "list.bullet.rectangle") }
        WorkspaceTaskCenterActivityView(
          operationLog: store.operationLog,
          openSyncWorkspace: {
            WorkspaceTaskCenterNavigation.openSyncWorkspace(
              store: store, windowSession: windowSession
            )
            dismiss()
          }
        )
        .tabItem { Label("活动记录", systemImage: "clock.arrow.circlepath") }
      }
      .padding([.horizontal, .bottom], WorkbenchSpacing.card)
    }
    .frame(minWidth: 800, idealWidth: 900, minHeight: 580, idealHeight: 640)
    .onExitCommand { dismiss() }
    .confirmationDialog(
      "重新生成可能重复计费",
      isPresented: Binding(
        get: { duplicateChargeConfirmationTask != nil },
        set: { isPresented in
          if !isPresented {
            duplicateChargeConfirmationTask = nil
          }
        }
      ),
      titleVisibility: .visible
    ) {
      Button("重新生成", role: .destructive) {
        guard let task = duplicateChargeConfirmationTask else { return }
        duplicateChargeConfirmationTask = nil
        beginRetry(task, confirmingPossibleDuplicateCharge: true)
      }
      Button("取消", role: .cancel) {
        duplicateChargeConfirmationTask = nil
      }
    } message: {
      Text("继续将移除当前未完成的回复并重新生成，可能消耗额外配额。")
    }
    .sheet(item: $focusedReleaseRecord) { focus in
      VStack(spacing: 0) {
        ReleaseHistoryDetailView(store: store, focusedRecordID: focus.id)
        Divider()
        Button(String(localized: "关闭")) {
          focusedReleaseRecord = nil
        }
        .keyboardShortcut(.cancelAction)
        .padding()
      }
      .frame(minWidth: 760, minHeight: 620)
    }
    .accessibilityLabel("任务中心")
    .accessibilityIdentifier("workspace-task-center")
  }

  private var header: some View {
    HStack(spacing: 10) {
      Image(systemName: "list.bullet.rectangle.portrait")
        .foregroundStyle(.workbenchSecondary)
      VStack(alignment: .leading, spacing: 2) {
        Text("任务中心")
          .font(.workbenchHeadline)
        Text(headerDetail)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      Spacer()
      Button("关闭") { dismiss() }
        .keyboardShortcut(.cancelAction)
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.card)
  }

  private var headerDetail: String {
    let active = activityStatus.activeTaskCount
    let failed = activityStatus.failedTaskCount
    let waiting = activityStatus.waitingTaskCount
    if waiting > 0 {
      return String(localized: "进行中 \(active) · 失败 \(failed) · 等待处理 \(waiting)")
    }
    if active == 0, failed == 0 {
      return String(localized: "所有后台任务均已完成")
    }
    return String(localized: "进行中 \(active) · 失败待处理 \(failed)")
  }

  private var hasActiveTaskFilters: Bool {
    statusFilter != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private var filteredTasks: [WorkbenchTaskItem] {
    WorkspaceTaskCenterPresentation.filtered(
      activityStatus.taskCenterItems,
      statusFilter: statusFilter,
      searchText: searchText
    )
  }

  private var taskFilterBar: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.icon) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.workbenchSecondary)
          .accessibilityHidden(true)
        TextField("搜索任务名称或说明", text: $searchText)
          .textFieldStyle(.plain)
          .accessibilityLabel("搜索任务名称或说明")
          .accessibilityIdentifier("workspace-task-center-search")
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
          }
          .buttonStyle(.borderless)
          .help("清空搜索词")
          .accessibilityLabel("清空搜索词")
          .accessibilityIdentifier("workspace-task-center-search-clear")
        }
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.icon)
      .background(
        WorkbenchBackgroundStyle.control,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )

      Picker("任务状态", selection: $statusFilter) {
        ForEach(WorkspaceTaskCenterPresentation.StatusFilter.allCases) { candidate in
          Text(candidate.title).tag(candidate)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(maxWidth: 280)
      .accessibilityLabel("任务状态")
      .accessibilityIdentifier("workspace-task-center-status-filter")
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.top, WorkbenchSpacing.control)
  }

  private var taskList: some View {
    VStack(spacing: 0) {
      if !activityStatus.taskCenterItems.isEmpty {
        taskFilterBar
      }
      if let taskActionFeedback {
        AccessibleStatusMessage(message: taskActionFeedback, severity: .info)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(WorkbenchSpacing.content)
          .accessibilityIdentifier("workspace-task-action-feedback")
      }
      ScrollView {
        if activityStatus.taskCenterItems.isEmpty {
          EmptyStateView(
            title: "暂无任务",
            message: "AI 请求、资料导入、图片处理、站点扫描、Git 推送和部署状态会集中显示在这里。",
            systemImage: "checkmark.circle",
            density: .compactPane
          )
          .frame(maxWidth: .infinity, minHeight: 240)
        } else if filteredTasks.isEmpty {
          VStack(spacing: WorkbenchSpacing.control) {
            EmptyStateView(
              title: "没有匹配的任务",
              message: "尝试调整搜索词或切换任务状态筛选。",
              systemImage: "line.3.horizontal.decrease.circle",
              density: .compactPane
            )
            if hasActiveTaskFilters {
              Button("重置筛选") {
                searchText = ""
                statusFilter = .all
              }
              .buttonStyle(.bordered)
              .accessibilityIdentifier("workspace-task-center-reset-filters")
            }
          }
          .frame(maxWidth: .infinity, minHeight: 220)
        } else {
          LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(filteredTasks) {
              task in
              WorkspaceTaskCenterRow(
                task: task,
                isRetrying: retryingTaskID == task.id,
                isExpanded: expandedTaskIDs.contains(task.id),
                isDiagnosticCopied: copiedDiagnosticTaskID == task.id,
                retry: { retry(task) },
                locate: { _ = locate(task) },
                cancel: { cancel(task) },
                toggleDetails: { toggleDetails(task) },
                copyDiagnostic: { copyDiagnostic(for: task) }
              )
            }
          }
          .padding(WorkbenchSpacing.content)
        }
      }
    }
    .accessibilityIdentifier("workspace-task-center-tasks")
  }

  private func retry(_ task: WorkbenchTaskItem) {
    guard task.canRetry else { return }
    if task.requiresDuplicateChargeConfirmation {
      guard retryingTaskID == nil else { return }
      duplicateChargeConfirmationTask = task
      return
    }
    beginRetry(task)
  }

  private func beginRetry(
    _ task: WorkbenchTaskItem,
    confirmingPossibleDuplicateCharge: Bool = false
  ) {
    guard task.canRetry, retryingTaskID == nil else { return }
    if task.requiresPublishReview {
      guard locate(task) else { return }
      taskActionFeedback = String(localized: "请在原记录核对分支与发布方式，重新审阅后执行；未自动提交或推送。")
      return
    }
    retryingTaskID = task.id
    Task { @MainActor in
      await activityStatus.retryTask(
        task,
        confirmingPossibleDuplicateCharge: confirmingPossibleDuplicateCharge
      )
      retryingTaskID = nil
    }
  }

  @discardableResult
  private func locate(_ task: WorkbenchTaskItem) -> Bool {
    if let message = WorkspaceTaskCenterNavigation.locate(
      task, store: store, windowSession: windowSession
    ) {
      taskActionFeedback = message
      return false
    }
    if case .releaseRecord(let recordID) = task.target {
      focusedReleaseRecord = TaskCenterReleaseRecordFocus(id: recordID)
    } else {
      dismiss()
    }
    taskActionFeedback = String(localized: "已定位到任务目标。")
    return true
  }

  private func cancel(_ task: WorkbenchTaskItem) {
    taskActionFeedback =
      activityStatus.cancelTask(task)
      ?? String(localized: "已请求停止该任务。")
  }

  private func toggleDetails(_ task: WorkbenchTaskItem) {
    if expandedTaskIDs.contains(task.id) {
      expandedTaskIDs.remove(task.id)
    } else {
      expandedTaskIDs.insert(task.id)
    }
  }

  private func copyDiagnostic(for task: WorkbenchTaskItem) {
    let taskID = task.id
    ClipboardWriter.copy(
      task.diagnosticText,
      successMessage: String(localized: "已复制任务诊断。"),
      announce: EditorAccessibilityAnnouncementCenter.announce
    ) { message in
      copiedDiagnosticTaskID = taskID
      taskActionFeedback = message
      Task { @MainActor in
        do {
          try await Task.sleep(for: .milliseconds(1500))
        } catch {
          return
        }
        if copiedDiagnosticTaskID == taskID { copiedDiagnosticTaskID = nil }
      }
    }
  }
}

/// Observe only the scheduler leaf; presenting status never starts file IO.
private struct WorkspaceBackupStatusHost: View {
  @ObservedObject var scheduler: WorkspaceBackupScheduler

  var body: some View {
    let lastPath = scheduler.settings.lastBackupPath.map {
      URL(fileURLWithPath: $0).standardizedFileURL.path
    }
    let hasValidation = scheduler.recentBackups.contains {
      $0.backupURL.standardizedFileURL.path == lastPath
    }
    WorkspaceBackupStatusView(
      presentation: WorkspaceBackupStatusPresentation(
        settings: scheduler.settings,
        cloudUploadStatus: scheduler.cloudUploadStatus,
        isRunning: scheduler.isRunning,
        hasFullValidationRecord: hasValidation,
        invalidRecentBackupCount: scheduler.invalidRecentBackupCount,
        statusLevel: scheduler.statusLevel,
        statusMessage: scheduler.statusMessage
      )
    )
  }
}

private struct TaskCenterReleaseRecordFocus: Identifiable {
  let id: UUID
}

private struct WorkspaceTaskCenterRow: View {
  let task: WorkbenchTaskItem
  let isRetrying: Bool
  let isExpanded: Bool
  let isDiagnosticCopied: Bool
  let retry: () -> Void
  let locate: () -> Void
  let cancel: () -> Void
  let toggleDetails: () -> Void
  let copyDiagnostic: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: task.kind.systemImage)
          .font(.system(size: WorkbenchIconSize.toolbar, weight: .semibold))
          .foregroundStyle(statusColor)
          .frame(width: 22, height: 22)

        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 7) {
            Text(task.title)
              .font(.workbenchBody.weight(.semibold))
            Text(task.state.title)
              .font(.workbenchMetadata.weight(.medium))
              .foregroundStyle(statusColor)
          }
          if let checkedAt = task.checkedAt {
            Text("最近检查：\(checkedAt.formatted(date: .abbreviated, time: .shortened))")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
          Text(task.primaryPresentationDetail)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        }

        Spacer(minLength: 8)

        VStack(alignment: .trailing, spacing: 5) {
          if task.canRetry {
            Button {
              retry()
            } label: {
              if isRetrying {
                ProgressView()
                  .controlSize(.small)
              } else {
                Label(
                  task.retryTitle,
                  systemImage: task.requiresPublishReview
                    ? "doc.text.magnifyingglass" : "arrow.clockwise")
              }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isRetrying)
            .accessibilityIdentifier("workspace-task-retry-\(task.id)")
          }
          if task.canCancel {
            Button(String(localized: "停止"), role: .destructive, action: cancel)
              .buttonStyle(.bordered)
              .controlSize(.small)
              .accessibilityIdentifier("workspace-task-cancel-\(task.id)")
          }
        }
      }

      if let progress = task.progress {
        HStack(spacing: 8) {
          ProgressView(value: progress)
            .progressViewStyle(.linear)
          Text("\(Int(progress * 100))%")
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("任务进度")
        .accessibilityValue("\(Int(progress * 100))% · \(task.detail)")
      } else if task.isActive {
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel("任务进行中")
      }

      HStack(spacing: 10) {
        Button(
          isExpanded ? String(localized: "收起详情") : String(localized: "查看详情"),
          action: toggleDetails
        )
        .buttonStyle(.borderless)
        .accessibilityIdentifier("workspace-task-details-\(task.id)")
        if task.target != nil {
          Button(String(localized: "定位目标"), action: locate)
            .buttonStyle(.borderless)
            .accessibilityIdentifier("workspace-task-locate-\(task.id)")
        }
        Button(action: copyDiagnostic) {
          if isDiagnosticCopied {
            Label("已复制诊断", systemImage: "checkmark")
              .foregroundStyle(WorkbenchTheme.success)
          } else {
            Text("复制诊断")
          }
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("workspace-task-copy-diagnostic-\(task.id)")
        Spacer()
      }
      .font(.workbenchMetadata)

      if isExpanded {
        Text(task.diagnosticText)
          .font(.workbenchMetadata.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(WorkbenchSpacing.control)
          .background(
            WorkbenchBackgroundStyle.control,
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          )
          .accessibilityIdentifier("workspace-task-diagnostic-\(task.id)")
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .stroke(statusColor.opacity(0.18), lineWidth: 1)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace-task-row-\(task.id)")
  }

  private var statusColor: Color {
    switch task.state {
    case .running:
      return WorkbenchTheme.progress
    case .failed:
      return WorkbenchTheme.risk
    case .completed:
      return WorkbenchTheme.success
    case .needsAttention:
      return WorkbenchTheme.warning
    case .cancelled, .waiting:
      return WorkbenchTheme.neutral
    }
  }
}
