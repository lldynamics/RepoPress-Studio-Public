import AppKit

extension PersonalSitePublisherMacAppDelegate {
  func finalizeStagedRestoreForExit(_ mayExit: Bool) -> Bool {
    do {
      try launchCoordinator?.restoreExitRequest.finish(
        mayExit: mayExit, currentTarget: workbenchStore?.dataManagement.workspaceRestoreDirectory)
      return mayExit
    } catch {
      let alert = NSAlert(error: error)
      Task { _ = await WindowSheetPresenter.response(to: alert) }
      return false
    }
  }

  func updateBrowserWorkspace(for phase: WorkbenchLaunchPhase) {
    guard phase == .ready else {
      browserWorkbench.stop()
      return
    }
    Task { @MainActor [weak self] in
      guard let self, let coordinator = launchCoordinator else { return }
      if CommandLine.arguments.contains("--browser-link"), !browserWorkbench.running {
        await browserWorkbench.connect(coordinator, remote: false, address: "", restoring: true)
        do {
          let link = try browserWorkbench.localBrowserLink()
          FileHandle.standardOutput.write(Data((link.absoluteString + "\n").utf8))
        } catch {
          // Local browser link unavailable; nothing to emit on stdout.
        }
      } else {
        await browserWorkbench.restoreIfRemembered(coordinator)
      }
    }
  }

  func startMenuBarWorkspaceIfNeeded() {
    if menuOnlyAtLaunch, let coordinator = launchCoordinator {
      Task {
        await coordinator.start()
        if coordinator.phase == .ready, let store = coordinator.store,
          let rss = coordinator.rssStore
        {
          coordinator.activateReadyRuntimeIfNeeded(
            rssStore: rss, startBackupScheduler: { store.workspaceBackupScheduler.start() }
          ) { [weak self] in
            self?.workbenchStore = store
            if SharedInboxAccessPolicy.isEnabled {
              ExternalKnowledgeImportCoordinator.shared.install(store: store)
            }
          }
        }
      }
    }
  }

  func configureWorkbenchServices(_ cacheMonitor: WorkbenchCacheMemoryPressureMonitor) {
    cacheMonitor.bindKnowledgeStore(workbenchStore?.knowledge)
    guard let workbenchStore else { return }
    ArticlePublishReminderCoordinator.shared.install(store: workbenchStore)
  }

  func configureWorkbenchLaunchActions() {
    ArticlePublishReminderCoordinator.shared.configureLaunch { [weak self] in
      self?.openWorkbenchWindow()
    }
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    let handledDocumentExtensions: Set<String> = [
      "rpnotes",
      "pslibrarybackup",
      "psworkspacebackup",
    ]
    var openedSettingsDocument = false
    for url in urls {
      if url.isFileURL {
        let ext = url.pathExtension.lowercased()
        if handledDocumentExtensions.contains(ext) {
          let destination: SettingsDataDestination = ext == "rpnotes" ? .migration : .backup
          SettingsNavigation.request(destination: .data(destination))
          openedSettingsDocument = true
        }
        continue
      }
      guard let request = WorkbenchShortcutRequest(url: url) else { continue }
      WorkbenchShortcutCoordinator.shared.enqueue(request)
      openWorkbenchWindow()
    }
    if openedSettingsDocument {
      openWorkbenchWindow()
      ApplicationSettingsWindowOpener.shared.openSettings()
    }
  }

  @MainActor
  func prepareWorkbenchTermination(sender: NSApplication) async -> Bool {
    if WorkspaceTerminationCoordinator.shared.hasActivePublish {
      let alert = NSAlert()
      alert.messageText = String(localized: "正在提交并推送…")
      alert.alertStyle = .warning
      alert.addButton(withTitle: String(localized: "继续编辑")).keyEquivalent = "\u{1b}"
      _ = await WindowSheetPresenter.response(to: alert)
      finishTerminationRequest(sender, mayExit: false)
      return false
    }
    if !WorkspaceTerminationCoordinator.shared.prepareSecondaryEditorsForTermination() {
      let alert = NSAlert()
      alert.messageText = String(localized: "放弃未保存的更改？")
      alert.alertStyle = .warning
      alert.addButton(withTitle: String(localized: "继续编辑")).keyEquivalent = "\u{1b}"
      alert.addButton(withTitle: String(localized: "放弃更改"))
      if await WindowSheetPresenter.response(to: alert) != .alertSecondButtonReturn {
        finishTerminationRequest(sender, mayExit: false)
        return false
      }
    }
    return true
  }

  @MainActor
  func exportTerminationRecoveryPackage(
    at url: URL,
    omittedRSS: @autoclosure () -> Bool,
    export: (URL) async throws -> URL
  ) async -> Bool {
    do {
      let savedURL = try await export(url)
      let confirmation = NSAlert()
      confirmation.messageText = String(localized: "恢复包已保存并校验")
      confirmation.informativeText =
        String(localized: "原保存位置仍有问题。下次打开软件后，可从工作区备份中导入此恢复包继续编辑。") + "\n" + savedURL.path
      if omittedRSS() {
        confirmation.messageText = String(localized: "草稿恢复包已校验，RSS 未包含")
        confirmation.informativeText +=
          "\n"
          + String(
            localized: "RSS 数据库确实缺失，恢复包未包含 RSS 订阅与阅读数据；草稿和可用附件已保全。此包不是完整工作区备份。")
      }
      confirmation.addButton(withTitle: String(localized: "退出"))
      confirmation.addButton(withTitle: String(localized: "继续编辑"))
      return await WindowSheetPresenter.response(to: confirmation) == .alertFirstButtonReturn
    } catch {
      let failure = SafeTerminationFailurePresentation.recoveryExport(error).makeAlert()
      failure.addButton(withTitle: String(localized: "继续编辑"))
      _ = await WindowSheetPresenter.response(to: failure)
      return false
    }
  }
}
