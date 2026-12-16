# RepoPress NAS 版

文章、图片、草稿和资料库保存在 NAS 上。Mac、手机和平板分别配对后，就能使用浏览器写作、预览、管理图片、整理资料和阅读 RSS。安装包内含工作台程序和网页。首次启动由 Container Station 拉取 Compose 指定的官方 Node 镜像，NAS 无需编译源码。

## 新装到威联通

1. 在 File Station 的 `Container` 共享文件夹中解压安装包，确认 `/share/Container/repopress-nas/app/Sources` 存在。如果使用其他共享文件夹，同步修改 `compose.yaml` 中四个挂载的 `source` 路径。使用全新的安装目录。挂载路径缺失时，Compose 会报告错误，便于发现拼错的目录或离线的数据卷。
2. 在解压目录里将 `workbench.example.json` 复制为 `workbench.json`，新建 `site` 和 `data` 两个文件夹。给容器使用的普通账户授予这两个目录的读写权限，授予 `app` 和配置文件读取权限。模板使用 UID/GID `1000:1000`。如果共享文件夹使用其他专用账户，请将 `user` 改为它的数字 UID 和 GID。站点名可在 `workbench.json` 的 `sites[0].name` 修改。
3. 在 [compose.yaml](compose.yaml) 中把两处 `192.0.2.1` 替换成 NAS 的实际局域网 IPv4 地址。默认宿主端口是 `18462`，可以和使用 `18461` 的试用工作台并行。若端口已占用，同时修改访问地址和端口映射中的宿主端口，保留容器端口 `18461`。
4. 在 Container Station 的「应用程序」中新建应用，命名为 `repopress-nas`，粘贴修改后的 Compose 内容并启动。也可以在安装目录运行 `docker compose up -d`。等健康状态变为 healthy。
5. 在该容器的终端里运行下面的命令，将输出的一次性链接直接打开在需要配对的浏览器中，或直接用手机相机扫描终端打印的二维码（如不需要二维码可加 `--no-qr`）。在 iOS 主屏幕 PWA 模式下，也可直接把完整配对链接粘贴进配对码输入框，页面会自动提取配对码。每台设备分别生成一次，在自己的设备上可选「记住此设备」。日常使用时将链接中 `#code=` 之前的地址加入书签或添加到主屏幕。

```sh
node /opt/repopress/Sources/RepoPressWorkbenchServer/main.mjs pair --data-dir /data
```

打开文章后，顶部应显示「已连接 NAS」。建议先从 Mac 浏览器保存一行文字，再关掉 Mac，用手机在同一篇文章里续写并刷新读回。两台设备修改同一旧版本时，先比较差异再保存。

## 从 Mac 桌面转到 NAS

| 日常工作 | NAS 上的用法 | 与 Mac 桌面的差距 |
| --- | --- | --- |
| 写作与图片 | 在浏览器编辑 Markdown、实时预览（含脚注、双链、`[!LETTER]` 与 `<details>`）、中英文排版、文档诊断、双向链接、版本历史局部恢复、取消发布/删除入链预警、Slug 改名自动写入 `aliases` 重定向并联动更新站内引用、公众号/知乎富文本一键复制、写作日历与 90/180/365 天写作统计热力图（含连续写作天数与字数目标达标统计）、自定义模板与 `/` 片段、正则批量替换回滚、批量标签维护、独立 HTML 导出；图片区支持上传自动转 WebP、已有图片转 WebP 并重写引用、缩放、16:9 裁剪、静态 SVG 优化、EXIF/GPS 体检与清除及图片回收站。 | Mac 原生窗口、系统共享菜单与快捷指令仍在桌面端；浏览器端采用轻量无依赖编辑框而非桌面端富组件。 |
| 资料库 | 支持 PDF（含页码与扫描件 OCR 回退）、DOCX/EPUB（含标题与元数据）、HTML（Readability）、RTF、MHTML、BibTeX/RIS、图片原图保存与 OCR；支持归档笔记、笔记附件上传/下载、语音速记转写（Whisper）、Web 端 `.rpnotes.zip` 导入导出与 FTS+向量混合 RRF 语义检索。 | 向量检索与 OCR/PDF/Word/EPUB/语音转写依赖容器侧工具与模型镜像；iCloud 云同步与零依赖 Apple Vision OCR 仅桌面端提供。 |
| 文章 AI 对话 | 支持流式对话、结构化改写建议、多模态图片附件、站点写作风格注入、自定义提示词、一键测试 AI 连接、AI 批量维护（批量补全摘要/推荐标签/SEO 元数据，以及只读的术语一致性与站内互链建议审查，预览确认并自动备份）、30 天 Token 用量统计、云端出站敏感凭据自动脱敏及私密文章（`private: true`）云端阻断，按文章最多保留 8 份服务器对话副本。 | Mac 与 NAS 各自保存对话与用量记录；API Key 仅由管理员在宿主机 `workbench.json` 配置（浏览器不可读写）。 |
| RSS 与翻译 | 支持 RSS/Atom/JSON Feed、网址自动发现订阅、嵌套 OPML 导入与凭据脱敏导出、自定义智能视图管理、布尔全文搜索、自动化过滤规则、SSRF 安全的图片代理缓存、阅读/播客进度持久化、多色高亮与导出、AI 摘要/简报、Web Speech 语音朗读、Miniflux/FreshRSS 外部同步、定时刷新、本地翻译及播客多格式/直链转写。 | 浏览器 TTS 依赖设备系统语音；本地翻译和 Whisper 转写依赖增强镜像及可选模型容器。 |
| 发布与备份 | 自动识别 12 类静态站点，支持内容迁移（含 Markdown ZIP 与重定向表 CSV）、跨设备工作区交换包（`.rpworkspaceexchange` v1–v3 校验对比与非破坏性导入、v2 导出互通 Mac/iOS）、站点体检（含 `.git/config` 安全检查、按内容指纹忽略非安全类体检项与 SSRF 安全外链死链巡检）、浏览器设备与会话管理（HTTPS 下在线吊销其他设备）、Git 分支切换与安全拉取（FF-only/Rebase）、提交日志与 Diff、单篇/全站推送、部署核验与回滚、存储占用明细、持久化操作日志、在线 SQLite 快照备份（`.zip`）与宿主机 `backupSchedule` 定时自动快照轮转。 | 站点构建、Git 推送与在线吊销其他设备在明文局域网 HTTP 下强制降级禁用，需配置 HTTPS 与宿主机权限后启用；在线备份不含宿主机密钥，完整冷备仍需同时保留 `site/` 与配置。 |

## 收集、检索与本地处理

用「文档诊断」定位文章中的问题行。应用一键修复后会按新正文重新诊断。导出独立 HTML 或打印时会带上可读取的本地文章图片。批量正则替换先列出命中内容。确认后可以整批撤销。如有文章已被其他设备修改，撤销会保留当前各篇内容，便于先核对冲突。

- **收集笔记与快捷入口**。已配对浏览器打开工作台地址下的 `/capture`，可加入书签或设成系统快捷指令的“打开 URL”。可选片段参数形如 `/capture#title=标题&text=摘录&url=原文地址`，分别对值做 URL 编码。支持选择「剪藏网页正文」或「保存为纯笔记」、指定目标文件夹与标签、使用「语音速记」录音并由 NAS 本地 Whisper 转写，离线时自动暂存到本地收集队列并在恢复联网后同步。支持 Web Share Target 的浏览器可将已安装工作台作为文字、链接和文件（图片/PDF/文档）分享目标；工作台内置轻量 Service Worker 缓存静态前端壳，断网打开主屏幕图标仍可进入本地草稿与离线收集队列。NAS 存储和备份这份笔记，无需 Mac 在线。
- **手机与平板适配**。手机端（≤650 px）底部固定五区导航栏在弹出软键盘时自动收起，并贴合软键盘上方展示横向可滑动格式条（含标题、缩进/反缩进、上下移词行、可视化插入 Markdown 块面板与一键 AI）；可视化插块支持手机端底部抽屉快速插入表格、代码块、提示框、自动编号脚注及折叠详情；资料库与 RSS 阅读侧栏提供「离线阅读缓存」（IndexedDB 最多保留 80 篇，支持一键离线缓存当前列表、断网查看缓存并暂存已读/收藏状态，退出配对自动清空）；手机拍照或相册大图超过 6 MiB（AI 附图超过 4 MiB 或 HEIC）时优先在浏览器端自动缩图压缩；阅读播客支持系统锁屏/控制中心播控（Media Session）与可折叠迷你播客条；文章字数目标同步保存在 NAS 数据库。
- **逐订阅刷新**。开启全局定时刷新后，打开订阅的「编辑订阅」，填 0 跟随全局、-1 暂停，或填写 5–1440 分钟。服务每五分钟检查到期订阅。手动刷新独立可用。
- **图片识字**。在解压目录运行 `docker build -t repopress-nas-tools:local - < Dockerfile.local-tools`，将 Compose 的服务镜像改成 `repopress-nas-tools:local` 并重新创建容器。这个构建通过标准输入读取镜像配方，站点和数据目录不会成为构建上下文。导入图片时默认识别英文和简体中文。可在配置的 `tools.ocrLanguages` 更换已安装的语言组合。
- **语义检索**。在工作台网络命名空间内运行本地 OpenAI 兼容的向量模型服务，例如同一 Compose 应用中使用 `network_mode: "service:repopress-nas"` 的模型容器。在 `workbench.json` 的 `tools` 内配置 `embeddingURL`（如 `http://127.0.0.1:8081/v1/embeddings`）与 `embeddingModel`（服务中已安装的模型名）。重启后在资料库搜索选项选择「本地模型语义检索」。每次查询最多为 12 条新增或变更资料生成索引，页面提示时可继续搜索。索引使用标题、标签及正文前 3000 字，向量随数据库备份。替换模型权重时请使用新的模型名。
- **本地翻译**。在同一网络命名空间提供已安装语言包的 LibreTranslate 服务。将 `tools.translationURL` 设为其回环地址，例如 `http://127.0.0.1:5000/translate`，重启后在订阅阅读工具选择「NAS 本地翻译」。目标语言以本机已安装的语言包为准。
- **音频转写**。上述增强镜像已包含 `ffmpeg`、whisper.cpp 及约 148 MB 的多语言 base 模型，将 `tools.whisperModel` 设为 `/opt/models/whisper-base.bin` 即可启用。也支持只读挂载自己的模型，或用 `tools.whisperCLI` 指定可执行文件。重启后打开带音频的订阅文章，既可直接由 NAS 下载播客直链自动转码转写，也可上传本地 WAV/MP3/M4A/OGG/FLAC（最多 6 MiB）生成带时间戳的文字。模型和引擎均由管理员安装。

### 同机部署模型服务

随包的 [compose.models.yaml](compose.models.yaml) 提供可选的 Ollama 和 LibreTranslate 服务，两者都只监听工作台容器的回环地址。先完成基础版安装，再在同一项目目录执行以下命令。首次需要网络下载镜像、向量模型和翻译语言包，向量模型保存在独立 Docker 卷中。翻译语言包由翻译容器管理，重建该容器可能需要重新下载。只需要其中一项时可只启动对应服务。

```sh
docker compose -f compose.yaml -f compose.models.yaml up -d embeddings translation
docker compose -f compose.yaml -f compose.models.yaml exec embeddings ollama pull bge-m3
```

在原有 `workbench.json` 合并需要的配置后重启工作台。两项服务与工作台共享网络命名空间；以后重建主容器时，请用同一组 Compose 文件一起重建模型容器。下面的语音模型路径对应增强镜像。

```json
"tools": {
  "embeddingURL": "http://127.0.0.1:11434/v1/embeddings",
  "embeddingModel": "bge-m3",
  "translationURL": "http://127.0.0.1:5000/translate",
  "whisperModel": "/opt/models/whisper-base.bin"
}
```

### 外部 RSS 同步

管理员在宿主机 `workbench.json` 顶层配置 `readingExternalSync`。将 `provider` 设为 `miniflux` 或 `freshrss`，`baseURL` 填可访问的公网 HTTPS 服务根地址，`tokenEnv` 填容器环境变量名。也可用 `tokenFile` 指向只读挂载的凭据文件。重启后在阅读区执行外部同步，浏览器无需输入令牌。FreshRSS 使用 Google Reader 兼容 API 的授权令牌。

默认同步会拉取订阅、文章及远端阅读状态。要让 NAS 上的已读与收藏操作也写回该账户，在同一段配置中加上 `"pushStates": true`。积压较多时，按界面提示再次同步，服务从已保存的位置继续。

## HTTPS 与发布

默认模板用于可信局域网试写，HTTP 会明文传输正文与配对凭据。正式写作可使用 NAS 的 HTTPS 反向代理。在 Compose 中将端口映射改为 `127.0.0.1:18462:18461`，将 `--origin` 的值改为浏览器使用的完整 HTTPS 地址，并移除 `--allow-plain-lan-http`。在 NAS 宿主机的反代中转发到 `http://127.0.0.1:18462`，保留浏览器的 Host（含非默认端口），允许实时事件流。重新创建应用后，使用新地址重新配对。

默认站点用于写作，Git 推送和构建预检均关闭。需要发布时，将自己的站点仓库挂载到 `/site`，配置该仓库专用的凭据，在站点配置的 `capabilities` 中启用相应权限。已有站点首次接入时使用副本。PDF 正文提取、HEIC 转换、构建预检分别需要容器内具备 `pdftotext`、`magick` 或 `ffmpeg`、对应静态站点生成器。可选 AI 连接由管理员配置。

在站点配置设置 `sites[].deploymentReceiptURL` 可开启「重新检查部署」。部署流程需在生产版本上线时一同发布一个公网 HTTPS JSON，例如 `{"commit":"完整 Git 提交哈希"}`。工作台按该文件核对发布记录，并显示最近核对时间。若要撤销本版工作台新建的发布提交，在发布历史中选择「创建本地回滚提交」。需要全站发布权限、干净工作树、原分支仍指向那次提交。回滚后通过全站发布清单复核并推送。旧记录、初始提交、合并提交及仅推送已有提交的记录不提供回滚。

明文局域网连接可以查看提交和差异。分支切换、安全拉取、冲突暂存、继续或中止合并与变基、发布回滚和跨站切换都需要安全连接。构建命令及权限的修改在宿主机配置中完成。

## 状态、备份和升级

管理员可在 `workbench.json` 顶层显式设置 `"allowWorkspaceBackup": true`，重启服务后，已配对用户可在 HTTPS 或本机回环连接下确认下载所有站点的数据库；另可配置 `"backupSchedule": { "enabled": true, "intervalHours": 24, "maxRetained": 7 }` 启用后台定时本地 SQLite 快照并自动按保留份数轮转，在站点「存储占用与备份」页可查看、手动触发或下载历史快照。默认 LAN HTTP 部署请使用完整冷备。在线备份在受保护的数据卷创建临时快照，导出后自动清理。解压后用 `sha256sum workbench.db` 对照 `manifest.json` 的摘要。快照含所有站点的工作台数据及私人笔记，排除了设备授权、待发布计划和宿主机配置。需要恢复站点 Markdown、媒体或容器配置时，使用下面的完整冷备。

- **检查运行状态**。在容器终端用 `node /opt/repopress/Sources/RepoPressWorkbenchServer/main.mjs status --data-dir /data` 查看当前站点、允许访问的地址、站点卷与数据卷的可用空间。追加 `--json` 可供监控读取。两条路径可能位于同一存储池，可用容量按各路径展示。
- **备份**。让浏览器保存完毕，停止工作台应用，并暂停其他程序对站点的写入。将 `site/`、`data/`、`workbench.json` 和实际使用的 Compose 配置一起复制到备份位置，再启动应用。保留与备份对应的安装包；可另存一份到 NAS 之外。备份包含私人文章及设备授权记录，请限制访问。
- **恢复演练**。把这组备份放入另一个目录，用对应版本的 `app/`、不同的应用名和空闲端口启动。将所有挂载改为恢复目录，调整访问地址，再检查站点文章、图片、草稿和笔记。在副本上保存一篇测试稿，重建容器后重新打开。
- **升级**。先完成备份，将新版解压到临时目录。停止旧应用，将旧 `app/` 单独保留，再将新 `app/` 放入安装目录。核对新版 Compose 的镜像和启动参数，沿用自己的地址、挂载路径、配置和站点 ID，再重建容器。需要回退时，使用上一个安装包和升级前的整套备份。

安装程序只需读 `app/`。文章和图片在 `site/`，资料库、工作台草稿及版本记录在 `data/`。将这两个目录放在 NAS 本机存储卷上，并限制 `data/` 的共享权限。首次新装会创建独立工作区。迁移已有试用站时，先在旧容器用 `status --json`（配合原有的 `--config` 或 `--data-dir`）记下 `activeSiteID`，然后停机复制原站点和数据目录，在新配置中沿用原来的站点 ID、内容目录及元数据格式。验证通过后再切换日常使用地址。
