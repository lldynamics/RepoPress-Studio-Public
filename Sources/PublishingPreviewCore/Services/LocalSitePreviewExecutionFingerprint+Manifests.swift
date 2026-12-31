import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

#if canImport(Darwin)
  import Darwin
#endif

extension LocalSitePreviewExecutionFingerprint {
  public static func manifestRelativePaths(for siteKind: SiteKind) -> [String] {
    switch siteKind {
    case .astro, .vitePress, .nextJS, .hexo, .docusaurus:
      return ["package.json"]
    case .jinfang:
      return ["package.json", "engine/dev.mjs", "build.sh"]
    case .quartz:
      return [
        "package.json", "quartz.config.ts", "quartz.layout.ts", "quartz/bootstrap-cli.mjs",
      ]
    case .jekyll:
      return ["Gemfile", "Gemfile.lock"]
    case .mkDocs:
      return ["mkdocs.yml", "mkdocs.yaml"]
    case .zola, .hugo, .foam:
      return []
    }
  }

  public static func requiresSingleLaunchAuthorization(for siteKind: SiteKind) -> Bool {
    switch siteKind {
    case .quartz, .jekyll, .vitePress, .mkDocs, .astro, .nextJS, .docusaurus: true
    default: false
    }
  }

  /// Jinfang's entrypoint imports engine code and launches repository shell helpers.
  /// Include the bounded executable source set so edited imports invalidate trust too.
  static func manifestRelativePaths(rootPath: String, siteKind: SiteKind) throws -> [String] {
    var paths = manifestRelativePaths(for: siteKind)
    let root = URL(fileURLWithPath: rootPath, isDirectory: true)
    switch siteKind {
    case .astro:
      paths.append(contentsOf: [
        ".npmrc", ".yarnrc.yml", "tsconfig.json",
        "astro.config.mjs", "astro.config.js", "astro.config.ts",
        "astro.config.mts", "astro.config.cjs", "astro.config.cts",
      ])
    case .nextJS:
      paths.append(contentsOf: [
        ".npmrc", ".yarnrc.yml", "tsconfig.json",
        "next.config.mjs", "next.config.js", "next.config.ts",
        "next.config.cjs", "next.config.mts", "next.config.cts",
        "velite.config.js", "velite.config.ts", "velite.config.mjs",
        "velite.config.cjs", "velite.config.mts", "velite.config.cts",
        "contentlayer.config.js", "contentlayer.config.ts", "contentlayer.config.mjs",
        "contentlayer.config.cjs", "contentlayer.config.mts", "contentlayer.config.cts",
      ])
    case .vitePress:
      paths.append(contentsOf: [
        ".npmrc", ".yarnrc.yml", "tsconfig.json",
        ".vitepress/config.js", ".vitepress/config.ts",
        ".vitepress/config.mjs", ".vitepress/config.mts",
        ".vitepress/config.cjs", ".vitepress/config.cts",
      ])
      try collectVitePressConfigFiles(under: root, into: &paths)
      let docsRoot = root.appendingPathComponent("docs", isDirectory: true)
      if pathExistsWithoutFollowing(at: docsRoot) {
        let values = try docsRoot.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
          throw CocoaError(.fileReadNoPermission)
        }
        var docsPaths: [String] = []
        try collectVitePressConfigFiles(under: docsRoot, into: &docsPaths)
        paths.append(contentsOf: docsPaths.map { "docs/" + $0 })
      }
    case .docusaurus:
      paths.append(contentsOf: [
        ".npmrc", ".yarnrc.yml", "tsconfig.json",
        "docusaurus.config.js", "docusaurus.config.ts",
        "docusaurus.config.mjs", "docusaurus.config.cjs",
        "docusaurus.config.mts", "docusaurus.config.cts",
      ])
    case .hexo:
      paths.append(contentsOf: [".npmrc", ".yarnrc.yml", "tsconfig.json", "_config.yml"])
      try collectBoundedTree(
        under: root,
        directories: ["scripts"],
        allowedExtensions: ["js", "mjs", "cjs", "ts", "mts", "cts"],
        optionalMissingDirectories: ["scripts"],
        into: &paths
      )
    case .quartz:
      paths.append(contentsOf: [".npmrc", ".yarnrc.yml", "tsconfig.json"])
      try collectBoundedTree(
        under: root,
        directories: ["quartz"],
        allowedExtensions: ["ts", "tsx", "mjs", "js", "cjs", "mts", "cts"],
        optionalMissingDirectories: ["quartz"],
        into: &paths
      )
    case .jinfang:
      paths.append(contentsOf: [".npmrc", ".yarnrc.yml", "tsconfig.json"])
      try collectBoundedTree(
        under: root,
        directories: ["engine", "scripts"],
        allowedExtensions: ["mjs", "js", "cjs", "ts", "mts", "cts", "sh", "py"],
        optionalMissingDirectories: ["scripts"],
        into: &paths
      )
    case .jekyll:
      paths.append(contentsOf: ["_config.yml", ".bundle/config"])
      try collectBoundedTree(
        under: root,
        directories: ["_plugins"],
        allowedExtensions: ["rb"],
        optionalMissingDirectories: ["_plugins"],
        into: &paths
      )
    case .hugo:
      paths.append(contentsOf: [
        "hugo.toml", "hugo.yaml", "hugo.yml", "hugo.json",
        "config.toml", "config.yaml", "config.yml", "config.json",
      ])
      try collectBoundedTree(
        under: root,
        directories: ["config"],
        allowedExtensions: ["toml", "yaml", "yml", "json"],
        optionalMissingDirectories: ["config"],
        into: &paths
      )
    case .mkDocs:
      break
    case .zola, .foam:
      break
    }
    if [.astro, .nextJS, .docusaurus].contains(siteKind) {
      paths += ["package-lock.json", "yarn.lock", "pnpm-lock.yaml", ".pnpmfile.cjs", "bun.lock"]
      for name in ["vite", "postcss", "tailwind"] {
        paths += ["js", "ts", "mjs", "cjs", "mts", "cts"].map { "\(name).config.\($0)" }
      }
    }
    return Array(Set(paths)).sorted()
  }

  private static func collectVitePressConfigFiles(
    under root: URL,
    into paths: inout [String]
  ) throws {
    let vitepressDirectory = root.appendingPathComponent(".vitepress", isDirectory: true)
    guard pathExistsWithoutFollowing(at: vitepressDirectory) else { return }
    let values = try vitepressDirectory.resourceValues(
      forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
    )
    guard values.isDirectory == true, values.isSymbolicLink != true else {
      throw CocoaError(.fileReadNoPermission)
    }
    var inspectedCount = 0
    for entry in try FileManager.default.contentsOfDirectory(
      at: vitepressDirectory,
      includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
      options: []
    ) {
      inspectedCount += 1
      guard inspectedCount <= 512 else { throw CocoaError(.fileReadTooLarge) }
      let name = entry.lastPathComponent
      guard name.hasPrefix("config.") else { continue }
      let entryValues = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard entryValues.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
      if entryValues.isDirectory != true {
        paths.append(".vitepress/\(name)")
      }
    }
  }

  private static func collectBoundedTree(
    under root: URL,
    directories: [String],
    allowedExtensions: Set<String>,
    optionalMissingDirectories: Set<String>,
    into paths: inout [String]
  ) throws {
    var pending = directories
    var visitedCount = 0
    while let relativeDirectory = pending.popLast() {
      let directory = root.appendingPathComponent(relativeDirectory, isDirectory: true)
      if optionalMissingDirectories.contains(relativeDirectory),
        !pathExistsWithoutFollowing(at: directory)
      {
        continue
      }
      let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard values.isDirectory == true, values.isSymbolicLink != true else {
        throw CocoaError(.fileReadNoPermission)
      }
      for entry in try FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: []
      ) {
        if entry.lastPathComponent == ".DS_Store" { continue }
        visitedCount += 1
        guard visitedCount <= 512 else { throw CocoaError(.fileReadTooLarge) }
        let relative = relativeDirectory + "/" + entry.lastPathComponent
        let entryValues = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard entryValues.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
        if entryValues.isDirectory == true {
          pending.append(relative)
        } else if allowedExtensions.contains(entry.pathExtension.lowercased()) {
          paths.append(relative)
        }
      }
    }
  }

  static func pathExistsWithoutFollowing(at url: URL) -> Bool {
    #if canImport(Darwin)
      var metadata = stat()
      return url.path.withCString { Darwin.lstat($0, &metadata) } == 0
    #else
      return (try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])) != nil
    #endif
  }
}
