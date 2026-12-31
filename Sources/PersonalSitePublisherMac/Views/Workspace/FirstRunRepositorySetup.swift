import Foundation
import PublishingGitCore
import PublishingWorkbenchCore

enum FirstRunRulePreviewPresentation {
  static func markdownPath(profile: SiteProfile, date: Date = Date()) -> String? {
    guard
      RepositoryPublishingRuleValidation.isValid(
        contentRoot: profile.contentRoot,
        markdownPathPattern: profile.markdownPathPattern
      )
    else { return nil }
    let example = ArticleDraft(
      siteProfileID: profile.id, title: "My first post", date: date, slug: "my-first-post")
    return profile.markdownPath(for: example)
  }
}

enum FirstRunSetupPath: String, CaseIterable, Identifiable {
  case connectExistingRepository
  case cloneRemoteRepository
  case localDrafts

  var id: String { rawValue }

  var title: String {
    switch self {
    case .connectExistingRepository:
      return String(localized: "拖入或选择博客文件夹")
    case .cloneRemoteRepository:
      return String(localized: "从 GitHub/GitLab 克隆")
    case .localDrafts:
      return String(localized: "先写一篇本地草稿")
    }
  }

  var detail: String {
    switch self {
    case .connectExistingRepository:
      return String(localized: "选择已有的本地站点仓库，应用会按你选择的绝对路径读取配置并导入文章。")
    case .cloneRemoteRepository:
      return String(localized: "输入 HTTPS 仓库地址，选择保存位置，克隆完成后再确认站点规则。")
    case .localDrafts:
      return String(localized: "先写本地 Markdown 草稿，不要求仓库、站点类型或发布配置。")
    }
  }

  var systemImage: String {
    switch self {
    case .connectExistingRepository:
      return "folder.badge.plus"
    case .cloneRemoteRepository:
      return "square.and.arrow.down"
    case .localDrafts:
      return "square.and.pencil"
    }
  }

  var destination: FirstRunSetupDestination {
    switch self {
    case .connectExistingRepository, .cloneRemoteRepository:
      return .repositoryWizard
    case .localDrafts:
      return .localDrafts
    }
  }
}

enum FirstRunSetupDestination: Equatable {
  case repositoryWizard
  case localDrafts
}

struct FirstRunSetupCompletion {
  let path: FirstRunSetupPath
  let stagedProfile: SiteProfile?
}

enum FirstRunSetupCommitResult: Equatable {
  case completed
  case failed(message: String, requiresSamePathRetry: Bool = false)
}

enum FirstRunRepositoryHandoffPresentation {
  static func profileForPreparation(
    original: SiteProfile, current: SiteProfile, isRetry: Bool
  ) -> SiteProfile? {
    guard original.id == current.id, isRetry || original == current else { return nil }
    return current
  }

  static func state(
    result: LocalContentImportOperationResult,
    drafts: [ArticleDraft],
    profileID: UUID
  ) -> FirstRunRepositoryHandoffState {
    switch result.outcome {
    case .succeeded, .partial:
      let availableDrafts = drafts.filter {
        !$0.isGeneralDraft && $0.belongs(toSiteProfileID: profileID)
      }.sorted {
        if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
        return $0.id.uuidString < $1.id.uuidString
      }
      return .ready(
        insertedCount: result.summary.insertedCount,
        availableCount: availableDrafts.count,
        latestDraftID: availableDrafts.first?.id,
        hasWarnings: result.outcome == .partial
      )
    case .cancelled:
      return .cancelled
    case .failed, .recorded, .observed:
      return .failed
    }
  }
}

@MainActor
enum FirstRunSetupPersistenceCommit {
  static func shouldPresent(in store: WorkbenchStore, completed: inout Bool) -> Bool {
    #if DEBUG || SCREENSHOT_CAPTURE_BUILD
      let isDemo = ScreenshotDemoDataService.isEnabledFromEnvironment
    #else
      let isDemo = false
    #endif
    if !store.activeProfile.localRepositoryRootPath.trimmedForPublishing.isEmpty,
      !store.hasUnsavedChanges, !store.isPersistenceRecoveryWriteProtected
    {
      completed = true
    }
    return WorkbenchFirstRunSetupPolicy.shouldPresent(
      didCompleteSetup: completed, profile: store.activeProfile, isScreenshotDemo: isDemo)
  }

  static func apply(
    _ completion: FirstRunSetupCompletion,
    to store: WorkbenchStore
  ) -> FirstRunSetupCommitResult {
    switch completion.path.destination {
    case .repositoryWizard:
      guard let stagedProfile = completion.stagedProfile else {
        return .failed(
          message: String(localized: "首次设置数据不完整，请返回重新选择仓库。")
        )
      }
      guard store.commitActiveProfileSynchronously(stagedProfile) else {
        return .failed(message: persistenceFailureMessage(from: store))
      }
      return .completed
    case .localDrafts:
      store.prepareLocalDraftWorkspace()
    }

    let didFlush = store.saveCurrentStateSynchronously()
    guard
      didFlush,
      !store.isPersistenceRecoveryWriteProtected,
      !store.hasUnsavedChanges
    else {
      return .failed(
        message: persistenceFailureMessage(from: store),
        requiresSamePathRetry: true
      )
    }
    return .completed
  }

  private static func persistenceFailureMessage(from store: WorkbenchStore) -> String {
    let detail = store.lastSaveError?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if let detail, !detail.isEmpty {
      return String(
        format: String(
          localized: "首次设置未能保存：%@。设置尚未标记为完成，请检查数据文件夹后重试。"
        ),
        detail
      )
    }
    return String(localized: "首次设置未能保存。设置尚未标记为完成，请检查数据文件夹后重试。")
  }
}

enum FirstRunPublishingReadiness {
  static let gitUnavailable = String(
    localized: "系统 Git 不可用。请在终端运行 xcode-select --install，安装完成后重试。")

  static func messages(profile: SiteProfile, isGitRepository: Bool) async -> [String] {
    guard let root = profile.localRepositoryRootURL else { return [] }
    let hasAccess = root.startAccessingSecurityScopedResource()
    defer { if hasAccess { root.stopAccessingSecurityScopedResource() } }

    let git = GitCommandRunner(timeout: 5, maximumOutputBytes: 16_384)
    async let version = git.runInDisposableRepository(
      ["--version"], rootURL: FileManager.default.temporaryDirectory)
    let previewMessages = await Task.detached(priority: .utility) {
      guard let diagnostics = LocalSitePreviewService().plan(profile: profile)?.diagnostics else {
        return [String]()
      }
      return diagnostics.dependencies
        .filter { $0.status.isBlocking }
        .map { $0.suggestedAction ?? $0.detail }
    }.value

    var result: [String] = []
    if (await version).terminationStatus != 0 {
      result.append(gitUnavailable)
    } else if isGitRepository, !Task.isCancelled {
      let remotes = await git.runAsync(["remote"], rootURL: root)
      if remotes.terminationStatus == 0, !remotes.didTimeOut, !remotes.wasOutputTruncated,
        !remotes.standardOutput.split(whereSeparator: \.isNewline).contains("origin")
      {
        result.append(
          String(
            localized: "当前仓库未设置 Git 远端 origin。请在仓库中配置 origin，再到「站点 → 发布设置」核对目标分支。"
          ))
      }
    }
    return result + previewMessages
  }
}

extension FirstRunPublishingRehearsal {
  static func renderSource(markdown: String) -> String {
    let profile = SiteProfile(
      name: "Publishing rehearsal", markdownPathPattern: "content/posts/{slug}.md")
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: title, date: Date(timeIntervalSince1970: 1_760_054_400),
      slug: slug, draft: false, bodyMarkdown: markdown)
    return FrontMatterRenderer().renderDocument(draft: draft, profile: profile)
  }
}

struct FirstRunSetupProfileStaging {
  let original: SiteProfile
  private(set) var profile: SiteProfile

  init(profile: SiteProfile) {
    original = profile
    self.profile = profile
  }

  mutating func selectSiteKind(_ siteKind: SiteKind) {
    // Keep the same defaulting semantics as the Settings change preview, but
    // apply them to this value-only draft until the final confirmation.
    profile.applyPublishingDefaults(for: siteKind)
  }

  mutating func selectRepositoryProvider(_ provider: RepositoryProvider) {
    profile.repositoryProvider = provider
    profile.repositoryBaseURL = provider.defaultBaseURL
  }

  mutating func selectPublishStrategy(_ strategy: RepositoryPublishStrategy) {
    profile.repositoryPublishStrategy = strategy
  }

  mutating func selectRepositoryRoot(_ url: URL) {
    _ = profile.rememberLocalRepositoryRoot(url)
  }

  mutating func applyAutoConfigurationProposal(
    _ proposal: RepositoryAutoConfigurationProposal,
    repositoryURL: URL
  ) {
    profile = proposal.applying(to: profile, repositoryURL: repositoryURL)
    // Only the unbound placeholder created by “先写一篇本地草稿” changes purpose.
    // Existing general drafts keep their independent scope and detached paths.
    if original.purpose == .generalDraftBackup, original.localRepositoryRootURL == nil {
      profile.purpose = .publishing
      if original.name == "本地草稿" {
        profile.name = repositoryURL.lastPathComponent
      }
    }
  }

  mutating func selectFrontMatterStyle(_ style: FrontMatterStyle) {
    profile.frontMatterStyle = style
  }

  mutating func setContentRoot(_ contentRoot: String) {
    profile.contentRoot = contentRoot.trimmedForPublishing
  }

  mutating func setMarkdownPathPattern(_ markdownPathPattern: String) {
    profile.markdownPathPattern = markdownPathPattern.trimmedForPublishing
  }
}

enum FirstRunCloneURLDiagnostics {
  static func convertedHTTPSURL(fromSSHText text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let candidate: String?
    if trimmed.lowercased().hasPrefix("git@"),
      let colonIndex = trimmed.firstIndex(of: ":")
    {
      let host = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 4)..<colonIndex])
        .lowercased()
      let path = String(trimmed[trimmed.index(after: colonIndex)...])
      candidate = "https://\(host)/\(path)"
    } else if trimmed.lowercased().hasPrefix("ssh://"),
      let components = URLComponents(string: trimmed),
      let host = components.host?.lowercased()
    {
      candidate = "https://\(host)\(components.path)"
    } else {
      candidate = nil
    }
    guard let candidate, let source = FirstRunRepositoryCloneSource(text: candidate) else {
      return nil
    }
    return source.url.absoluteString
  }

  static func validationHint(for text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, FirstRunRepositoryCloneSource(text: trimmed) == nil else {
      return nil
    }
    if convertedHTTPSURL(fromSSHText: trimmed) != nil {
      return String(localized: "检测到 SSH 仓库地址；首次向导使用 HTTPS 克隆，可点击右侧按钮一键转换。")
    }
    if trimmed.lowercased().hasPrefix("git@") || trimmed.lowercased().hasPrefix("ssh://") {
      return String(localized: "当前仅支持 GitHub 或 GitLab 的 HTTPS 地址，暂不支持 SSH 地址。")
    }
    return String(localized: "请输入完整的 GitHub 或 GitLab HTTPS 仓库地址（例如 https://github.com/用户名/仓库名）。")
  }
}
