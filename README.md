# RepoPress Studio

RepoPress Studio helps static site authors write Markdown, manage research,
and publish with Git. Use the native Mac app or host the browser workspace on
a Linux server or Docker-capable NAS.

With NAS hosting, the articles and workspace database live on the NAS. Save
an article in your Mac browser, turn off the Mac, and continue in a paired
phone or tablet browser. [Write from a NAS](docs/quick-start.en.md#write-from-a-nas)

RepoPress also has a separately
maintained iOS app for iPhone and iPad that is available on the App Store. Each
app is designed for its platform and keeps its own UI, data model, entitlements,
and release lifecycle.

## Highlights

- A native three-column SwiftUI workspace with an AppKit-backed Markdown editor,
  live preview, image insertion, local drafts, and revision history.
- Paired phones, tablets and computers can use Writing, Library, RSS Reading,
  Images and Site over HTTPS or trusted LAN HTTP. The Mac menu bar app hosts the workspace,
  saves changes and runs Git.
  [Write from another device](docs/quick-start.en.md#write-from-another-device)
- The standalone Linux workbench runs on Node.js 24 with zero third-party
  dependencies, supporting multi-workspace Writing, Library (including `.rpnotes`
  v1 interchange), RSS Reading, Images, Site health and local Git publishing,
  plus optional BYOK AI—as well as a lightweight single-directory source mode
  and systemd / Docker deployment templates under `Packaging/linux/`.
  The amd64 desktop preview opens a local web app in your default browser.
  Its desktop launcher manages the folder and the local server.
  [Run the workbench on Linux](docs/quick-start.en.md#run-the-writing-workbench-on-linux)
- Repository-aware publishing for Zola, Hugo, Astro, Jekyll, and Hexo, including
  GitHub and GitLab imports and two publish actions: one article with its
  images, or every change. Both review the exact file list first and push with
  local Git. These two actions do not require an API token; your Git remote may
  still require credentials or other authentication.
- Preflight checks, front matter and path validation, publish diffs, SEO and
  social previews, deployment status, release history, and rollback tools.
- A local knowledge library, PDF and web imports, macOS Share Sheet and Shortcuts intake, semantic search, RSS reading,
  image tools, and complete workspace backup and restore. Backups exclude
  service credentials.
- The workspace has five primary entries for Writing, Library, Reading, Images, and Site; Reading is backed by RSS,
  and Site Checks live inside the site workspace.
- Optional bring-your-own-key AI workflows for article-aware chat, editing,
  metadata suggestions, reviews, and release copy.

For a user walkthrough, see the [English quick start](docs/quick-start.en.md).

## Product and privacy boundary

RepoPress Studio is local-first. Files stay on the user's device by default.
Repository operations, deployment checks, AI requests, webpage imports, RSS
refreshes, and update checks contact their respective services. Enabling RSS
background refresh, automatic repository sync, iCloud note sync, or automatic
update checks also allows the corresponding background network activity.

RepoPress does not include service credentials. In the Mac app, repository and deployment keys
are stored in macOS Keychain. AI keys default to Keychain; users can explicitly
choose a restricted local file or session-only storage. Switching sources does
not copy keys automatically, and workspace backups exclude all these credentials.
On a NAS, the administrator configures Git credentials and optional AI keys on the server.
Never add credentials to this repository. The AI settings show the selected credential
storage mode; note sync settings describe the CloudKit scope.
The macOS codebase does not include in-app purchases or a
paid-entitlement system; that statement does not describe the separately
released iOS app.

## Requirements

- macOS 14 or later for the native Mac app
- Node.js 24 for the standalone Linux service, or Docker on a compatible NAS.
  Client devices only need a browser.
- Full Xcode with a toolchain compatible with `Package.swift` for app-bundle workflows
- A Swift 6-compatible toolchain for SwiftPM-only builds and tests
- Python 3 and the macOS development tools for quality scripts
- Git, Hugo, Zola, and Node.js/npm as required by the selected local
  publishing or preview workflow. RepoPress resolves these from the
  system, Homebrew, or `PATH` and does not embed them in the app bundle.

Optional AI uses an API key or a local model connection; see the
[quick start](docs/quick-start.en.md#optional-ai).

The authoritative deployment target, Swift tools version, language modes, and
dependencies are in [Package.swift](Package.swift). CI pins its Xcode environment
in the [installed workflow](.github/workflows). The
[documentation source map](docs/README.md) defines which configuration or
implementation owns each fact and how to resolve conflicting prose.

## Build and test

Build the SwiftPM products and run the test suite:

```bash
swift build
./script/run_swift_tests.sh
```

Package the complete macOS app without launching it, or build and launch it:

```bash
./script/build_and_run.sh --package-only
./script/build_and_run.sh
```

A plain `swift build` does not produce the complete distributable app bundle.

Run the fast development gate:

```bash
./script/check_release_gate.sh --quick
```

Use `./script/check_release_gate.sh --tooling` for tooling regressions and
`--list` / `--check ID` to discover or select individual checks. The
[script contracts and responsibility index](script/README.md) describe the
maintained entrypoints and when a temporary tool must be retired.
See the [module dependency guide](docs/module-dependencies.md) for module ownership,
the executable dependency policy, and cross-module audit reports.

The exported public snapshot uses its own [installed CI workflow](.github/workflows/quality.yml).
Full release profiles belong to the development checkout and require its
maintenance workflows, channel records, and release artifacts; a public source
snapshot is not a complete release environment.

Module build benchmarks, Release performance measurements, and manual trace
capture are documented in the [performance guide](docs/performance-profiling.md).
Developer ID prerequisites, modes, and artifact verification are maintained in
the [direct-release guide](docs/direct-release.md); version changes follow the
[versioning rules](docs/release-versioning.md). Check lists come from
[release_checks.json](script/release_checks.json); use the selected mode with
`--list` to inspect them without executing the checks.

Real UI launch, accessibility, signing, notarization, and online distribution
are separate release evidence; a successful unit-test run does not prove them.

## Project layout

- `Sources/PublishingMarkdownCore/`, `Sources/PublishingGitCore/`,
  `Sources/PublishingAICore/`, and `Sources/PublishingKnowledgeCore/`: focused
  Markdown, repository, AI, and knowledge library boundaries.
- `Sources/PublishingCoreSupport/` and `Sources/PublishingDomainContracts/`:
  shared infrastructure and small cross-domain value contracts.
- `Sources/PublishingWorkbenchCore/`: cross-domain orchestration, stores,
  compatibility adapters, and the temporary umbrella export surface.
- `Sources/PersonalSitePublisherMac/`: the macOS app, SwiftUI views, and narrow
  AppKit adapters.
- `Sources/RepoPressWorkbenchServer/`: the zero-dependency Node.js 24 standalone
  Linux workbench server that reuses the browser workbench frontend.
- `Shared/RepoPressCoreContracts/swift/`: the checked-in RepoPress shared Swift
  package; `source-lock.json` and `verify-source.py` keep its exported snapshot
  reviewable.
- `Tests/` and `UITests/`: unit, integration, UI, and accessibility coverage.
- `Packaging/` and `script/`: versioning, entitlements, quality gates, and
  release tooling.

## Contributing and security

Read [`CONTRIBUTING.md`](CONTRIBUTING.md) before opening a pull request. Public
examples must use synthetic data. Do not attach logs or screenshots that contain
local paths, private repository names, email addresses, credentials, or article
content.

Report security issues through the private process in
[`SECURITY.md`](SECURITY.md), not in a public issue.

## License

RepoPress is open-source software under the Mozilla Public License 2.0 (`MPL-2.0`).
See [`LICENSE`](LICENSE) for the full terms. The RepoPress name, logo, and app
icon are governed by [`TRADEMARKS.md`](TRADEMARKS.md). Third-party dependencies
retain their own licenses; notices for bundled components are in
[`Packaging/ThirdPartyNotices`](Packaging/ThirdPartyNotices).
