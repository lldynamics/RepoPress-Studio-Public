# RepoPress Share Extension

该 target 将 macOS Share Sheet 收到的 HTTPS 网页链接、RSS / Atom 订阅链接、文本，以及 PDF、Markdown、文本、HTML 或图片文件通过轻量可交互速存卡片（支持修改标题、添加标签、选择资料库目录、补充一句批注，以及取消尚未完成的暂存）放入 App Group 收件箱。它不直接改写资料库；宿主应用在启动、激活或收到 `com.jinfang.repopress.intake.ready` 分布式通知后负责验证并导入。成功状态仅表示已交给 RepoPress、等待导入；如主应用没有运行，用户打开 RepoPress 后会继续处理。

## 暂存契约

扩展在 `3H8UVVUCP3.com.jinfang.repopress.intake/Inbox` 下为每项内容建立 `.<UUID>.pending`，写入文件和 `manifest.json` 后再原子移动为 `<UUID>`。主应用应忽略隐藏目录，只处理已完成的目录。取消会停止后续条目并清理尚未交付的临时附件；已经原子交付到收件箱的条目不会回滚。主应用同时在 App Group 根目录同步只读目录快照 `LibraryFolders.json`（上限 256 KiB），供速存卡片离线展示可选资料库目录。

分享笔记的条目 UUID 同时用于笔记和速存批注。宿主在正文、所需目录和批注均已保存后移除该条目。中断后使用相同 UUID 补齐缺项，保留已保存的正文修订与已有目录。遇到内容冲突、目标目录缺失或写入失败时，保留收件箱条目以供处理和重试。

分享网页或文件时，宿主会将带批注的收件箱条目与本次导入的资料和修订一起登记。批注写入失败时，资料已经入库，原批注留在收件箱供重试。下次处理同一条目时，宿主依据登记的修订补存批注，成功后再移除暂存项。重试保留作者后来编辑的正文，同一条目最多生成一条速存批注。

`manifest.json` 固定包含 `version: 1`、`kind`（`webURL`、`rssSubscription`、`file` 或 `note`）及 ISO 8601 `createdAt`。网页与订阅使用 `url` 和可选 `title`；笔记使用 `text` 和可选 `title`；文件使用用户可读的 `fileName`、实际暂存文件名 `storedFileName` 与可选自定义 `title`。普通资料条目可选附带 `tags`（字符串数组）、目录定位字段（`folderID`、`folderName` 或 `unfiled`）及 `annotation`（速存批注）。订阅只使用标题与目录名，不支持标签、批注及未归档选项；纯订阅分享禁用这些控件，混合分享明确说明这些选项仅应用于其他资料，并在生成订阅清单前剔除不支持字段。普通文件保存在同一目录的 `payload.<ext>`，上限为 50 MiB；图片仅接受 JPEG、PNG、HEIC、HEIF 和 WebP，且上限为 25 MiB；笔记 UTF-8 内容上限为 1 MiB。超限内容在暂存前拒绝。

## 集成

将 `RepoPressShareExtension.appex` 嵌入主应用的 `Contents/PlugIns/`，并让主应用和扩展的签名 profile 都包含 App Group `3H8UVVUCP3.com.jinfang.repopress.intake`。宿主负责在启动和激活时扫描 `Inbox`，以覆盖扩展运行时宿主未启动的情况。

扩展的界面与自定义错误使用自身 bundle 内的 `Localizable.xcstrings`，支持既有的简体中文和英文；不依赖分享来源应用的 `Bundle.main`。译文统一维护在 `script/ui_localization_translations.json`，由现有同步器生成资源。未匹配到支持语言时按开发语言简体中文回退；缺失键返回源文案。只验证扩展本地化可运行 `./script/check_release_gate.sh --check share-extension-localization --check localization-tests`，不构建或启动主应用。此检查与合成 Foundation 回归不证明真实 Share Sheet 的界面排版；实际分享、部分失败及系统语言切换仍需原生验收。

无签名构建：

```bash
xcodebuild -project ShareExtension/RepoPressShareExtension.xcodeproj -scheme RepoPressShareExtension -configuration Debug -derivedDataPath ShareExtension/.DerivedData CODE_SIGNING_ALLOWED=NO build
```

Debug 产物位于 `ShareExtension/.DerivedData/Build/Products/Debug/RepoPressShareExtension.appex`。
