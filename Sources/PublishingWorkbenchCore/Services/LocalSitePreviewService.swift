import Foundation
import PublishingCoreSupport
import PublishingPreviewCore

public struct LocalSitePreviewService {
  private let executableResolver: (String) -> String?
  private let enforcesTrustedExecutableInPlan: Bool
  private let portAllocator: LocalSitePreviewPortAllocator

  public init(portAllocator: LocalSitePreviewPortAllocator = LocalSitePreviewPortAllocator()) {
    executableResolver = { Self.resolveTrustedExecutable(named: $0) }
    enforcesTrustedExecutableInPlan = true
    self.portAllocator = portAllocator
  }

  init(
    executableResolver: @escaping (String) -> String?,
    enforcesTrustedExecutableInPlan: Bool = false,
    portAllocator: LocalSitePreviewPortAllocator = LocalSitePreviewPortAllocator()
  ) {
    self.executableResolver = executableResolver
    self.enforcesTrustedExecutableInPlan = enforcesTrustedExecutableInPlan
    self.portAllocator = portAllocator
  }

  public func previewURL(for draft: ArticleDraft, profile: SiteProfile) -> URL? {
    guard let plan = plan(profile: profile) else { return nil }
    return previewURL(for: draft, profile: profile, plan: plan)
  }

  public func previewURL(
    for draft: ArticleDraft,
    profile: SiteProfile,
    plan: LocalSitePreviewPlan
  ) -> URL? {
    var previewProfile = profile
    previewProfile.siteKind = plan.siteKind
    return SiteArticleURLResolver().url(
      baseURL: plan.previewURL,
      markdownPath: plan.siteKind == .jinfang
        ? (draft.repositoryPath ?? profile.markdownPath(for: draft))
        : profile.markdownPath(for: draft),
      profile: previewProfile,
      permalink: draft.permalink
    )
  }

  public func plan(profile: SiteProfile) -> LocalSitePreviewPlan? {
    plan(profile: profile, repositoryReport: nil)
  }

  public func plan(
    profile: SiteProfile,
    repositoryReport: RepositoryScanReport?,
    preferredPort: Int? = nil,
    forceDynamicPort: Bool = false,
    includeDrafts: Bool = false
  ) -> LocalSitePreviewPlan? {
    guard let configuredRootURL = profile.localRepositoryRootURL else {
      return nil
    }

    let configuredRootPath = configuredRootURL.standardizedFileURL.resolvingSymlinksInPath().path
    let reportMatchesProfile =
      repositoryReport.map {
        URL(fileURLWithPath: $0.rootPath, isDirectory: true)
          .standardizedFileURL
          .resolvingSymlinksInPath()
          .path == configuredRootPath
      } ?? false
    let rootPath = configuredRootPath
    // Older profiles may still say Zola; the repository entrypoint owns preview execution.
    let detectedSiteKind: SiteKind? =
      JinfangSiteRepository.matches(rootURL: configuredRootURL)
      ? .jinfang : (reportMatchesProfile ? repositoryReport?.detectedKind : nil)
    let siteKind = detectedSiteKind ?? profile.siteKind

    let fileManager = FileManager.default
    var isDirectory: ObjCBool = false
    let rootExists =
      fileManager.fileExists(atPath: rootPath, isDirectory: &isDirectory) && isDirectory.boolValue
    var executableName = ""
    var baseArguments: [String] = []
    var notes: [String] = []
    var packageManager: String?
    var scriptName: String?
    var dependencies: [LocalSitePreviewDependencyDiagnostic] = []
    var issues: [LocalSitePreviewIssue] = []

    switch siteKind {
    case .jinfang:
      executableName = "node"
      baseArguments = ["engine/dev.mjs"] + (includeDrafts ? ["--drafts"] : [])
      notes = [
        CoreL10n.text("使用站点自带预览入口，绑定本机回环地址。"),
        CoreL10n.text("切换预览范围会重新启动服务。"),
        "本地预览会执行仓库脚本，请只启动可信仓库。",
      ]
    case .zola:
      executableName = "zola"
      baseArguments = ["serve", "--drafts"]
      notes = ["Zola 默认端口为 1111。", "如果项目自定义端口，请在终端按实际命令启动。"]
    case .hugo:
      executableName = "hugo"
      baseArguments = ["server", "-D"]
      notes = ["Hugo 默认端口为 1313。", "包含草稿预览参数 -D。"]
    case .astro:
      packageManager = Self.packageManagerName(in: rootPath)
      executableName = packageManager ?? "npm"
      scriptName = "dev"
      baseArguments = ["run", "dev"]
      notes = ["Astro 默认 dev server 端口为 4321。", "需要项目已安装 npm 依赖。", "本地预览会执行仓库脚本，请只启动可信仓库。"]
    case .vitePress:
      packageManager = Self.packageManagerName(in: rootPath)
      executableName = packageManager ?? "npm"
      scriptName = "dev"
      baseArguments = ["run", "dev"]
      notes = ["VitePress 默认 dev server 端口为 5173。", "需要项目已安装 npm 依赖。", "本地预览会执行仓库脚本，请只启动可信仓库。"]
    case .nextJS:
      packageManager = Self.packageManagerName(in: rootPath)
      executableName = packageManager ?? "npm"
      scriptName = "dev"
      baseArguments = ["run", "dev"]
      notes = [
        "Next.js 默认 dev server 端口为 3000。", "兼容 Contentlayer / Velite 内容仓库。",
        "本地预览会执行仓库脚本，请只启动可信仓库。",
      ]
    case .quartz:
      executableName = "node"
      baseArguments = QuartzStaticPreviewRunner.buildArguments
      notes = [
        "Quartz 4 在临时副本中构建静态快照，再由本机回环 HTTP 服务提供预览。",
        "源文件变化后停止快照；再次启动需确认。不会启动 Quartz 自带的 HTTP 或 WebSocket 服务。",
      ]
    case .foam:
      return nil
    case .hexo:
      packageManager = Self.packageManagerName(in: rootPath)
      executableName = packageManager ?? "npm"
      scriptName = "server"
      baseArguments = ["run", "server"]
      notes = [
        "Hexo 常见本地端口为 4000。", "如果没有 server script，可改用 hexo server。", "本地预览会执行仓库脚本，请只启动可信仓库。",
      ]
    case .jekyll:
      executableName = "bundle"
      baseArguments = ["exec", "jekyll", "serve", "--drafts"]
      notes = ["Jekyll 常见本地端口为 4000。", "需要 Ruby bundle 环境可用。", "本地预览会执行仓库脚本，请只启动可信仓库。"]
    case .docusaurus:
      packageManager = Self.packageManagerName(in: rootPath)
      executableName = packageManager ?? "npm"
      scriptName = "start"
      baseArguments = ["run", "start"]
      notes = ["Docusaurus 默认 dev server 端口为 3000。", "需要项目已安装 npm 依赖。", "本地预览会执行仓库脚本，请只启动可信仓库。"]
    case .mkDocs:
      executableName = "mkdocs"
      baseArguments = ["serve"]
      notes = ["MkDocs 默认 dev server 端口为 8000。", "本地预览会绑定到本机回环地址。"]
    }

    if !rootExists {
      issues.append(
        LocalSitePreviewIssue(
          id: "root",
          title: "仓库目录不可用",
          message: "找不到本地仓库目录：\(rootPath)",
          severity: .error
        )
      )
    }

    let resolvedExecutablePath = executableResolver(executableName).flatMap { path in
      (!enforcesTrustedExecutableInPlan && siteKind != .quartz && siteKind != .jinfang)
        || LocalSitePreviewProcessService.isTrustedExecutable(atPath: path)
        ? path : nil
    }
    let executablePath = URL(
      fileURLWithPath: resolvedExecutablePath
        ?? Self.trustedExecutableCandidates(named: executableName).first
        ?? executableName
    ).standardizedFileURL.path
    if let resolvedPath = resolvedExecutablePath {
      dependencies.append(
        LocalSitePreviewDependencyDiagnostic(
          id: "executable",
          name: executableName,
          requirement: "启动命令",
          status: .available,
          resolvedPath: resolvedPath,
          detail: "已找到可执行文件。"
        )
      )
    } else {
      dependencies.append(
        LocalSitePreviewDependencyDiagnostic(
          id: "executable",
          name: executableName,
          requirement: "启动命令",
          status: .missing,
          detail: "在受信任的本地工具目录中没有找到 \(executableName)。",
          suggestedAction: "安装 \(executableName)，或把它加入受信任的工具目录。"
        )
      )
    }

    if siteKind == .jinfang && !JinfangSiteRepository.matches(rootURL: configuredRootURL) {
      issues.append(
        LocalSitePreviewIssue(
          id: "jinfang-entrypoint", title: CoreL10n.text("未发现 Jinfang 预览入口"),
          message: CoreL10n.text("仓库需要有效的 package.json、engine/dev.mjs 和 build.sh。"),
          severity: .error
        ))
    }

    if siteKind == .quartz {
      let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
      if !fileManager.fileExists(
        atPath: rootURL.appendingPathComponent("quartz/bootstrap-cli.mjs").path
      ) {
        issues.append(
          LocalSitePreviewIssue(
            id: "quartz-cli",
            title: "未发现 Quartz 4 命令入口",
            message: "仓库缺少 quartz/bootstrap-cli.mjs。",
            severity: .error
          )
        )
      }
      if !fileManager.fileExists(atPath: rootURL.appendingPathComponent("node_modules").path) {
        dependencies.append(
          LocalSitePreviewDependencyDiagnostic(
            id: "quartz-node-modules",
            name: "node_modules",
            requirement: "Quartz 4 已安装依赖",
            status: .missing,
            detail: "仓库缺少已安装的 Node 依赖。"
          )
        )
      }
    }

    let manifestSnapshot: LocalSitePreviewExecutionFingerprint.ManifestSnapshot?
    do {
      manifestSnapshot = try LocalSitePreviewExecutionFingerprint.captureManifest(
        rootPath: rootPath,
        siteKind: siteKind
      )
    } catch {
      manifestSnapshot = nil
      if siteKind == .jekyll {
        issues.append(
          LocalSitePreviewIssue(
            id: "jekyll-manifest",
            title: CoreL10n.text("无法安全读取 Jekyll 配置"),
            message: CoreL10n.format(
              "Gemfile 或 Gemfile.lock 无法在不跟随符号链接的情况下有界读取：%@",
              error.localizedDescription
            ),
            severity: .error
          )
        )
      } else if siteKind == .quartz || siteKind == .jinfang {
        issues.append(
          LocalSitePreviewIssue(
            id: "execution-manifest",
            title: CoreL10n.text("无法安全读取预览配置"),
            message: CoreL10n.format(
              "站点配置无法在不跟随符号链接的情况下有界读取：%@",
              error.localizedDescription
            ),
            severity: .error
          )
        )
      }
    }

    if let scriptName {
      if let data = try? BoundedFileReader.data(
        relativePath: "package.json",
        under: URL(fileURLWithPath: rootPath, isDirectory: true),
        maximumByteCount: Self.maximumPackageJSONByteCount
      ),
        let object = try? JSONSerialization.jsonObject(with: data),
        let package = object as? [String: Any]
      {
        let scripts = (package["scripts"] as? [String: Any]) ?? [:]
        if scripts[scriptName] != nil {
          dependencies.append(
            LocalSitePreviewDependencyDiagnostic(
              id: "script",
              name: scriptName,
              requirement: "\(packageManager ?? "npm") run \(scriptName)",
              status: .available,
              detail: "已找到站点启动脚本。"
            )
          )
        } else {
          dependencies.append(
            LocalSitePreviewDependencyDiagnostic(
              id: "script",
              name: scriptName,
              requirement: "\(packageManager ?? "npm") run \(scriptName)",
              status: .invalid,
              detail: "package.json 中没有 \(scriptName) 脚本。",
              suggestedAction: "在 package.json 增加站点开发脚本，或选择正确的站点类型。"
            )
          )
        }
      } else {
        dependencies.append(
          LocalSitePreviewDependencyDiagnostic(
            id: "package-json",
            name: "package.json",
            requirement: "Node 项目配置",
            status: .invalid,
            detail: "没有找到可读取的 package.json，无法确认 \(scriptName) 脚本。",
            suggestedAction: "确认仓库根目录包含有效的 package.json。"
          )
        )
      }

      let nodeModulesURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        .appendingPathComponent("node_modules", isDirectory: true)
      if !fileManager.fileExists(atPath: nodeModulesURL.path) {
        dependencies.append(
          LocalSitePreviewDependencyDiagnostic(
            id: "node-modules",
            name: "node_modules",
            requirement: "已安装的 Node 依赖",
            status: .warning,
            detail: "没有发现 node_modules；启动时可能需要先执行依赖安装。",
            suggestedAction: "在仓库目录执行对应包管理器的 install。"
          )
        )
      }
    }

    switch siteKind {
    case .zola:
      if !fileManager.fileExists(
        atPath: URL(fileURLWithPath: rootPath).appendingPathComponent("config.toml").path)
      {
        issues.append(
          LocalSitePreviewIssue(
            id: "zola-config",
            title: "未发现 Zola 配置",
            message: "仓库根目录没有 config.toml；如果使用自定义配置，请确认启动目录。",
            severity: .warning
          )
        )
      }
    case .hugo:
      let hasHugoConfig = ["hugo.toml", "hugo.yaml", "hugo.yml", "hugo.json"].contains {
        fileManager.fileExists(
          atPath: URL(fileURLWithPath: rootPath).appendingPathComponent($0).path)
      }
      if !hasHugoConfig {
        issues.append(
          LocalSitePreviewIssue(
            id: "hugo-config",
            title: "未发现 Hugo 配置",
            message: "仓库根目录没有常见 Hugo 配置文件。",
            severity: .warning
          )
        )
      }
    case .astro, .hexo, .foam, .jinfang:
      break
    case .nextJS:
      let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
      let hasConfig = [
        "contentlayer.config.ts",
        "contentlayer.config.js",
        "contentlayer.config.mjs",
        "contentlayer.config.cjs",
        "velite.config.ts",
        "velite.config.mts",
        "velite.config.js",
        "velite.config.mjs",
        "velite.config.cjs",
        "next.config.ts",
        "next.config.mjs",
        "next.config.js",
      ].contains { fileManager.fileExists(atPath: rootURL.appendingPathComponent($0).path) }
      if !hasConfig {
        issues.append(
          LocalSitePreviewIssue(
            id: "nextjs-config",
            title: "未发现 Next.js 内容配置",
            message: "仓库中没有常见的 Next.js、Contentlayer 或 Velite 配置文件。",
            severity: .warning
          )
        )
      }
    case .quartz:
      if !fileManager.fileExists(
        atPath: URL(fileURLWithPath: rootPath).appendingPathComponent("quartz.config.ts").path
      ) {
        issues.append(
          LocalSitePreviewIssue(
            id: "quartz-config",
            title: "未发现 Quartz 配置",
            message: "仓库根目录没有 quartz.config.ts。",
            severity: .error
          )
        )
      }
    case .vitePress:
      let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
      let hasConfig = [
        "docs/.vitepress/config.mts",
        "docs/.vitepress/config.ts",
        ".vitepress/config.mts",
        ".vitepress/config.ts",
      ].contains { fileManager.fileExists(atPath: rootURL.appendingPathComponent($0).path) }
      if !hasConfig {
        issues.append(
          LocalSitePreviewIssue(
            id: "vitepress-config",
            title: "未发现 VitePress 配置",
            message: "仓库中没有常见的 .vitepress/config 配置文件。",
            severity: .warning
          )
        )
      }
    case .jekyll:
      if !fileManager.fileExists(
        atPath: URL(fileURLWithPath: rootPath).appendingPathComponent("Gemfile").path)
      {
        issues.append(
          LocalSitePreviewIssue(
            id: "gemfile",
            title: "未发现 Gemfile",
            message: "没有找到 Gemfile；bundle exec 可能无法解析站点依赖。",
            severity: .warning
          )
        )
      }
    case .docusaurus:
      let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
      let hasConfig = [
        "docusaurus.config.js", "docusaurus.config.ts", "docusaurus.config.mjs",
        "docusaurus.config.cjs",
      ].contains { fileManager.fileExists(atPath: rootURL.appendingPathComponent($0).path) }
      if !hasConfig {
        issues.append(
          LocalSitePreviewIssue(
            id: "docusaurus-config",
            title: "未发现 Docusaurus 配置",
            message: "仓库根目录没有常见的 docusaurus.config 配置文件。",
            severity: .warning
          )
        )
      }
    case .mkDocs:
      let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
      let hasConfig = ["mkdocs.yml", "mkdocs.yaml"].contains {
        fileManager.fileExists(atPath: rootURL.appendingPathComponent($0).path)
      }
      if !hasConfig {
        issues.append(
          LocalSitePreviewIssue(
            id: "mkdocs-config",
            title: "未发现 MkDocs 配置",
            message: "仓库根目录没有 mkdocs.yml 或 mkdocs.yaml。",
            severity: .warning
          )
        )
      }
    }

    if let detectedSiteKind, detectedSiteKind != profile.siteKind {
      issues.append(
        LocalSitePreviewIssue(
          id: "detected-site-kind",
          title: "已按扫描结果选择站点类型",
          message: "配置为 \(profile.siteKind.displayName)，仓库扫描为 \(detectedSiteKind.displayName)。",
          severity: .warning
        )
      )
    }

    let defaultPort = Self.defaultPort(for: siteKind)
    let allocation = portAllocator.allocate(
      preferredPort: preferredPort ?? defaultPort,
      forceDynamicPort: forceDynamicPort
    )
    let selectedPort = allocation?.port ?? preferredPort ?? defaultPort
    let usesDynamicPort =
      allocation != nil
      && (allocation?.usesDynamicPort == true || selectedPort != defaultPort)
    if allocation == nil {
      issues.append(
        LocalSitePreviewIssue(
          id: "port",
          title: "没有可用预览端口",
          message: "默认端口 \(defaultPort) 已被占用，且没有分配到新的本地端口。",
          severity: .error
        )
      )
    } else if usesDynamicPort {
      notes.append("默认端口 \(defaultPort) 已被占用，本次预览自动改用端口 \(selectedPort)。")
    }

    let arguments = arguments(
      baseArguments: baseArguments,
      siteKind: siteKind,
      packageManager: packageManager,
      port: selectedPort,
      includesPortArgument: usesDynamicPort
    )
    guard let previewURL = URL(string: "http://127.0.0.1:\(selectedPort)") else { return nil }
    let command =
      siteKind == .quartz
      ? "cd \(posixShellQuote(rootPath)) && node quartz/bootstrap-cli.mjs build --output <temporary> && <native-loopback-static-preview> \(selectedPort)"
      : copyableCommand(
        rootPath: rootPath,
        executableName: executableName,
        arguments: arguments,
        environment: siteKind == .jinfang
          ? ["HOST=127.0.0.1", "PORT=\(selectedPort)", "INCLUDE_DRAFTS=0"] : []
      )
    let diagnostics = LocalSitePreviewDiagnostics(
      siteKind: siteKind,
      rootPath: rootPath,
      detectedSiteKind: detectedSiteKind,
      packageManager: packageManager,
      scriptName: scriptName,
      dependencies: dependencies,
      issues: issues
    )
    let executionIdentity: LocalSitePreviewExecutionIdentity?
    do {
      executionIdentity = try LocalSitePreviewExecutionFingerprint.makeIdentity(
        profileID: profile.id,
        rootPath: rootPath,
        siteKind: siteKind,
        executablePath: executablePath,
        arguments: arguments,
        command: command,
        manifestSnapshot: manifestSnapshot
      )
    } catch {
      executionIdentity = nil
    }

    return LocalSitePreviewPlan(
      siteKind: siteKind,
      rootPath: rootPath,
      executablePath: executablePath,
      arguments: arguments,
      command: command,
      previewURL: previewURL,
      notes: notes,
      usesDynamicPort: usesDynamicPort,
      diagnostics: diagnostics,
      executionIdentity: executionIdentity
    )
  }

  private static let maximumPackageJSONByteCount = 1 * 1_024 * 1_024

  private static func packageManagerName(in rootPath: String) -> String {
    let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
    if FileManager.default.fileExists(atPath: rootURL.appendingPathComponent("pnpm-lock.yaml").path)
    {
      return "pnpm"
    }
    if FileManager.default.fileExists(atPath: rootURL.appendingPathComponent("yarn.lock").path) {
      return "yarn"
    }
    return "npm"
  }

  private func copyableCommand(
    rootPath: String, executableName: String, arguments: [String], environment: [String] = []
  )
    -> String
  {
    let invocation =
      (environment.isEmpty ? [] : ["env"]) + environment + [executableName] + arguments
    let command = invocation.map(posixShellQuote).joined(separator: " ")
    return "cd \(posixShellQuote(rootPath)) && \(command)"
  }
}
