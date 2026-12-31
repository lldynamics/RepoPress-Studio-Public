# `script/` 维护契约

文档、配置、实现与运行证据的优先级统一见[文档来源与维护规则](../docs/README.md)。本页维护脚本职责，不另行定义质量阈值或 CI 调度；表中的调用场景是定位提示，精确选择以清单和 `--list` 为准。

本目录只编排外部工具、构建过程和可审计证据；产品逻辑放在 `Sources/`，产品行为测试放在 `Tests/`。维护者通常只需要记住固定入口：构建启动用 `script/build_and_run.sh`，质量统一用 `script/check_release_gate.sh`，直接分发用 `script/package_direct_release.sh`。其他脚本按需调用，不能把脚本目录当作新的产品层。

Quartz 4 静态预览原内嵌 Python 3 运行器已退役，替换为 `Sources/PublishingWorkbenchCore/Services/QuartzStaticPreviewRunner.swift`、`QuartzStaticPreviewStaging.swift` 与 `QuartzLoopbackStaticHTTPServer.swift` 中的原生 Swift 运行器（`posix_spawn` 独立进程组构建 + `Network.framework` `NWListener` 只绑定 `127.0.0.1` 的只读静态文件服务器），不是本目录的新入口。应用只依赖受信任的 Node.js 执行仓库内的 `quartz/bootstrap-cli.mjs build`，不再依赖外部 Python 3，且继续把完整运行内容纳入预览授权指纹；Quartz 自带 `--serve` 的 HTTP 与 WebSocket 端口无法一起限制在回环地址，因此预览仍不调用 `--serve`。输入是每次启动都已确认的仓库根目录、受信任的 Node 路径和分配的本机端口；会话在时间、文件数、大小和磁盘余量上限内复制仓库到临时目录、阻断逃逸符号链接、执行一次有超时和日志上限的 Quartz 构建，再只在 `127.0.0.1` 提供生成的静态文件。构建及其子进程位于独立进程组；停止、超时或会话释放时会结束构建进程组并清理副本。构建或校验失败时停止会话并留下有界诊断。浏览器页面就绪和后台回环探测使用 `LocalSitePreviewStartupBudget` 的同一启动预算；Quartz 预算覆盖仓库副本、静态构建及短暂余量，普通开发服务器保持原有短等待。调用者是 `LocalSitePreviewService`；`QuartzStaticPreviewRunnerTests` 与 `LocalSitePreviewServiceTests` 验证构建、回环访问和清理。若 Quartz 为 HTTP 与热更新端口都提供可靠的回环绑定，可评估退役静态快照模式及其专用授权规则。

长期检查的可执行契约以 `release_checks.json` 为准：`source` 声明输入，`evidence` 声明证据，`command` 声明命令，`groups` / `profiles` 声明调用场景。检查失败返回非零；运行器保存逐项结果、超时和失败日志。`--list` 可与选择参数组合预览，不执行检查。构建和专题工具的写入位置、选项及外部前提以各工具的 usage 为准；`--tooling` 使用隔离 fixture 验证脚本行为，不构成真实发布证明。

## 日常与发行

`build_and_run.sh --package-nas` 使用当前工作台服务、浏览器资源、许可证和 NAS 部署模板生成带内容摘要的 ZIP。该模式独立于 Xcode，路径打印至标准输出，安装与恢复见 [NAS 指南](../Packaging/linux/nas/README.md)。

`build_and_run.sh --package-linux /path/to/node-v24.22.3-linux-x64.tar.xz` 使用 [Node.js 官方 Linux x64 归档](https://nodejs.org/dist/v24.22.3/node-v24.22.3-linux-x64.tar.xz)，校验固定摘要后取出运行时和许可文本，生成 amd64 桌面预览版 `.deb`。构建不联网，不执行归档内的二进制。安装后从应用菜单打开 RepoPress Studio，使用说明见[快速入门](../docs/quick-start.en.md#run-the-writing-workbench-on-linux)。

两种模式共用 `package_linux_workbench.py`。原有内嵌 ZIP 逻辑仅处理 NAS，独立模块让两种格式共用资源清单和输出校验，在 macOS 与 Linux 上均可打包。只通过 `build_and_run.sh` 传入已核对的源码根目录、输出目录、版本、构建号和可选运行时归档。脚本打印产物路径，输入缺失、资源路径为符号链接、摘要不符或同名产物冲突时返回非零。两种工作台打包模式都退役时一并移除该模块。

桌面包的 `.desktop` 入口以 `Terminal=false` 运行产品模块 `Sources/RepoPressWorkbenchServer/desktop/supervisor.py`。无参数时直接打开本地 Web 应用，快捷操作 `--control-panel` 只显示启动器。其他参数会被拒绝，入口不接收工作区或配对链接。GTK 通过桌面会话总线把重复启动请求交给已有实例。GTK 自行等待 Node，在同一进程内等待任意子进程会与 GTK 的子进程管理冲突。因此入口在独立进程中先启用 Linux 子进程收养功能，再启动同目录的 `launcher.py`，等控制窗口和收养的后代全部退出后返回窗口的退出状态。收养或启动失败时显示错误并返回非零。若以后改由桌面会话可靠托管整棵进程树，需同时替换包内入口和相应测试。

用 `./script/check_release_gate.sh --check browser-workbench` 验证配对、停机、重启和 NAS 安装包。Linux 图形桌面另运行 `/usr/bin/python3 -I -B Tests/RepoPressWorkbenchServerTests/test_desktop_window.py`，验证图标入口、浏览器选择、晚于窗口退出的子进程回收和取消关停后的开关状态。用 `dpkg-deb --info` 和 `dpkg-deb --extract` 检查包，再用 `desktop-file-validate` 检查桌面入口。实际安装后双击图标，用临时文章目录测试开关，核对服务端口、控制窗口和浏览器先后退出时的进程状态。

安装包还包含产品侧的 `document_text.py`。资料库在导入或对比 DOCX、EPUB 时，通过标准输入把文件字节交给它，从标准输出取出 UTF-8 正文。Node 标准库缺少现成的 ZIP 与 XML 文档读取器，因此复用 Python 标准库。解析失败时子进程返回非零状态，资料库保留现有版本。浏览器工作台门禁覆盖导入、来源更新和安装包内调用。如果工作台替换了文档读取器，应同时移除该文件与打包入口中的引用。

日常先用 `./script/check_release_gate.sh --quick`：只运行快速质量检查，不构建或运行完整 Swift 测试矩阵，也不跑脚本自测、覆盖率和性能基准。行为变更再按影响定向运行相关用例（现有 `swift test --filter ...`），无需每次执行整套发行流程。`--quick --list` 可先查看实际清单。`build_and_run.sh` 保留 SwiftPM 默认沙箱；平台拒绝构建时应使用正式审批机制，不通过关闭沙箱重试。

发行使用 `./script/check_release_gate.sh --profile direct`，执行清单中归属该发行配置的所有工具自测，保留完整行为、覆盖率、构建、性能、签名与运行时门槛。需要多个渠道时查询 `--help`；定向通过不等于发行通过。

同一次选择包含 `swift-tests` 与 `swift-coverage` 时，先执行一次严格插桩测试，再消费该次结果；独立覆盖率检查会复用当前源码、工作区与 Debug/Release 配置一致的完整结果。测试运行器、覆盖率采集及相关门禁配置变化也会使旧结果失效。显式指定 `--test-result` 或 `SWIFT_COVERAGE_TEST_RESULT` 的无效结果会失败，不会暗中重跑；自动发现结果不可用时，独立采集只委托现有完整测试运行器一次。旧 `SWIFT_COVERAGE_SCRATCH_PATH` 不再控制第二套采集目录，统一产物位于 `.build/swift-test-shards`，执行预算沿用 `SWIFT_TEST_*` 配置。

覆盖率模式只在构建测试产物时启用插桩。分片保留 SwiftPM 对 XCTest 和 Swift Testing 的默认调度，通过 `LLVM_PROFILE_FILE` 分进程收集原始数据。只有全部分片通过且执行数量与清单一致，运行器才合并数据并导出一次覆盖率。任一分片缺少有效数据时检查失败。

每项检查启动时固定诊断输出的脱敏规则，整段输出复用同一份环境快照。命令结束后若输出管道仍未读完，诊断会标记为截断。排查这类结果时请同时核对退出码、分片日志和结果 JSON。

Linux 上通过 `./script/check_release_gate.sh --check browser-workbench` 运行工作台回归时，命令行运行器会收养并等待测试留下的孤儿进程，包括另起会话的 Git 后台进程。各项检查串行执行，直接子进程的退出码仍由原来的等待逻辑读取。每项结束后查看日志中的 `reaped` 回收数和 `forced` 标记。超出退出宽限期时，运行器只终止内核确认仍由自己收养的进程，需要强制清理的检查不能通过。用 `--check release-runner-contract-tests` 验证运行中回收、延迟退出、失败、超时和残留进程。直接运行 `node --test` 不经过该机制，已归属 PID 1 的旧进程也不在回收范围内。

脚本有改动时使用已有 `--tooling --changed-from <基线>`；精确已登记依赖选相关自测，未知影响仍完整运行工具自测。也可用 `--check ID` 明确选择。普通默认检查不再隐含性能基准。基准保留 SwiftPM 默认沙箱，默认缓存位于项目的 `.build` 内；性能改动按需选择已有 `release-performance` 或 `swift-module-build-benchmark`，完整发行仍包含它们。本地化自测从日常本地化检查拆出，留在工具自测与完整发行中。CI 显式选择完整 `swift-tests`，因此本地快速路径减负不会减少 CI 测试。

工作流按改动路径选择工具自测。PR 的严格测试与覆盖率读取同一份插桩结果，深度任务在覆盖率作业内完成严格测试，快速作业不再重复。启动检查验证并复用同一份 Release manifest。需要捕获功能的 UI 回归另建专用应用，避免把测试能力带入发行包。

`PersonalSitePublisherMac` 的覆盖率提升计划以窗口状态、设置错误路径、扩展收件箱为优先顺序，依次争取 10%、12%、15%。每次收紧前，在同一版本与配置运行两次完整插桩回归，以较低的实测值确认目标。定向测试和跳过的无障碍场景不能作为达标依据。实际生效的门槛仅由 `quality_baselines.json` 定义，变更行要求继续独立执行。

## 入口

| 文件 | 职责 | 主要调用者 / 验证方式 |
|---|---|---|
| `build_and_run.sh` | 构建、签名并启动 RepoPress Studio；把共享菜单扩展放入 `Contents/PlugIns`、快捷指令扩展放入 `Contents/Extensions`，先签扩展再签主应用；生成主应用 `repopress` URL 注册，供文章及站点检查快捷动作交接；支持调试、发布、验证、启动性能等模式，并把最终应用放入 `dist/`。 | 维护者、本地发布流程；`test_build_and_run_lock.sh` 验证输出目录、包名、符号链接和并发 bundle 锁，`--verify` 验证构建产物与窗口。 |
| `check_release_gate.sh` | 质量门统一兼容入口，把选择参数交给清单驱动的发布门；本地产物汇总可由显式且重新验证通过的 `RELEASE_ARTIFACT_MANIFEST` 选择主包，否则保留多包歧义阻断。 | 本地维护、CI；`test_release_gate_selection.py` 与 `test_release_gate_runner_contract.py` 验证选择和契约；产物复用见[性能专题](../docs/performance-profiling.md)。支持 `--quick`、`--tooling`、`--profile`（`direct`、`all`）、`--list`、`--check ID`。 |
| `package_direct_release.sh` | 组装并校验两个系统入口扩展，独立重签扩展与主应用，再公证、验证和替换整套 macOS 直发产物。 | 直接分发发布者；失败恢复与源码绑定见[直发指南](../docs/direct-release.md)，`test_package_direct_release.sh` 验证隔离 fixture。 |

## 单项检查

这些脚本各自负责一个检查领域；发行门等领域编排可以组合多个检查，单项检查不要再承担发布或产品逻辑。

| 文件 | 职责 | 主要调用者 / 验证方式 |
|---|---|---|
| `check_accessibility.sh` | 检查 SwiftUI/AppKit 源码的可访问性标签、控件契约和必需资源；发布写入限定在窗口发布会话，单篇与全部操作共用一次携带冻结确认清单的 Git 发布调用。已由行为回归覆盖的实现细节不重复固定源码拼写；菜单快捷键接线仍保留静态保护。列表进度本地化与分页检查定位实际渲染成员，不依赖已退役的共享组件。 | `check_release_gate.sh` quick/CI；`test_ui_product_contract.py` 的正反例保护本地化和接线，并允许内联、提取重命名及格式调整；界面组件拆分时同步其精确归属。 |
| `check_accessibility_runtime.sh` | 运行 macOS 无障碍 UI 回归，支持通过脚本 help 中的 `--only-testing` 参数定向回归；可构建隔离 fixture 或验证指定应用。 | 发行 profile / CI；非截图回归要求显式应用路径，失败即退出非零。 |
| `browser-workbench` | 使用 Node.js 24 校验浏览器公共逻辑与独立 Markdown 服务。测试使用临时目录和回环端口，覆盖配对、并发保存、重启持久性和事件流。 | 由 `check_release_gate.sh --check browser-workbench` 或 Linux CI 执行，失败返回非零。 |
| `check_build_version.sh` | 校验 `BuildVersion.xcconfig`、Info.plist 与应用版本字段一致。 | 构建/发布门；`test_build_version_gate.sh`。 |
| `check_ci_quality_workflow.sh` | 检查 GitHub Actions 质量、工具链、共享契约/核心工作流的固定 action、并发组与平台覆盖（含 macOS 原生 `browser-workbench`），以及开发仓和公开模板的 PR 覆盖率接线。 | CI 配置维护；`test_swift_coverage_gate.py` 包含 PR 失效配置负例。 |
| `check_launch_performance.sh` | 通过标准构建入口执行启动基线检查；Release 请求先校验已有 manifest，复用有效包，失效时正常构建。 | 发行性能流程；调用 `build_and_run.sh --launch-baseline`，失败返回非零；复用边界见[性能指南](../docs/performance-profiling.md)。 |
| `check_localization_gate.sh` | 检查 Swift 编译器导出的应用本地化键、补充提取键、App 与 Core 中的 `CoreL10n` 资源引用、快捷指令文案和两份快捷指令扩展 catalog 的编译结果，以及分享扩展的资源编译和 target 成员关系。 Core `.strings` 中精确重复的键会被拒绝，保留有显示语义的空白差异。清单与本地化编译保留 SwiftPM 沙箱，不自动解析依赖或读取 Keychain/netrc。`--share-extension-only` 只检查分享扩展，不编译主应用。 | quick/本地化维护；与 `sync_ui_localizations.py` 配合，脚本断言失败即阻断。 |
| `check_public_snapshot.sh` | 检查公开快照的源边界、敏感路径、共享 Swift 包子树和其来源摘要，按完整路径和 SHA-256 核对逐张审阅的内置素材。`--export-exclusions` 输出导出和历史检查共用的排除模式。`--remote-history` 对已有公开 checkout 拉取全部远端分支与标签并检查完整历史。 | 公开快照发布前；`test_public_snapshot_export.sh` 验证分支、标签、浅克隆和拉取失败；操作语义见[直发指南](../docs/direct-release.md)。 |
| `check_quality_baseline_policy.py` | 拒绝质量基线被无声放宽，保证阈值单调或有明确迁移；生产 Swift 文件和工作台自有 JS、MJS、CSS 按各自配置限制行数，已登记的大文件缩短后须同步收紧上限。工作台的 JS 与 MJS 还通过浏览器工作台测试执行 Node 语法检查，并禁止 eval、new Function 和 document.write。`--tighten-source-lines` 只下调过时上限并移除已降至 600 行以内的条目，常规检查只读。 | release gate；`test_quality_baseline_policy.py`。 |
| `check_repository_source_boundary.sh` | 检查仓库源码边界、SwiftPM 构建锁、两个系统入口扩展、UI 测试输入、链接目录和发布模式下的来源完整性。普通模式只报告 checked paths 下没有未跟踪的构建/发布输入；`--release` 还要求当前 HEAD 对应的提交工作树完全干净。 | quick/发布；`test_repository_source_boundary.sh`。 |
| `check_swift_accessibility_fields.py` | 查找 `TextField`/`TextEditor` 缺少直接 accessibility label 的 Swift 源码。 | `check_accessibility.sh`；`test_swift_accessibility_fields.py`。 |
| `check_swift_coverage.py` | 执行 Sources 总体、各 target 和变更可执行行覆盖率约束；可独立采集或只读复用完整分片结果，共享原始数据合并与导出实现。 | PR、发行与深度覆盖率流程；`test_swift_coverage_gate.py`。 |
| `check_swift_format.sh` | 对 Swift 源码执行格式静态检查；每次调用独立采集并保留诊断日志，JSON 指向该次日志，固定日志别名和 JSON 原子替换，避免并发调用混用检查输入，发布后自动按 `SWIFT_FORMAT_LOG_RETENTION`（默认 5 份）轮转清理旧 `.run.*` 日志。损坏的诊断路径明确失败，不忽略告警。 | quick/CI；`test_swift_format_gate.sh`。 |
| `check_swift_module_boundaries.py` | 核对实际依赖与精确策略，检查循环、源码导入、第三方产品和兼容导出，记录依赖审计报告；规则查询用 `--describe-policy`。 | quick/CI；`test_swift_module_boundaries.py`；职责与证据边界见[模块依赖指南](../docs/module-dependencies.md)。 |
| `Shared/RepoPressCoreContracts/swift/verify-source.py` | 核对已提交的共享 Swift 源码、测试与 fixture 是否匹配 `source-lock.json`。 | `shared-repopress-source-lock` 通过 `check_release_gate.sh` 运行；公开快照门复用它，不能另建平行摘要检查。 |
| `check_swift_release_build.sh` | 使用发布配置编译 SwiftPM 产品并校验可交付构建。 | release profile；`test_swift_release_build_gate.sh`。 |
| `check_swift_safety.py` | 拒绝未审查的强制操作、`try?` 和 `@unchecked Sendable`。按屏蔽注释和字符串后的代码匹配例外。`swift_safety_exceptions.json` 按文件和调用限定高风险操作，声明次数的例外必须精确匹配，失效规则也会阻断。仅排除检查根目录内部的 `.build`，隔离 checkout 位于父目录 `.build` 下时仍扫描全部源码。 | quick；`test_swift_safety_gate.py`。 |
| `check_swift_strict_build.sh` | 按清单语言模式执行严格并发构建，默认编译测试，也可限定一个 target。 | direct profile 或定向 `--check swift-strict-build`；`test_swift_strict_build_gate.sh`。 |
| `check_test_isolation.py` | 拒绝测试使用应用默认持久化位置或登录钥匙串凭据，保障测试隔离：从 `Sources` 找出默认值为 `KeychainTokenStore(...)` 的参数，要求测试调用显式传入，测试自建的 `KeychainTokenStore` 必须 `inMemory: true`。 | quick；`test_check_test_isolation.py`。 |
| `check_typography.py` | 检查工作台最小可读字号与相关字体契约；图标尺寸必须使用 `WorkbenchIconSize`。 | quick；`test_typography_gate.py`。 |
| `check_ui_product_contract.sh` | 检查视图目录分层、关键工作台视图路径与产品 UI 契约。所有视图的内边距和圆角使用 `WorkbenchSpacing` / `WorkbenchCornerRadius` 规范值或其组合。1–2pt 的细线级内边距可以写数字，一次性形状使用具名常量。 | quick、CI 打包前检查及 direct profile，`test_ui_product_contract.py` 验证契约。 |
| `check_ui_runtime.sh` | 校验已组装应用 bundle、工作区备份包类型与两个扩展的注册声明、manifest 与可选启动运行时证据；按 SwiftPM 平铺或 macOS bundle 布局检查两套 Tree-sitter 高亮查询，缺失、空文件及错位资源均拒绝。 | release/profile；依赖 `release_artifact_manifest.py`，失败即非零；布局和备份包声明回归由 `test_swift_release_build_gate.sh` 覆盖。 |

## 构建、发布与专题工具

这些工具仍是按需维护入口，不改变固定主入口。专题入口可生成证据或平台产物，但不能被误当成用户入口。

| 文件 | 职责 | 主要调用者 / 验证方式 |
|---|---|---|
| `benchmark_knowledge_semantic_search.sh` | 在指定规模和迭代次数下测量知识语义搜索并写 JSON 基准。 | 性能专题；检查输出 JSON、配置和退出码。 |
| [工作台 macOS 原生模块 Makefile](../Sources/RepoPressWorkbenchServer/native/Makefile) | 独立 Node 服务通过原生绑定读取 Darwin 批量目录属性、分批打开文件并核对头部。此目标用本机 SDK、Node-API 头文件和同目录 C 源码构建当前 Node 架构的模块，成功后原子替换产物，编译失败返回非零并保留上次构建。 | macOS 维护者按需运行。工作台门禁在隔离目录验证编译、结果和回退。Node 标准库支持等价接口时可退役。 |
| `benchmark_markdown_syntax_highlighting.sh` | 测量 Markdown 语法高亮基线并写 JSON。 | 性能专题；参数 usage 与输出文件检查。 |
| `benchmark_swift_module_builds.py` | 测量 SwiftPM target 构建拓扑、耗时和摘要，不修改工作树；默认逐轮释放本次临时构建目录并保留报告与日志，显式 `--work-root` 保留调试目录。 | [性能专题](../docs/performance-profiling.md)；`test_benchmark_swift_module_builds.py`。 |
| `capture_release_performance_trace.sh` | 启动或复用发布应用，采集 Instruments 性能 trace 及目录证据。Markdown 录制启动独立应用后先确认进程仍在运行，再让 Instruments 附加。 | 性能专题；`test_capture_release_performance_trace.sh`。 |
| `capture_trace_provenance.py` | 为 trace 输出源树和 bundle 摘要，避免嵌入工作树内容。 | trace 编排；检查 JSON 中的 digest/版本字段。 |
| `export_public_snapshot.sh` | 从开发树导出空目录中的公开快照并执行边界检查；传入 `--public-repository` 时先运行完整远端历史检查，失败不创建输出。 | 公开快照发布；`test_public_snapshot_export.sh`，操作步骤由[直发指南](../docs/direct-release.md)维护。 |
| `generate_direct_appcast.sh` | 使用 Sparkle 工具为直接分发归档生成 appcast。 | 直接发布专题；检查签名、公钥、URL 和生成文件。 |
| `run_release_performance_benchmarks.py` | 运行独立 Release 性能测试，拒绝跳过/缺失证据并写自包含 JSON。 | release 性能 profile；`test_release_performance_benchmarks.py`。 |
| `run_swift_tests.sh` | 固定调用 Swift 测试进程执行器，提供完整测试清单入口；轮询优先通过 libproc 发现后代，原生枚举不可用或指定 PS_BIN 时补充进程快照。进程诊断及测试输出容忍非 UTF-8 字节，同时保留进程身份以完成清理。 | release gate/CI；`test_run_swift_tests.py`。 |
| `sign_sparkle_framework.sh` | 对 Sparkle framework 执行签名、验证和开发者 ID 约束。 | 直接分发打包；检查 `codesign`/`plutil` 输出和退出码。 |
| `stamp_article_version.py` | 将构建 HTML 绑定到精确 UTF-8 Markdown 源的摘要和版本。 | 站点/文章构建；`test_stamp_article_version.py`。 |
| `sync_ui_localizations.py` | 编译应用 target 导出 `stringsdata`，补充源码提取并同步应用 UI catalog、快捷指令扩展的 `Localizable` / `AppShortcuts` catalog、分享扩展的 `Localizable` catalog，校验 Core 展示资源，并以审校主表同步浏览器英文词表 `workbench-en.json`；清理主表时保留所有受管来源仍引用的译文。编译提取失败时保留 `.build/tmp/ui-localization-compiler-cache/last-build-failure.log` 完整输出，并在诊断中优先显示编译错误。 | 本地化专题；`test_sync_ui_localizations.py`。默认直接维护主表；临时协作片段须在同次变更用 `--merge-reviewed-translations` 合并归档。 |

动态 UI 字面量的存活检查覆盖应用与当前 Publishing Core 模块，领域值迁移到叶子模块后仍核对同一份显式动态键清单；删除实际字面量仍会阻断。

本地化编译可通过 `SWIFT_BUILD_JOBS` 指定正整数并发数（例如受限宿主窗口用 `1`）；未设置时沿用 SwiftPM 默认值，非法值在编译前失败。

本地化检查会用 SwiftPM 的 `native` 构建驱动编译 `PersonalSitePublisherMac`，确保编译器遵循本次独立的 `stringsdata` 导出目录；Swift Build 驱动会将这些记录重定向到其共享中间目录，不能把该目录中的历史文件当作本次证据。检查按源码逐一读取编译器导出的 `Localizable` 键，缺少任何应用源码的导出即失败。旧的 `genstrings` 和显式源码提取仅补充编译器未推断的键。编译器键保留 `%@`、`%lld` 等实际类型，再与主词典生成的中英文 catalog 比对。默认路径沿用历史构建与临时目录清理行为；需要保留沙箱和运行证据时使用下面的显式模式。

`sync_ui_localizations.py --sandboxed --keep-work-directory PATH` 必须成对使用，`PATH` 限于仓库 `.build/tmp` 内且不能经过符号链接。每次创建唯一运行目录，保留编译命令、输出、`stringsdata`、`genstrings` 和生成提案；成功或失败均不清理。编译保留 SwiftPM 子进程沙箱，禁用自动依赖解析更新及钥匙串/netrc 凭据读取，失败不会退回 `--disable-sandbox`。锁定版本和跳过更新不等于绝对离线保证；缺少本机依赖或沙箱不允许执行时应停止，不能自动下载或关闭保护后重试。

该模式支持 `--check`，检查只写运行证据，不修改 catalog 或主词典。同步写入必须通过重复的 `--expected-key` 声明允许改变的精确应用键，或通过重复的 `--expected-pruned-key` 声明允许删除的精确过期键；两者可组合，但不能声明同一个键。定向删除仍先完整提取编译器、静态、动态、Core、快捷指令和分享扩展资源，任一来源仍引用的目标、在应用 catalog 与主词典均不存在的目标都会失败。删除只涉及列明目标在应用 catalog 和主词典中的条目，不清理其他过期键、临时译文片段或扩展 catalog；`--expected-pruned-key` 只能用于安全写入，不能与 `--check` 组合。未列明的过期条目仍由之后的完整检查报告。

生成结果若包含未声明的应用键变化、任何扩展 catalog 变化、catalog 元数据变化，或删除目标之外的主词典变化，保留 `pending/` 与 `proposed-changes.json` 并失败，不发布提案。内容不变的文件不重写。写入前为所有将修改的文件保存 `original/` 原件与 `staging/` 暂存，并核对全部输入；每次替换前再次核对输入，包含本次已发布的变更。输入或译文片段集合在运行中变化会失败。替换失败保留全部原件、剩余暂存、`written-files.json` 全部已写清单与兼容的 `written-catalogs.json`；不自动重试或回滚。提取或验证失败不会修改受管文件；多个文件的替换并非跨文件原子事务，并发检查与替换之间也不构成文件系统锁。此模式不允许无界 `--prune-stale` 或 `--merge-reviewed-translations`，也不改变完整 `check_localization_gate.sh` 的历史行为。

例如只检查且保留证据：

```bash
python3 -B script/sync_ui_localizations.py --sandboxed \
  --keep-work-directory .build/tmp/ui-localization-review --check
```

主表的英文值除字符串和 `one`/`other` 外，也支持 `format` 与 `substitutions` 的独立复数结构。每个替换声明唯一的 `argNum`、不带 `%` 的 `formatSpecifier`，以及各含一个 `%arg` 的 `one`/`other`；格式中的 marker 必须与替换一一对应，其余参数必须保留显式位置。同步器直接从主表生成完整结构，检查同时比较参数身份、类型和复数结构，不能靠手改 catalog 引导生成。安全模式定向契约测试可用 `python3 -B -m unittest discover -s script -p test_sync_ui_localizations.py -k SandboxedLocalizationTests`；它们使用内存与 mock，不代替真实沙箱编译、catalog 编译或 Foundation 格式化验收。

快捷指令扩展的标题、参数、摘要和对话文案使用 `ShortcutExtension/Localizable.xcstrings`；系统唤起短语按操作分组保存在 `ShortcutExtension/AppShortcuts.xcstrings`。两份 catalog 与应用、Core 共用翻译主表，提取和校验保留 `${applicationName}`、`${url}` 等命名参数的身份；参数错配、缺失译文或过时操作短语均会使检查失败。

分享扩展从 `ShareL10n.text` / `format` 的字面量键提取自身 `ShareExtension/Localizable.xcstrings`，与上述资源共用审核主表。新增中文直写、动态键、缺失译文、占位符变化或过期资源都会阻断。`--check --share-extension-only` 只读校验该范围；门禁的同名限定参数还验证扩展 target 的资源阶段和编译后的双语 `.strings`。`localization-tests` 包含 macOS Foundation 合成 bundle 的查找、格式化、缺失键与未支持语言回退回归，不安装或运行正式扩展，也不证明 Share Sheet 排版或真实分享导入成功。

构建启动入口校验 `--show-bin-path` 返回的配置目录，接受 native 驱动的 `debug` / `release` 及 Swift Build 驱动的 `Debug` / `Release`。返回目录必须对应本次请求的构建配置；不同配置或无法识别的目录仍会中止打包。

macOS 无障碍 UI 回归的构建和运行共用 `PERSONAL_SITE_PUBLISHER_RUNTIME_HOME`；该值应为绝对路径，入口把同一路径传给 Xcode build setting 和运行环境，测试通过已有 Info.plist 映射定位 `AccessibilityUITestData`，再为每例创建独立 UUID 目录并清理。测试结束时必须确认测试 App 已退出后再清理夹具与 bundle；退出未完成或进程状态不可读时保留现场并使检查失败，不删除仍在运行的测试数据。UI test target 的 [Runner.entitlements](../UITests/WorkspaceAccessibilityUITests/Runner.entitlements) 只为该夹具子目录增加读写例外，保留 Xcode Runner 的沙盒；产品和 test host 权限不变。不要分别覆盖构建与运行路径，或把 Runner 私有容器中的夹具交给外部应用。标准入口未显式配置时使用 `HOME` 并始终传值；绕过入口直接运行测试、且没有有效配置时，helper 保留系统临时目录 fallback。验证同时核对 Runner 实际签名中的展开路径，并在原生回归中要求编辑完成保存且不出现保存失败提示；目录权限、保存或界面断言失败仍返回非零。

## 内部实现与共享组件

Swift 严格构建与完整测试入口保留 SwiftPM 子进程沙箱，包含覆盖率构建、测试清单发现和各执行分片。环境拒绝沙箱启动时，使用平台正常审批或报告环境阻碍，不关闭沙箱重试；构建失败与用例失败分别保留在既有结果记录中。

这些文件供上面的入口调用，维护者不应把它们扩展成新的用户入口。

| 文件 | 职责 | 主要调用者 / 验证方式 |
|---|---|---|
| `analyze_markdown_scroll_trace.py` | 解析 Markdown/rich scroll/typing 导出，按 signpost 窗口输出可审计摘要。输入场景分别报告同步插入和到下一次正文绘制的耗时及未配对采样，定义见[性能指南](../docs/performance-profiling.md)。 | `capture_release_performance_trace.sh` 或人工性能分析；检查 JSON schema 和 review 标记。 |
| `bundle_output_lock.sh` | 提供目录原子锁，保护 app bundle 替换临界区；被 source 时不产生副作用。 | `build_and_run.sh`、打包工具；`test_build_and_run_lock.sh`。 |
| `manage_build_cache.py` | 盘点并只清理允许重建的本地构建缓存。 | 维护/CI 清理；`test_manage_build_cache.py`。 |
| `quality_gate_common.py` | 提供 Swift 质量门共享 schema、差异和离线辅助函数。 | `check_swift_coverage.py`、相关 gate；由各自回归测试覆盖。 |
| `release_artifact_manifest.py` | 创建并验证 Release 应用 artifact 交接 manifest，复用应用摘要逻辑。`block-preview` 核对预览资源摘要和指定的许可目录。构建输入摘要包含本地共享 Swift 包的声明和产品源码，输入缺失或变化时拒绝复用旧产物。`validate --for-launch` 额外核对实际 plist、版本、完整签名及启动沙盒配置，可用 `--version-config` 指定版本配置。 | `check_ui_runtime.sh`、启动基线、直接打包；`test_release_artifact_manifest.py`。 |
| `release_gate_runner.py` | 读取 `release_checks.json`，选择并执行质量门，输出结果 schema。`--tooling --changed-from REF` 使用已审查的精确路径依赖；未知影响回退全量。 | `check_release_gate.sh`；`test_release_gate_runner_contract.py`、`test_release_gate_selection.py`。 |
| `run_swift_test_process.py` | 在独立进程中运行完整 SwiftPM 测试清单，负责构建配置选择、分片、证据和子进程清理；可选采集同次测试覆盖率；启动前用原子工作区 provenance 校验 `.build/swift-test-shards`，发现跨工作区或无 provenance 的旧缓存时只通过缓存管理器清理。 | `run_swift_tests.sh`、release gate；`test_run_swift_test_process.py`、`test_run_swift_tests.py`。 |
| `verify_cloud_signature.py` | 从 `Packaging/SigningIdentity.xcconfig` 延迟读取团队、App ID、App Group 与 iCloud 容器配置；按开发或生产环境逐键核对签名权限、类型与值，并核对嵌入的 iCloud provisioning profile（支持 `--root`），并通过 `--check-repo-consistency`（已接入 `quick` 门禁 `signing-identity-consistency`）校验仓库内 entitlements、扩展工程配置及 Swift 常量一致。 | `check_release_gate.sh --quick`、`build_and_run.sh` 的云调试签名与 `package_direct_release.sh` 的云发行验证；`test_verify_cloud_signature.py`（`cloud-signature-tests`）离线验证匹配、过期、错配、自定义 `--root` 与签名标识漂移；失败返回非零且不修改应用包。 |
| `window_visibility_probe.swift` | 等待指定 PID 的可见、前置窗口并输出运行时证据。 | `build_and_run.sh --verify` 或人工启动验证；编译为临时 probe 后运行。 |

`verify_cloud_signature.py` 是两个现有签名入口共享的只读核对组件，不能只靠其中一个入口的参数检查覆盖最终签名。输入依次为 profile 路径、已签名 `.app` 路径和 `Development` 或 `Production`；成功输出一行匹配结果，任何缺项或错配均非零退出。它不生成文件或联系 Apple；真实云端可用性仍由签名后的设备测试证明。若以后改用统一的 Xcode 托管签名并有等效的最终产物核对，可连同两个调用点退役本组件。

工具自测的默认 `--tooling`、版本标签与手动运行仍执行全套。PR 可使用 `--tooling --changed-from REF`；只有 `release_checks.json` 的 `toolingChangeDependencies` 已审查精确路径才缩小范围，不根据目录或不完整 `source` 声明推断无依赖。产品源码、未知或混合路径、空差异、缺失比较历史、无效映射均回退全套；差异同时包含提交、暂存、未暂存、未跟踪以及重命名两端。比较基准、实际路径、选中检查和是否全量保存在结果旁的 `.selection.json`；定向结果标为 `selected`，不能当作全套工具自测验收。扩大映射前必须审查所有工具自测对该路径的直接与间接读取，并补齐选择和回退负例。

覆盖率采集通过 `SWIFT_TEST_ENABLE_COVERAGE=1` 加入现有完整测试运行器；先严格编译一次插桩测试产品，再以 `--skip-build list` 读取完整清单，所有分片复用这一构建。Release 插桩构建显式启用模块可测试性，以支持测试中的 `@testable import`。SwiftPM 的清单子命令会关闭覆盖率，不能仅给原 `test list` 添加覆盖率旗标。每个成功且执行数匹配的分片立即保留原始数据，超时重试不沿用失败尝试的数据；全部分片结束后合并、导出完整结果，记录在 `.build/swift-test-shards/result.json` 的 `coverage` 字段。未开启时保持原清单编译路径。

macOS 界面回归使用独立的临时主目录和测试仓库。需要逐字匹配的路径及英文样例通过粘贴输入，测试仅在剪贴板内容未被外部更新时恢复原内容。菜单测试核对当前选中项，AI 快捷键测试仍实际发送 ⌥⌘A。若第三方应用全局占用该组合键，需先解除冲突再复测，不能用工具栏结果替代。

浏览器草稿测试（`BrowserWorkbenchDraftsTests`）逐个在独立进程中运行，避免 WebKit 多流程测试与监听器重启测试共用一个分片的超时预算。分片清单、每项测试的唯一归属和执行数量仍由完整运行器核验。

诊断时可显式调用 `./script/run_swift_tests.sh --continue-on-failure`，在某个分片失败、重试耗尽或执行数不符后继续收集其余分片结果。默认仍在首个失败处分片停止；该选项不改变构建、清单、安全或覆盖率采集错误的立即失败策略。结果保留首个失败的退出码及 `failedShard`，并在 `failedShards` 汇总全部失败；任何失败均非零退出，不合并或认可不完整覆盖率。该选项不会自动重跑，启动它仍代表显式请求完整测试，不能代替定向验证。

完整测试运行器接受 `SWIFT_TEST_CONFIGURATION=debug|release`，默认 `debug`；其他值在调用 Swift 前失败。该配置显式传给清单发现、每个 `--skip-build` 分片和可选覆盖率插桩构建，结果 JSON 的 `swiftTestConfiguration` 记录实际选择；覆盖率 helper 按同一配置读取构建描述、测试二进制与原始覆盖率目录。通过已有门禁运行完整 Release 测试可使用 `SWIFT_TEST_CONFIGURATION=release ./script/check_release_gate.sh --check swift-tests`，可再叠加 `SWIFT_TEST_ENABLE_COVERAGE=1`。输出位置仍为 `.build/swift-test-shards`；相继运行的 Debug/Release 结果沿用同一最新结果路径，配置选择不代表该次真实运行已经通过。

覆盖率门的 `--test-result`（或 `SWIFT_COVERAGE_TEST_RESULT`）只读消费该结果，不再编译或运行测试；缺少分片数据、测试失败、工作区或构建/测试输入变化、导出文件或构建描述摘要不符均返回非零，不自动回退重跑。原始数据和构建描述放在每次运行的独立目录，避免最后一个分片覆盖此前证据；阈值仍由 `quality_baselines.json` 维护。未指定复用输入时保留独立采集模式。

CI 的变更行比较基准由工作流传入 `QUALITY_DIFF_BASE`：PR 固定为事件中的目标分支提交 SHA，并测试默认检出的合并结果；版本标签推送使用事件的 `before`，全零值沿用共享差异解析器的父提交回退；定时与手动深度检查明确使用 `HEAD^`，仅代表最近一个提交相对第一父提交的变化。CI 设置 `SWIFT_COVERAGE_REQUIRE_DIFF_BASE=1`，缺失、无法解析或等于被测 `HEAD` 的基准均失败。结果 JSON 记录请求值、解析后的基准、来源与被测提交。本地未启用此要求时保留相对 `HEAD` 检查未提交修改的用法；本地 fixture 通过不能证明托管 CI 已运行。

## 自测脚本

以下 `test_` 文件是脚本契约的回归测试。清单内的自测由 `--tooling` 调用，其余由领域门禁组合或按需运行；精确范围用 `--tooling --list` 查询。下表列出对应实现，不表示实现会反向调用自己的测试。

| 文件 | 职责 | 对应实现 / 运行方式 |
|---|---|---|
| `test_benchmark_swift_module_builds.py` | 验证 Swift 模块构建基准的参数、摘要、逐轮临时目录回收和外部数据保留。 | `benchmark_swift_module_builds.py`；Python fixture。 |
| `test_build_and_run_lock.sh` | 验证 app bundle 并发替换锁互斥且可释放。 | `bundle_output_lock.sh`；Bash fixture。 |
| `test_build_version_gate.sh` | 验证版本 gate 对一致、不一致和缺失输入的判定。 | `check_build_version.sh`；Bash fixture。 |
| `test_capture_release_performance_trace.sh` | 验证性能 trace 采集入口的参数、输出和失败路径。通过系统短命令模拟应用提前退出，若缺少预期诊断则输出该次日志。 | `capture_release_performance_trace.sh`；Bash fixture。 |
| `test_check_test_isolation.py` | 验证测试隔离源检查能拒绝应用默认持久化和默认钥匙串凭据。 | `check_test_isolation.py`；Python fixture。 |
| `test_manage_build_cache.py` | 验证构建缓存 allow-list、预览和清理契约。 | `manage_build_cache.py`；Python fixture。 |
| `test_package_direct_release.sh` | 验证直接分发打包的隔离环境、签名调用和失败语义。 | `package_direct_release.sh`；Bash fixture。 |
| `test_verify_cloud_signature.py` | 验证 iCloud profile 与签名证书、有效期和云权限不匹配时会阻断。 | `verify_cloud_signature.py`；离线 Python fixture。 |
| `test_public_snapshot_export.sh` | 验证公开快照导出为空目录、敏感内容和 checker 的边界。 | `export_public_snapshot.sh`、`check_public_snapshot.sh`；Bash fixture。 |
| `test_quality_baseline_policy.py` | 验证质量阈值和生产 Swift 单文件行数上限不能静默放宽。 | `check_quality_baseline_policy.py`；Python fixture。 |
| `test_release_artifact_manifest.py` | 验证 Release artifact manifest 的创建、哈希、缺失和漂移。 | `release_artifact_manifest.py`；Python fixture。 |
| `test_release_gate_runner_contract.py` | 验证 gate runner 的超时、增量输出和 artifact 绑定。 | `release_gate_runner.py`；Python fixture。 |
| `test_release_gate_selection.py` | 统一验证 quick/tooling 选择与 profile 归属，避免各检查重复定义调度规则。 | `check_release_gate.sh`、`release_gate_runner.py`；Python fixture。 |
| `test_release_performance_benchmarks.py` | 验证 Release 性能驱动器拒绝跳过或缺失证据。 | `run_release_performance_benchmarks.py`；Python fixture。 |
| `test_repository_source_boundary.sh` | 验证源码边界、链接 worktree 和 release 模式。 | `check_repository_source_boundary.sh`；Bash fixture。 |
| `test_run_swift_test_process.py` | 验证 Swift 测试清单解析、分片和进程契约。 | `run_swift_test_process.py`；Python fixture。 |
| `test_run_swift_tests.py` | 验证完整 Swift 测试入口的隔离进程、日志和清理。 | `run_swift_tests.sh`；Python fixture。 |
| `test_stamp_article_version.py` | 验证 HTML 版本戳与精确 Markdown 源摘要绑定。 | `stamp_article_version.py`；Python fixture。 |
| `test_swift_accessibility_fields.py` | 验证 accessibility field gate 的正反 fixture。 | `check_swift_accessibility_fields.py`；Python fixture。 |
| `test_swift_coverage_gate.py` | 验证覆盖率目标、已提交变更行、显式比较基准、分片结果复用与失效拒绝，以及 PR 工作流接线负例。 | `check_swift_coverage.py`、`check_ci_quality_workflow.sh`；隔离 fixture。 |
| `test_swift_format_gate.sh` | 验证 Swift format gate 的输入、fixture 和结果文件。 | `check_swift_format.sh`；Bash fixture。 |
| `test_swift_module_boundaries.py` | 验证 SwiftPM 模块边界及非法依赖 fixture。 | `check_swift_module_boundaries.py`；Python fixture。 |
| `test_swift_release_build_gate.sh` | 验证发布构建 gate 转发参数、环境和失败语义。 | `check_swift_release_build.sh`；Bash fixture。 |
| `test_swift_safety_gate.py` | 验证 Swift 安全规则、例外清单和回归 fixture。 | `check_swift_safety.py`；Python fixture。 |
| `test_swift_strict_build_gate.sh` | 验证 Swift 严格并发构建参数和 target 选择。 | `check_swift_strict_build.sh`；Bash fixture。 |
| `test_sync_ui_localizations.py` | 验证应用与扩展的本地化提取、命名参数、短语分组、主表同步、reviewed merge、分享扩展资源成员关系及合成 Foundation 回退。 | `sync_ui_localizations.py`；Python fixture 与 `Tests/Fixtures/ShareExtensionLocalization`，不启动正式扩展。 |
| `test_typography_gate.py` | 验证最小字号和 typography 违规定位。 | `check_typography.py`；Python fixture。 |
| `test_ui_product_contract.py` | 用真实视图和故意回归 fixture 验证 UI 产品契约。 | `check_ui_product_contract.sh`；Python fixture。 |

## 长期契约与退役规则

- `build_and_run.sh` 是唯一标准构建启动入口；发布包统一从 `package_direct_release.sh` 进入。质量检查统一从 `check_release_gate.sh` 进入：`--quick` 运行快速门，`--tooling` 运行脚本自测，`--profile direct|all` 选择发行渠道配置，`--list` 列出清单，`--check ID` 运行一个已登记检查。
- 完整 Swift 行为验证使用 `./script/run_swift_tests.sh`，或通过门禁选择 `--check swift-tests`；清单编译与全部 `--skip-build` 分片均明确使用 `native` SwiftPM 驱动，避免 Swift Build 在多个消费测试包中重复发现共享测试支持用例。清单仍拒绝重复或遗漏，保留严格并发、警告即错误、分片进程隔离、超时和清理保护。真实 Git 仓库测试按较小用例批次拆分，保留完整清单覆盖与每个进程原有超时，避免托管 macOS 的串行 Git 开销累积超时。直接 `swift test --filter ...` 仅用于定向排查；HTTP 探测仍应显式设置请求超时，请求超时不能替代进程级保护。
- 分片运行器自测的外层看门狗覆盖完整模拟清单及其进程启动开销；单个子进程的超时、终止和清理断言仍独立验证，不因此放宽生产分片预算。
- 完整 Swift 行为门禁的总预算覆盖清单冷编译和全部分片的顺序运行，使用清单中的整套预算；单个分片仍由运行器独立限时，不能把它当作整套运行时限。
- Core 中以 `Repository` 开头的套件属于真实 Git 仓库及子进程密集的测试类别，按运行器中较小的套件数和用例数上限确定性分组；新增同类别套件沿用此前缀。一般 Core 套件继续使用原分组，超大套件按精确方法过滤拆分，每个清单用例仍恰好执行一次。调整类别分组不放宽进程超时、不增加重试，也不改变超时采样与子进程清理。
- PDF OCR 回归直接识别已序列化的英文、简中和繁中扫描页，沿用应用的后台导入路径；不在主线程另做同步 Vision 预热，也不把识别异常改成跳过。识别文字、逐页定位及原文件字节均须通过断言。
- 公开快照、性能、本地化等专题保留现有按需入口；它们可以被编排入口组合，但每个单项检查只负责一个类别。`test_` 文件是自测实现，不另建并行工作流入口。
- 公开快照会自动复制本 README 作为维护文档；`export_public_snapshot.sh` 与 `test_public_snapshot_export.sh` 是开发仓专用的导出/验证工具，按公开快照边界排除，不应被误报为公开快照运行时内容。
- 新脚本必须先说明既有模块或参数为何无法容纳，并记录职责、输入、输出、失败语义、调用者、测试和退役条件；否则应扩展现有入口或 gate。临时工具只能放在被忽略的 `.build/tmp`，完成前删除；若工具已进入 Git 历史，保留历史，不把临时文件变成活动入口。
- 翻译默认直接维护主表。同步器会更新已存在但与主表不同的有效译文，检查模式也会拒绝这些偏差；保留 catalog 注释和复数结构，比较占位符时保留参数身份，无法匹配的复数模板明确失败。临时协作片段必须在同一次变更中使用 `--merge-reviewed-translations` 合并并归档，不能另造长期并行主表。
- `check_swift6_migration.sh` 和 `test_swift6_migration_gate.sh` 已退役并不属于活动清单；迁移诊断退役的原因是 `Package.swift` 已全部 Swift 6。替代路径是 `--check swift-module-boundaries` 与 `--check swift-strict-build`。旧的 `swift6-migration` 缓存目录只由管理缓存工具处理历史产物，不能作为新的检查入口。

### 只读候选编译计划

`release_artifact_manifest.py candidate-plan --root PATH --candidate-config CONFIG.json` 只读取当前源码与依赖锁元数据并打印 JSON，不创建目录、不构建、不签名、不启动、不清理。它扩展已有产物来源模块，不增加执行入口；当前没有 `candidate-build` 模式。配置限定 `schemaVersion: 1`、独立 `bundleIdentifier`（`com.jinfang.PersonalSitePublisherMac.exitrescue.` 前缀）、`runDirectory`（`.build/tmp` 的单个子目录），可选 `compileTarget` 或布尔 `compileTestRunner`，两者不混用。目标仅允许主应用及现有 AI/App 测试 target；测试 runner 计划不是执行完整测试的许可。

计划记录源码和 helper 摘要，测试模式还绑定 `Tests` 及存在的本地共享包测试；缺失测试输入或非法路径直接失败。依赖检查只核对原工作区锁元数据、checkout 与 artifact 的本地存在和路径归属，不证明依赖内容可信或绝对离线。返回命令仍指向原工作区 `.build`，不是独立构建缓存；`executionPermitted: false` 明确此输出不授予执行许可。依赖缺口通过 `dependencyGaps` 显式报告，不能据此自动解析/下载、关闭沙箱或绕过后续审批。

计划供人工候选评审使用，由现有 `release-artifact-manifest-tests` 的合成用例验证；原 `create`/`validate --for-launch --version-config` 的版本、签名与启动校验不变。若不再需要候选编译评审，可一并退役此只读子命令及对应测试，保留正式产物验证入口。

本机打包和 Direct 交付准备都会逐文件对照当前源码中的浏览器 HTML、样式、脚本与英文词表。资源遗漏或内容过期会使打包失败。

本机 Swift 回归将上游地址授权矩阵按操作和用例分片，各分片保留独立的执行超时与断言。
