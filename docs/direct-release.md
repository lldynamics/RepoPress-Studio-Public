# Developer ID 直发流程

> 文档类型：当前操作指南。来源与冲突处理见[文档来源与维护规则](README.md)。

本文记录 RepoPress Studio 的 Developer ID 签名、公证和 Sparkle 更新产物流程。权威执行语义来自 [`script/package_direct_release.sh`](../script/package_direct_release.sh)；默认签名权限来自 [`Packaging/DirectDistribution.entitlements`](../Packaging/DirectDistribution.entitlements)，启用 iCloud 时使用 [`Packaging/CloudDirectDistribution.entitlements`](../Packaging/CloudDirectDistribution.entitlements)，版本来自 [`Packaging/BuildVersion.xcconfig`](../Packaging/BuildVersion.xcconfig)。主应用及两个扩展的签名权限必须与所选权限文件的键、类型和值完全一致。云签名同时校验环境和描述文件授权。正式参数以打包脚本的 `--help` 和环境变量读取项为准。

本地验签依赖 Xcode 所选工具链中的 Swift 与 CryptoKit。脚本以内存映射读取归档，并使用 Sparkle 公钥验证 Ed25519 签名。构建和直发共用 `release_artifact_manifest.py` 的应用摘要与 BlockPreview 资源检查，缺失资源、校验值不符或缺少要求的许可文件均阻断相应步骤。

直发检查会逐项比对 [第三方许可清单](../Packaging/ThirdPartyNotices/NOTICE-MANIFEST.txt) 和 [SwiftPM 锁文件](../Package.resolved)。
SwiftTreeSitter 只允许完整的提交标识，分支、缩写和额外的版本字段都会被拒绝。其余按版本固定的依赖仍需同时提供版本和提交标识。

脚本和门禁可以证明本地产物满足既定约束，但不能证明官网已经部署、下载链接在线或某个版本正在对外发布。

## 前置条件

- 使用完整 Xcode 和兼容 Swift 6 的工具链。
- 从干净且已提交的 Git checkout 执行正式发行。
- 钥匙串中存在有效的 `Developer ID Application` 身份。
- 已保存 `notarytool` 凭据。
- 已准备 Sparkle EdDSA 密钥、HTTPS appcast 地址和下载地址前缀。
- [`Packaging/BuildVersion.xcconfig`](../Packaging/BuildVersion.xcconfig) 中的版本与构建号已经更新并通过 [`script/check_build_version.sh`](../script/check_build_version.sh) 检查。

RepoPress 不在应用包中携带 Git、Hugo、Zola、Codex 或 Node.js。相关功能运行时直接解析用户在系统、Homebrew 或 `PATH` 中安装的命令；正式发行包也不得复制或重签这些第三方 CLI。Sparkle 仍作为应用内更新框架随包分发，并按下述流程单独签名和验证。

门禁清单以 [`script/release_checks.json`](../script/release_checks.json) 为准。
`direct` profile 包含对既有完整签名、公证产物的 `--validate` 检查，不能作为首次生成产物前的纯预检。
完整 profile 适用于包含维护工作流和渠道台账的开发仓；公开源码快照按其安装的 CI 工作流验证源码，阅读本指南不代表快照包含全部发行材料。

## 公开源码快照

公开仓的内容通过开发仓的 `script/export_public_snapshot.sh` 导出，不直接推送开发仓的
Git 历史。准备更新已有公开仓时，传入它的独立 checkout，先检查完整远端历史再生成快照：

```bash
./script/export_public_snapshot.sh --public-repository /path/to/public-checkout /path/to/empty-snapshot
```

参数以导出器的 usage 为准。[公开边界检查器](../script/check_public_snapshot.sh)的
`--remote-history` 模式刷新 `origin` 的全部分支与标签；浅克隆先补齐历史，标签存入独立
本地跟踪命名空间。它不修改远端、当前分支或本地标签。无法拉取完整历史或发现私有路径
时返回非零，导出器不会创建快照。只清理当前主分支的文件不足以通过此检查。

工作台内置的封面、技术插图和空状态插画按文件名与 SHA-256 逐张登记在公开边界检查器中。
导出时校验完整路径和文件内容。新增、缺失或替换图片均须重新核对。界面截图、录屏和验收材料不属于内置素材。

不传公开 checkout 的导出用于离线审阅，不提供远端历史证明。历史问题须单独处理后
重新检查；快照生成、远端推送与 GitHub CI 的结果仍分别验收。

## 一次性凭据配置

公开稳定渠道由打包脚本固定 Sparkle 公钥。先在发行机钥匙串中找到或恢复与当前公钥匹配的私钥；普通打包与单独生成 appcast 时默认读取钥匙串账户 `ed25519`，打包时加 `--github-releases` 则默认读取 `RepoPress`（均可通过 `REPOPRESS_SPARKLE_KEY_ACCOUNT` 覆盖），`generate_keys --account "RepoPress" -p` 可查询对应账户公钥。正式打包会核对密钥是否匹配。下面的生成密钥命令仅用于建立全新渠道。Apple 公证凭据可在发行机上单独配置：

```bash
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account "RepoPress"
xcrun notarytool store-credentials "RepoPress-Notary"
```

私钥由 Sparkle 从 macOS 钥匙串读取，不应写入仓库、`.env`、构建日志或发行目录。

## 发行环境

### GitHub Releases 稳定渠道

对 `lldynamics/RepoPress-Studio-Public` 使用打包参数 `--github-releases`。它沿用既有稳定更新清单地址，并从版本配置计算本次 GitHub 标签和 ZIP 下载地址。构建 15 使用新的 Sparkle 公钥。首次发布前须用已公开的构建 14 实际验证更新安装；验证通过后才能将这一版设为 Latest。配置本机签名身份及公证凭据后运行：

```bash
export DIRECT_DISTRIBUTION_APPLICATION_IDENTITY="Developer ID Application: ..."
export DIRECT_DISTRIBUTION_NOTARY_PROFILE="RepoPress-Notary"
export REPOPRESS_SPARKLE_KEY_ACCOUNT="RepoPress" # 使用 --github-releases 的默认账户时可省略
./script/package_direct_release.sh --github-releases --dry-run
./script/package_direct_release.sh --github-releases --release
```

产物生成后，按下文运行渠道验收。在公开仓库建立对应已审阅公开源码快照的标签（`v<营销版本>-build<构建号>`）。在该标签的 GitHub Release 草稿中一并上传 DMG、ZIP 和 `stable-appcast.xml`，核对附件齐全后再发布为 **Latest**。每个稳定版都要带上同名 XML。发布后从未登录会话获取应用内固定的更新清单，确认其中的 ZIP 地址指向本次标签，用上一正式版的“检查更新…”验证提示、安装和重启。

### 自定义渠道

其他 HTTPS 源在当前终端会话中显式配置发行参数。变量名和必填语义由 [`script/package_direct_release.sh`](../script/package_direct_release.sh) 定义：

```bash
export DIRECT_DISTRIBUTION_APPLICATION_IDENTITY="Developer ID Application: ..."
export DIRECT_DISTRIBUTION_NOTARY_PROFILE="RepoPress-Notary"
export REPOPRESS_UPDATE_FEED_URL="https://updates.example.com/stable-appcast.xml"
export REPOPRESS_UPDATE_PUBLIC_ED_KEY="<EdDSA public key>"
export REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX="https://updates.example.com/downloads"
export REPOPRESS_SPARKLE_KEY_ACCOUNT="RepoPress"
export REPOPRESS_UPDATE_CHANNEL="stable" # 或 beta
```

示例域名必须替换为真实 HTTPS 发行地址；不要把私钥或公证密码放进这些变量。可运行以下命令查看脚本当前支持的全部参数：

```bash
./script/package_direct_release.sh --help
```

### iCloud 笔记能力

首次发行 iCloud 笔记备份和同步前，在团队 `3H8UVVUCP3` 中创建并关联容器 `iCloud.com.chengjinfang.repopress`，为 Mac App ID `com.jinfang.PersonalSitePublisherMac` 授权 CloudKit、iCloud Documents 和 Push Notifications，并取得与该 App ID、容器和 Production 环境匹配的 Developer ID provisioning profile。构建和正式发行时设置 `PERSONAL_SITE_PUBLISHER_CLOUD_PROVISIONING_PROFILE` 为该 profile 的绝对路径；脚本会验证权限、有效期和签名证书与 profile 的匹配，嵌入 profile 并选择云端签名权限文件。不要把 profile 加入仓库。`--validate` 会按发行 manifest 记录的权限模式检查签名；云版还会核对应用包中的 profile，无需在验证机上另存一份 profile。

未设置这个变量时，打包沿用现有权限；这只能验证本地应用和离线功能，不能证明 iCloud 可用。还需在 CloudKit Dashboard 部署 `RPNoteV1` 记录类型的 Production schema；应用会在私有数据库中创建 `RepoPressNotesV1` zone。最后用同一 iCloud 账号的实际 iPhone/iPad 与 Mac 完成备份、同步和冲突恢复验收。`--dry-run` 不会替代签名后的真实设备测试。

## 四种模式

| 模式 | 用途 | 证据边界 |
| --- | --- | --- |
| `--dry-run` | 检查工具、entitlements 和凭据名称 | 不构建、不签名、不联系 Apple，不证明发布就绪 |
| `--prepare` | 生成供本机检查的 ad-hoc 应用包 | 产物不能分发 |
| `--validate` | 验证现有完整发行产物 | 不需要本机签名身份或公证凭据，但需要完整产物集合 |
| `--release` | 执行正式签名、公证、stapling 和更新产物生成 | 需要全部凭据、网络与干净的提交态 checkout |

## 操作顺序

1. 更新版本和配置，运行 `./script/check_release_gate.sh --quick`；脚本有改动时运行 `--tooling` 自测。
2. 用 `./script/package_direct_release.sh --dry-run` 检查环境。它会报告缺失凭据名称，退出成功也不代表凭据或发行产物已经可用；需要本机检查包时另用 `--prepare`。
3. 在干净且已提交的 checkout 上运行 `./script/package_direct_release.sh --release`，生成正式签名、公证产物。该步骤会联系 Apple。
4. 产物存在后运行 `./script/check_release_gate.sh --profile direct` 做渠道验收；只需重验产物时使用 `./script/package_direct_release.sh --validate`。使用自定义输出位置时需按打包脚本参数指定实际产物，不应误验默认目录的旧文件。
5. 网站上传、appcast 部署和真实下载验证是后续发布操作；这些本地命令不完成网站部署。

## 产物

完整发行流程会显式重签 Sparkle 嵌套组件，启用 hardened runtime，并生成：

- Developer ID 签名并公证、staple 的应用包和 DMG。直发应用在 App Sandbox 外运行，使用 Sparkle 内置安装启动器；
- ZIP 下载包；
- `stable-appcast.xml` 或 `beta-appcast.xml`；
- SHA-256 校验文件；
- 绑定源提交、版本、构建号和产物哈希的 JSON manifest。

Apple 安全时间戳、公证票据和磁盘镜像元数据会变化，因此 manifest 记录来源与哈希，但不宣称不同发行运行之间可以做到字节级复现。

`--release` 会固定开始时的干净提交，并在输出所在的文件系统中为每次构建准备独立目录。应用、ZIP、DMG、清单、校验和与 appcast 都通过验证后，脚本才替换目标产物，最后替换 appcast。已有 appcast 会复制到候选目录供生成器保留其中的历史项目。构建、签名、公证、校验或来源检查失败时，上一套产物仍可使用。最终替换遇到错误会回退已移动的文件。同一输出目录的并发操作由本地锁保护。若进程被强制终止并留下未完成替换的目录和锁，先保留其中的旧产物与候选文件，检查恢复后的完整集合，再解除锁。

`--validate` 对照已签名应用中的提交与源码状态验证发行 manifest，解包 ZIP 并只读挂载 DMG，核对两种下载包内的应用与验证目标一致。完整 direct 门禁还要求发行应用的提交对应本次检查的干净 checkout。自定义 `--output-dir` 应位于开发仓之外，或位于 Git 忽略的产物目录，避免本地交付文件使发行 checkout 变脏。

## 版本边界

[`Packaging/BuildVersion.xcconfig`](../Packaging/BuildVersion.xcconfig) 是 `MARKETING_VERSION` 和 `CURRENT_PROJECT_VERSION` 的唯一提交来源。SwiftPM-first 工程不会自动递增构建号；详细规则见 [`release-versioning.md`](release-versioning.md)。构建/启动入口由 [`script/build_and_run.sh`](../script/build_and_run.sh) 定义，本文不复制其参数清单。

本地检查不能证明某个构建号从未在更新渠道中发布，也不能替代对真实下载地址、appcast 和线上产物的发布后验证。
