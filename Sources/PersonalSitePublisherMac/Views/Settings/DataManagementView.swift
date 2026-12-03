import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

enum DataManagementSection: String, CaseIterable, Identifiable {
  case drafts
  case backup
  case migration

  var id: String { rawValue }

  var title: String {
    switch self {
    case .drafts:
      return String(localized: "草稿生命周期")
    case .backup:
      return String(localized: "备份与恢复")
    case .migration:
      return String(localized: "内容迁移")
    }
  }

  var systemImage: String {
    switch self {
    case .drafts:
      return "clock.arrow.circlepath"
    case .backup:
      return "externaldrive"
    case .migration:
      return "arrow.triangle.2.circlepath.doc.on.clipboard"
    }
  }

  var subtitle: String {
    switch self {
    case .drafts:
      return String(localized: "版本、回收站和仓库待清理")
    case .backup:
      return String(localized: "立即备份、预览恢复和自动备份保存位置")
    case .migration:
      return String(localized: "导入外部内容或跨端交换文件，写入前先预览")
    }
  }
}

enum DataManagementTaskPresentation: Equatable {
  case sheet
}

enum DataManagementTask: String, CaseIterable, Identifiable {
  case drafts
  case storage
  case backup
  case migration

  var id: String { rawValue }

  var title: String {
    switch self {
    case .drafts:
      return String(localized: "草稿与版本")
    case .storage:
      return String(localized: "存储与清理")
    case .backup:
      return String(localized: "备份与恢复")
    case .migration:
      return String(localized: "内容迁移")
    }
  }

  var subtitle: String {
    switch self {
    case .drafts:
      return String(localized: "查看版本历史、回收站和待清理的仓库文件。")
    case .storage:
      return String(localized: "查看空间占用，清理资料库数据，或更改存储位置。")
    case .backup:
      return String(localized: "完整备份工作区、从备份恢复，并设置自动备份。")
    case .migration:
      return String(localized: "导入外部内容，或在设备之间交换站点配置、草稿和附件。")
    }
  }

  var systemImage: String {
    switch self {
    case .drafts:
      return "clock.arrow.circlepath"
    case .storage:
      return "internaldrive"
    case .backup:
      return "externaldrive.badge.timemachine"
    case .migration:
      return "arrow.triangle.2.circlepath.doc.on.clipboard"
    }
  }

  var actionTitle: String {
    String(localized: "打开\(title)")
  }

  var presentation: DataManagementTaskPresentation { .sheet }

  init(destination: SettingsDataDestination) {
    switch destination {
    case .drafts:
      self = .drafts
    case .backup:
      self = .backup
    case .migration:
      self = .migration
    }
  }

  init(section: DataManagementSection) {
    switch section {
    case .drafts:
      self = .drafts
    case .backup:
      self = .backup
    case .migration:
      self = .migration
    }
  }
}

enum DataManagementLayout {
  static let minimumTaskCardWidth: CGFloat = 240
  static let gridSpacing = WorkbenchSpacing.card
}

@MainActor
struct DataManagementView: View {
  let store: WorkbenchStore
  let rssStore: RSSReaderStore?
  @ObservedObject var launchCoordinator: WorkbenchLaunchCoordinator
  let navigationDestination: SettingsDestination?
  let navigationRequestID: UUID
  @ObservedObject private var backupScheduler: WorkspaceBackupScheduler
  @ObservedObject private var dataManagement: WorkbenchDataManagementFeatureFacade
  @State private var initialBackupURL: URL?
  @State private var presentedTask: DataManagementTask?
  @State private var restoreExit = RestoreExitAfterSheetDismissal()

  init(
    store: WorkbenchStore,
    rssStore: RSSReaderStore?,
    launchCoordinator: WorkbenchLaunchCoordinator,
    navigationDestination: SettingsDestination?,
    navigationRequestID: UUID
  ) {
    self.store = store
    self.rssStore = rssStore
    self.launchCoordinator = launchCoordinator
    self.navigationDestination = navigationDestination
    self.navigationRequestID = navigationRequestID
    _backupScheduler = ObservedObject(wrappedValue: store.workspaceBackupScheduler)
    _dataManagement = ObservedObject(wrappedValue: store.dataManagement)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
        SettingsSubsectionAnchor(subsection: .dataDrafts)
        taskSection(for: .drafts)
        SettingsSubsectionAnchor(subsection: .dataStorage)
        taskSection(for: .storage)
        SettingsSubsectionAnchor(subsection: .dataBackup)
        taskSection(for: .backup)
        SettingsSubsectionAnchor(subsection: .dataMigration)
        taskSection(for: .migration)
      }
      .padding(WorkbenchSpacing.content)
      .frame(maxWidth: .infinity, alignment: .topLeading)
    }
    // Match the horizontal content inset used by Form-backed Settings pages so
    // this page's native scroll view and visible thumb share the same trailing
    // content-panel edge.
    .padding(.horizontal, WorkbenchSpacing.content)
    .task(id: navigationRequestID) {
      presentRequestedTask()
    }
    .sheet(item: $presentedTask, onDismiss: dataTaskDidDismiss) { task in
      taskSheet(for: task)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("data-management-settings")
  }

  private func taskSection(for task: DataManagementTask) -> some View {
    GroupBox {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
        if task == .migration {
          Text(DataManagementTask.migration.subtitle)
            .font(.workbenchBody)
            .foregroundStyle(.workbenchSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("data-management-migration-overview")
        } else {
          LazyVGrid(
            columns: [
              GridItem(
                .adaptive(minimum: DataManagementLayout.minimumTaskCardWidth),
                spacing: DataManagementLayout.gridSpacing, alignment: .topLeading)
            ],
            alignment: .leading,
            spacing: DataManagementLayout.gridSpacing
          ) {
            overviewMetric(for: task)
          }
          .accessibilityIdentifier("data-management-\(task.rawValue)-overview")
        }

        HStack {
          if task == .backup, let backup = backupScheduler.latestBackup {
            Button("预览并恢复…") {
              initialBackupURL = backup.url
              present(.backup)
            }
          }
          Spacer(minLength: 0)
          Button {
            present(task)
          } label: {
            Label(task.actionTitle, systemImage: "arrow.up.forward.app")
          }
          .buttonStyle(.bordered)
          .accessibilityIdentifier("data-management-task-\(task.rawValue)")
        }
      }
      .padding(.top, WorkbenchSpacing.tight)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("data-management-\(task.rawValue)-tasks")
    } label: {
      Label(task.title, systemImage: task.systemImage)
        .font(.workbenchSectionTitle)
    }
  }

  @ViewBuilder
  private func overviewMetric(for task: DataManagementTask) -> some View {
    switch task {
    case .drafts:
      overviewMetric(
        title: String(localized: "草稿"),
        value: dataManagement.draftCount.formatted(),
        detail: String(localized: "工作台中的草稿"),
        systemImage: "doc.text"
      )
      overviewMetric(
        title: String(localized: "待恢复与清理"),
        value: pendingItemCount.formatted(),
        detail: pendingItemDetail,
        systemImage: pendingItemCount == 0 ? "checkmark.circle" : "exclamationmark.triangle"
      )
    case .storage:
      let root = launchCoordinator.phase == .ready ? dataManagement.workspaceRestoreDirectory : nil
      overviewMetric(
        title: String(localized: "数据文件夹"),
        value: root?.lastPathComponent ?? String(localized: "待准备"),
        detail: root?.path ?? String(localized: "请先在主窗口完成设置"),
        systemImage: root == nil ? "folder.badge.questionmark" : "folder.badge.checkmark"
      )
    case .backup:
      overviewMetric(
        title: String(localized: "最近备份"),
        value: latestBackupValue,
        detail: latestBackupDetail,
        systemImage: backupScheduler.latestBackup == nil
          ? "externaldrive"
          : "checkmark.shield"
      )
    case .migration:
      EmptyView()
    }
  }

  private func overviewMetric(
    title: String,
    value: String,
    detail: String,
    systemImage: String
  ) -> some View {
    HStack(alignment: .top, spacing: WorkbenchSpacing.card) {
      Image(systemName: systemImage)
        .font(.workbenchTitle3)
        .foregroundStyle(.workbenchSecondary)
        .frame(width: 24)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 3) {
        Text(title)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Text(value)
          .font(.workbenchMetricValue)
        Text(detail)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .padding(WorkbenchSpacing.card)
    .accessibilityElement(children: .combine)
  }

  private var pendingItemCount: Int {
    dataManagement.recycledDraftCount + dataManagement.pendingRepositoryCleanupCount
  }

  private var pendingItemDetail: String {
    let recycledDraftCount = dataManagement.recycledDraftCount
    let repositoryCleanupCount = dataManagement.pendingRepositoryCleanupCount
    return String(
      localized: "\(recycledDraftCount) 篇在回收站 · \(repositoryCleanupCount) 项仓库待清理"
    )
  }

  private var latestBackupValue: String {
    guard let lastBackupAt = backupScheduler.latestBackup?.createdAt else {
      return String(localized: "尚无")
    }
    return lastBackupAt.formatted(date: .abbreviated, time: .shortened)
  }

  private var latestBackupDetail: String {
    guard let record = backupScheduler.latestBackup else {
      return String(localized: "建议创建并校验第一个工作区备份")
    }
    let kind = record.isAutomatic ? String(localized: "自动备份") : String(localized: "手动备份")
    return [kind, record.url.path].joined(separator: "\n")
  }

  private func presentRequestedTask() {
    guard case .data(let destination) = navigationDestination else { return }
    present(DataManagementTask(destination: destination))
  }

  private func present(_ task: DataManagementTask) {
    guard !restoreExit.isPending else { return }
    switch task.presentation {
    case .sheet:
      presentedTask = task
    }
  }

  private func dismissDataTaskAfterRestore(_ task: DataManagementTask) {
    guard presentedTask == task else { return }
    restoreExit.request(after: .dataTask)
    presentedTask = nil
  }

  private func dataTaskDidDismiss() {
    initialBackupURL = nil
    // AppKit declines termination while a sheet is still attached to the Settings window.
    guard restoreExit.consumeDismissal(of: .dataTask) else { return }
    RestoreExitAfterSheetDismissal.terminateApplication()
  }

  @ViewBuilder
  private func taskSheet(for task: DataManagementTask) -> some View {
    switch task {
    case .drafts:
      DraftLifecycleCenterView(store: store, presentation: .standalone)
    case .storage, .backup:
      if rssStore != nil {
        DataManagementStorageTaskSheet(
          task: task,
          store: store,
          launchCoordinator: launchCoordinator,
          backupScheduler: backupScheduler, initialBackupURL: initialBackupURL
        ) {
          dismissDataTaskAfterRestore(task)
        }
      } else {
        DataManagementUnavailableTaskSheet(task: task)
      }
    case .migration:
      ContentMigrationAssistantView(store: store)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

@MainActor
private struct DataManagementStorageTaskSheet: View {
  let task: DataManagementTask
  let store: WorkbenchStore
  @ObservedObject var launchCoordinator: WorkbenchLaunchCoordinator
  @ObservedObject var backupScheduler: WorkspaceBackupScheduler
  let initialBackupURL: URL?
  let onRestorePreviewDismissed: @MainActor () -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 0) {
      taskHeader
      Divider()
      StorageManagementView(
        store: store,
        coordinator: launchCoordinator,
        backupScheduler: backupScheduler,
        presentation: .standalone,
        scope: task == .storage ? .storageAndCleanup : .backupAndRestore,
        initialBackupURL: initialBackupURL, onRestorePreviewDismissed: onRestorePreviewDismissed
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .workbenchSheetSize(.wide)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("data-management-\(task.rawValue)-task")
  }

  private var taskHeader: some View {
    HStack(alignment: .top, spacing: WorkbenchSpacing.card) {
      Image(systemName: task.systemImage)
        .font(.workbenchTitle2)
        .foregroundStyle(.workbenchSecondary)
        .frame(width: 28)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 3) {
        Text(task.title)
          .font(.workbenchPageTitle)
        Text(task.subtitle)
          .font(.workbenchPageSubtitle)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      Spacer(minLength: WorkbenchSpacing.content)

      Button("完成") {
        dismiss()
      }
      .keyboardShortcut(.cancelAction)
      .accessibilityIdentifier("data-management-\(task.rawValue)-task-close")
    }
    .padding(WorkbenchSpacing.page)
  }
}

private struct DataManagementUnavailableTaskSheet: View {
  let task: DataManagementTask
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label(task.title, systemImage: task.systemImage)
          .font(.workbenchPageTitle)
        Spacer()
        Button("完成") {
          dismiss()
        }
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("data-management-\(task.rawValue)-task-close")
      }
      .padding(WorkbenchSpacing.page)

      Divider()

      EmptyStateView(
        title: "数据管理暂不可用",
        message: "请先在主窗口完成数据文件夹设置。",
        systemImage: "externaldrive"
      )
    }
    .workbenchSheetSize(.detail)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("data-management-\(task.rawValue)-task")
  }
}
