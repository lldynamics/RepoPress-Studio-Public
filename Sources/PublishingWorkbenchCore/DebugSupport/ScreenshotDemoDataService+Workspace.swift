#if DEBUG || SCREENSHOT_CAPTURE_BUILD
  import Foundation
  import PublishingCoreSupport
  import PublishingDomainContracts
  import PublishingKnowledgeCore
  import RepoPressCore

  extension ScreenshotDemoDataService {
    public static var defaultPersistenceURL: URL {
      let configuredRoot =
        (ProcessInfo.processInfo.environment[performancePersistenceRootEnvironmentKey]
        ?? ProcessInfo.processInfo.environment[persistenceRootEnvironmentKey])
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .flatMap { path in
          path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
        }
      return
        (configuredRoot
        ?? FileManager.default.temporaryDirectory
        .appendingPathComponent("PersonalSitePublisherMac", isDirectory: true))
        .appendingPathComponent(persistenceFilename)
    }

    /// Keep the demo library under each run's configured persistence root.
    public static var defaultKnowledgeLibraryRootURL: URL {
      defaultPersistenceURL.deletingLastPathComponent()
        .appendingPathComponent("screenshot-demo-knowledge-library-review-v2", isDirectory: true)
    }

    public static var defaultRepositoryRootURL: URL {
      FileManager.default.temporaryDirectory
        .appendingPathComponent("PersonalSitePublisherMac", isDirectory: true)
        .appendingPathComponent("screenshot-demo-repository", isDirectory: true)
    }

    public static func prepareKnowledgeLibraryServiceIfEnabled() -> KnowledgeLibraryService {
      guard isEnabledFromEnvironment,
        requestedSurfaceFromEnvironment == .knowledgeLibrary
      else {
        return KnowledgeLibraryService()
      }
      let rootURL = configuredKnowledgeLibraryRootURL
      try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
      return KnowledgeLibraryService(rootURL: rootURL)
    }

    package static var configuredKnowledgeLibraryRootURL: URL {
      let path = ProcessInfo.processInfo.environment[knowledgeRootEnvironmentKey]?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard let path, !path.isEmpty else { return defaultKnowledgeLibraryRootURL }
      return URL(fileURLWithPath: path, isDirectory: true)
    }

    public static func preparePersistenceIfEnabled() -> WorkbenchPersistence {
      guard isEnabledFromEnvironment else { return WorkbenchPersistence() }
      let persistence = WorkbenchPersistence(fileURL: defaultPersistenceURL)
      let isUITest = ProcessInfo.processInfo.environment[uiTestEnvironmentKey] == "1"
      try? preparePersistence(
        persistence, resetsDraftRecovery: isUITest, discardsUnreadableFixture: isUITest)
      return persistence
    }

    package static func preparePersistence(
      _ persistence: WorkbenchPersistence,
      resetsDraftRecovery: Bool,
      discardsUnreadableFixture: Bool = false,
      editorialAssets: [URL] = []
    ) throws {
      try loadFixture(persistence, discardingUnreadable: discardsUnreadableFixture)
      let demo = ScreenshotDemoDataService()
      if !resetsDraftRecovery, !isMarkdownScrollPerformanceFixtureEnabledFromEnvironment,
        !isMarkdownRichScrollPerformanceFixtureEnabledFromEnvironment,
        let editorial = try EditorialDemo(
          assets: editorialAssets, root: persistence.fileURL.deletingLastPathComponent())
      {
        _ = try persistence.save(demo.makeSnapshot(now: Date(), editorial: editorial))
      } else {
        _ = try persistence.save(demo.makeSnapshot())
      }
      let ledgerPersistence = WorkbenchOperationLedgerPersistence(
        fileURL: persistence.operationLedgerURL
      )
      for ledgerURL in [ledgerPersistence.fileURL, ledgerPersistence.lastKnownGoodURL]
      where FileManager.default.fileExists(atPath: ledgerURL.path) {
        try FileManager.default.removeItem(at: ledgerURL)
      }
      try ledgerPersistence.save(WorkbenchOperationLedgerDocument())
      if resetsDraftRecovery {
        try DraftRecoveryJournal(fileURL: persistence.draftRecoveryJournalURL).save([])
      }
    }

    @MainActor
    public static func prepareRSSReaderFixtureIfEnabled(in store: RSSReaderStore) {
      guard isEnabledFromEnvironment,
        ProcessInfo.processInfo.environment[uiTestEnvironmentKey] == "1",
        let feedURL = URL(string: "https://demo.example.com/feed.xml")
      else { return }

      store.loadPreviewFeed(
        url: feedURL,
        title: "RepoPress 演示订阅",
        siteURL: URL(string: "https://demo.example.com"),
        updatedAt: Date(timeIntervalSince1970: 1_900_000_000),
        articles: [
          RSSParsedArticle(
            id: "repopress-ui-test-rss-article",
            title: "RepoPress Studio 发布工作流",
            link: URL(string: "https://demo.example.com/posts/repopress-studio"),
            author: "Demo Author",
            publishedAt: Date(timeIntervalSince1970: 1_899_913_600),
            summaryHTML: "<p>从写作、检查到发布的本地优先流程。</p>",
            contentHTML: "<h1>RepoPress Studio</h1><p>这是离线 UI 测试专用文章。</p>"
          )
        ]
      )
    }

    @MainActor
    public static func applyRequestedSurfaceIfEnabled(to store: WorkbenchStore) {
      guard isEnabledFromEnvironment, let surface = requestedSurfaceFromEnvironment else {
        return
      }
      surface.apply(to: store)
      let isUITest = ProcessInfo.processInfo.environment[uiTestEnvironmentKey] == "1"
      if isUITest || surface == .syncAPIPublish {
        prepareRepositoryFixture(in: store, isUITest: isUITest)
        if surface == .syncAPIPublish {
          seedSyncAPIPublishPreview(in: store)
        }
        // The publish-drawer UI test must always expose its intended "Open
        // Publish" action. A concurrent scan temporarily replaces that action
        // with "Cancel Scan", making the fixture depend on runner speed.
        if !(isUITest && surface == .syncAPIPublish) {
          Task { @MainActor in
            await store.repository.scanAsync()
            if surface == .syncAPIPublish {
              seedSyncAPIPublishPreview(in: store)
            }
          }
        }
      }
      if surface == .knowledgeLibrary {
        Task { @MainActor in
          await seedKnowledgeLibraryIfEnabled(in: store.knowledge)
        }
      }
    }

    @MainActor
    private static func seedSyncAPIPublishPreview(in store: WorkbenchStore) {
      guard let draft = store.selectedDraft else { return }

      let profile = store.profile(for: draft)
      store.setRepositoryReport(
        RepositoryScanReport(
          rootPath: profile.localRepositoryRootPath,
          detectedKind: profile.siteKind,
          expectedKind: profile.siteKind,
          hasGitDirectory: true,
          contentRootExists: true,
          assetRootExists: true,
          markdownFileCount: 1,
          imageFileCount: 1,
          changedFiles: [],
          remoteChangedFiles: [],
          preflightIssues: [],
          scannedAt: Date(timeIntervalSince1970: 1_900_000_000)
        )
      )
      let accessCheck = RemoteRepositoryAccessCheck(
        provider: profile.repositoryProvider,
        repositoryName: profile.repositoryDisplayName,
        defaultBranch: profile.branch,
        canRead: true,
        canWrite: true,
        permissionSummary: "截图演示：已确认仓库内容写入权限。",
        tokenScopeSummary: "Repository contents: write",
        message: "截图演示：Token 权限检查已通过。"
      )
      let conflictPath = profile.markdownPath(for: draft)
      let conflictWarning = PreflightIssue(
        severity: .warning,
        title: "远端同路径变更",
        message: "截图演示：上游也更新了当前文章；可先查看差异，或改用 PR/MR 审阅流程。",
        field: "repository",
        code: .remoteSamePathChanges
      )
      store.setRepositoryTokenAvailability(
        KeychainTokenAvailability(
          hasToken: true, updatedAt: Date(timeIntervalSince1970: 1_900_000_000))
      )
      store.setRemoteRepositoryAccessCheck(accessCheck)
      store.refreshPublishPreview(for: draft)
      let cachedSnapshot = store.cachedPublishPreview(for: draft.id)
      let demoReadiness = LocalPublishReadiness(
        writeReadiness: .ready,
        commitReadiness: .ready,
        changedFileCount: 1,
        fileCount: 1,
        writeBlockingIssues: [],
        commitBlockingIssues: [],
        warningIssues: [conflictWarning]
      )

      let paths = [conflictPath] + draft.attachments.map(\.repositoryPath)
      var preview =
        cachedSnapshot?.remotePublishPreview
        ?? RemoteRepositoryPublishPreview(
          provider: profile.repositoryProvider,
          repositoryName: profile.repositoryDisplayName,
          mode: .reviewRequest,
          branchName: "publish/\(draft.slug)",
          targetBranch: profile.branch,
          changedPaths: paths,
          hasToken: true,
          blockingIssues: [],
          warningIssues: []
        )
      preview.mode = .reviewRequest
      preview.branchName = "publish/\(draft.slug)"
      preview.changedPaths = paths
      preview.remoteConflictPaths = [conflictPath]
      preview.remoteRiskState = .conflict
      preview.hasToken = true
      preview.accessCheck = accessCheck
      preview.blockingIssues = []
      preview.warningIssues = [conflictWarning]
      if let cachedSnapshot {
        _ = store.publishingStore.installDraftPublishPreviewSnapshot(
          DraftPublishPreviewSnapshot(
            context: cachedSnapshot.context,
            publishPackage: cachedSnapshot.publishPackage,
            localPublishPreview: cachedSnapshot.localPublishPreview,
            localPublishReadiness: demoReadiness,
            remotePublishPreview: preview,
            remoteReviewDraft: cachedSnapshot.remoteReviewDraft
          )
        )
      }
      store.selectSection(.sync)
    }

    @MainActor
    public static func seedKnowledgeLibraryIfEnabled(in knowledge: KnowledgeStore) async {
      guard isEnabledFromEnvironment,
        requestedSurfaceFromEnvironment == .knowledgeLibrary,
        knowledge.documents.isEmpty,
        let sourceURL = URL(string: "https://example.com/accessibility/knowledge-library")
      else {
        return
      }
      let content = """
        # 资料库辅助功能演示

        这是一份只保存在隔离测试资料库中的合成内容，不包含真实文章、账号或本机路径。

        ## 可访问性检查

        标题、阅读区、检查器开关、资料操作与导入按钮都应拥有唯一标识。
        """
      let candidate = KnowledgeImportCandidate(
        kind: .webpage,
        title: "资料库辅助功能演示",
        authors: ["Demo Author"],
        language: "zh-Hans",
        summary: "用于验证资料详情标题、阅读区和操作控件的辅助功能标识。",
        tags: ["辅助功能", "资料库"],
        sourceURL: sourceURL,
        sourceName: "example.com",
        allowsRemoteAIUse: false,
        originalFilenameExtension: "txt",
        originalData: Data(content.utf8),
        capturedText: content,
        originalContentHash: KnowledgeChunkingService.contentHash(for: content),
        normalizedText: content,
        normalizedContentHash: KnowledgeChunkingService.contentHash(for: content),
        sections: [
          KnowledgeExtractedSection(
            headingPath: "资料库辅助功能演示",
            locator: sourceURL.absoluteString,
            text: content
          )
        ]
      )
      let statusURL = ProcessInfo.processInfo.environment[knowledgeRootEnvironmentKey].map {
        URL(fileURLWithPath: $0, isDirectory: true)
          .appendingPathComponent("fixture-seed-status.txt")
      }
      func recordStatus(_ value: String) {
        guard let statusURL else { return }
        try? Data(value.utf8).write(to: statusURL, options: .atomic)
      }
      recordStatus("started")
      do {
        _ = try await knowledge.commit(
          KnowledgeImportPreview(sourceName: sourceURL.absoluteString, candidates: [candidate])
        )
        recordStatus("completed: \(knowledge.documents.count) documents")
      } catch {
        recordStatus("failed: \(error.localizedDescription)")
      }
    }
  }
#endif
