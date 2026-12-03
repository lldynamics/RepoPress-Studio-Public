import Foundation

struct SettingsSearchItem: Identifiable, Hashable, Sendable {
  let id: String
  let tab: SettingsTab
  let sectionTitle: String
  let destination: SettingsDestination?
  let keywords: [String]
  let detail: String
  let systemImage: String
  let control: SettingsControl?

  var subsection: SettingsSubsection {
    control?.subsection ?? SettingsSubsection.section(forSearchItemID: id)
      ?? destination.map(SettingsSubsection.section(for:))
      ?? SettingsSubsection.defaultSection(for: tab)
  }

  init(
    id: String,
    tab: SettingsTab,
    sectionTitle: String,
    destination: SettingsDestination?,
    keywords: [String],
    detail: String,
    systemImage: String,
    control: SettingsControl? = nil
  ) {
    self.id = id
    self.tab = tab
    self.sectionTitle = sectionTitle
    self.destination = destination
    self.keywords = keywords
    self.detail = detail
    self.systemImage = systemImage
    self.control = control?.subsection.tab == tab ? control : nil
  }

  func matches(query: String) -> Bool {
    relevanceScore(for: query) != nil
  }

  func relevanceScore(for query: String) -> Int? {
    let tokens =
      query
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .split(whereSeparator: \.isWhitespace)
      .map(String.init)
    guard !tokens.isEmpty else { return nil }
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    let keywordText = keywords.joined(separator: " ")
    let combined = ([sectionTitle, detail, tab.title] + keywords).joined(separator: " ")

    var score = 0
    for token in tokens {
      guard combined.range(of: token, options: options) != nil else {
        return nil
      }
      if sectionTitle.compare(token, options: options) == .orderedSame {
        score += 120
      } else if let range = sectionTitle.range(of: token, options: options) {
        score += range.lowerBound == sectionTitle.startIndex ? 80 : 50
      } else if keywordText.range(of: token, options: options) != nil {
        score += 30
      } else if tab.title.range(of: token, options: options) != nil {
        score += 15
      } else {
        score += 10
      }
    }
    if control != nil && sectionTitle.range(of: tokens[0], options: options) != nil {
      score += 8
    }
    return score
  }
}

enum SettingsSearchIndex {
  private static func subsectionItem(
    _ subsection: SettingsSubsection,
    id: String,
    keywords: [String]
  ) -> SettingsSearchItem {
    SettingsSearchItem(
      id: id,
      tab: subsection.tab,
      sectionTitle: subsection.title,
      destination: subsection == .appearanceDefaults ? .articleDefaults : .tab(subsection.tab),
      keywords: keywords,
      detail: subsection.subtitle,
      systemImage: subsection.systemImage
    )
  }

  private static func controlItem(
    _ control: SettingsControl,
    id: String,
    title: String,
    keywords: [String],
    detail: String,
    systemImage: String
  ) -> SettingsSearchItem {
    SettingsSearchItem(
      id: id, tab: control.subsection.tab, sectionTitle: title,
      destination: .tab(control.subsection.tab), keywords: keywords,
      detail: detail, systemImage: systemImage, control: control
    )
  }

  static let allItems: [SettingsSearchItem] = [
    // 内容与路径
    SettingsSearchItem(
      id: "rules.frontMatter",
      tab: .defaultRules,
      sectionTitle: String(localized: "Front Matter 默认元数据"),
      destination: .tab(.defaultRules),
      keywords: [
        "Front Matter", "YAML", "TOML", "自定义元数据", "作者", "分类", "标签", "Header", "头信息", "frontmatter",
        "模拟", "Front Matter 预览",
      ],
      detail: String(localized: "配置新建文章时的默认作者、预设标签、预设分类和自定义键值对。"),
      systemImage: "doc.text"
    ),
    SettingsSearchItem(
      id: "rules.paths",
      tab: .defaultRules,
      sectionTitle: String(localized: "文章与图片路径规则"),
      destination: .rules(.paths),
      keywords: [
        "路径模板", "文件名", "Slug", "图片路径", "公开图片", "日期格式", "DateFormat", "assets", "static", "pattern",
        "URL 路径", "模拟发布路径", "路由模拟",
      ],
      detail: String(localized: "设置 Markdown 文件存储路径、图片资源路径与日期占位符规则。"),
      systemImage: "slider.horizontal.3"
    ),
    SettingsSearchItem(
      id: "rules.site",
      tab: .defaultRules,
      sectionTitle: String(localized: "站点引擎与基本参数"),
      destination: .tab(.defaultRules),
      keywords: [
        "站点名称", "基础 URL", "BaseURL", "默认分支", "发布引擎", "SSG", "Hugo", "Zola", "Astro", "Jekyll",
        "Hexo", "VitePress",
      ],
      detail: String(localized: "管理站点的静态生成引擎类型、网站主域名和目标 Git 分支。"),
      systemImage: "globe"
    ),
    subsectionItem(
      .rulesDiscovery,
      id: "rules.discovery",
      keywords: ["仓库发现", "扫描内容目录", "识别结构", "Discovery"]
    ),

    // 发布连接
    SettingsSearchItem(
      id: "token.repository",
      tab: .token,
      sectionTitle: String(localized: "代码仓库 Token 与访问凭据"),
      destination: .token(.repository),
      keywords: [
        "GitHub", "GitLab", "PAT", "Personal Access Token", "仓库路径", "仓库权限", "推送凭据", "钥匙串",
        "Keychain", "就绪", "健康检查", "Remote", "远端", "Git 执行策略", "发布策略", "Pull Request",
        "Merge Request",
      ],
      detail: String(localized: "管理 GitHub / GitLab 访问令牌、检查写入权限与在线连通性。"),
      systemImage: "key.horizontal"
    ),
    SettingsSearchItem(
      id: "token.deployment",
      tab: .token,
      sectionTitle: String(localized: "部署平台自动化发布"),
      destination: .token(.deployment),
      keywords: [
        "Cloudflare Pages", "Vercel", "Netlify", "GitHub Pages", "Deploy Hook", "自动化发布", "CI/CD",
        "WebHook", "Deploy",
      ],
      detail: String(localized: "配置自动化构建触发钩子与各静态托管平台的部署令牌。"),
      systemImage: "arrow.up.icloud"
    ),
    // AI 助手
    SettingsSearchItem(
      id: "ai.provider",
      tab: .ai,
      sectionTitle: String(localized: "AI 模型服务商与连接端点"),
      destination: .ai(.connection),
      keywords: [
        "Ollama", "OpenAI", "DeepSeek", "Claude", "Anthropic", "Kimi", "Moonshot",
        "GLM", "Zhipu", "Qwen", "通义千问", "Mistral", "Perplexity",
        "自定义端点", "Base URL", "模型名称", "Model", "本地大模型", "本地 AI", "provider",
      ],
      detail: String(localized: "配置云端或本地兼容 API 端点、选择对话模型并执行连通性测试。"),
      systemImage: "sparkles"
    ),
    SettingsSearchItem(
      id: "ai.credentials",
      tab: .ai,
      sectionTitle: String(localized: "API Key 钥匙串安全存储"),
      destination: .ai(.credentials),
      keywords: ["API Key", "密钥", "Keychain", "钥匙串", "凭据存储", "Session", "临时会话", "密码", "token"],
      detail: String(localized: "设置 API Key 存储在系统钥匙串、受限本地配置还是仅本次运行保留。"),
      systemImage: "lock.shield"
    ),
    subsectionItem(
      .aiSiteConnection,
      id: "ai.siteConnection",
      keywords: ["连接选择", "连接档案", "添加服务", "待配置", "站点 AI", "connection profile"]
    ),
    SettingsSearchItem(
      id: "ai.writingStyle",
      tab: .ai,
      sectionTitle: String(localized: "AI 写作风格与个性化设定"),
      destination: .ai(.writingStyle),
      keywords: ["写作风格", "System Prompt", "语气", "润色偏好", "审稿规则", "提示词", "Template", "style"],
      detail: String(localized: "自定义 AI 润色、审稿、起标题时的专属写作语调与排版习惯。"),
      systemImage: "sparkles"
    ),
    subsectionItem(
      .aiAdvanced,
      id: "ai.advanced",
      keywords: ["温度", "超时", "代理", "网络", "参数"]
    ),

    // 通用与外观
    SettingsSearchItem(
      id: "appearance.theme",
      tab: .appearance,
      sectionTitle: String(localized: "主题外观与强调色"),
      destination: .tab(.appearance),
      keywords: [
        "深色模式", "浅色模式", "Dark Mode", "Light Mode", "江南春", "主题色", "Accent Color", "外观",
        "theme", "外观模式", "强调色",
      ],
      detail: String(localized: "切换工作台深浅外观模式，选择江南春或系统强调色板。"),
      systemImage: "paintpalette"
    ),
    SettingsSearchItem(
      id: "appearance.launch",
      tab: .appearance,
      sectionTitle: String(localized: "启动与自动扫描行为"),
      destination: .tab(.appearance),
      keywords: ["启动扫描", "自动检查", "Preflight", "自动预检", "Launch", "后台检查", "菜单栏", "Menu Bar"],
      detail: String(localized: "设置启动时是否仅显示菜单栏，以及是否自动扫描 Git 仓库与内容健康状态。"),
      systemImage: "gearshape.arrow.triangle.2.circlepath"
    ),
    subsectionItem(
      .appearanceModules,
      id: "appearance.modules",
      keywords: [
        "功能模块", "模块", "隐藏", "关闭", "RSS", "资料库", "图片", "可选功能",
        "workspace modules", "hide", "disable", "optional modules",
      ]
    ),
    subsectionItem(
      .appearanceDefaults,
      id: "appearance.defaults",
      keywords: ["新文章", "默认值", "Front Matter", "全局预设"]
    ),

    SettingsSearchItem(
      id: "appearance.interfaceTextScale",
      tab: .appearance,
      sectionTitle: String(localized: "界面字号"),
      destination: .tab(.appearance),
      keywords: [
        "界面字号", "界面字体", "界面文字大小", "界面缩放", "放大界面", "工作台字号",
        "UI font size", "interface font size", "interface text size", "text scale", "larger text",
      ],
      detail: String(localized: "调整工作台界面文字；编辑器正文请在编辑设置中单独调整。"),
      systemImage: "textformat.size",
      control: .interfaceTextScale
    ),
    controlItem(
      .studioMenuBarVisible, id: "appearance.studioMenuBar",
      title: String(localized: "在菜单栏显示 RepoPress Studio"),
      keywords: ["菜单栏图标", "右上角", "状态栏", "浏览器工作台菜单", "Studio menu bar"],
      detail: String(localized: "在 macOS 屏幕右上角显示浏览器工作台与快捷速记入口。"),
      systemImage: "menubar.rectangle"
    ),
    controlItem(
      .menuOnlyAtLaunch, id: "appearance.menuOnlyLaunch",
      title: String(localized: "下次启动时仅显示菜单栏"),
      keywords: ["仅菜单栏启动", "后台驻留", "不显示主窗口", "menu bar only"],
      detail: String(localized: "启动应用时不自动弹出主窗口，需要时从菜单栏打开。"),
      systemImage: "menubar.dock.rectangle"
    ),
    SettingsSearchItem(
      id: "appearance.browserDevices",
      tab: .appearance,
      sectionTitle: String(localized: "浏览器工作台已记住设备"),
      destination: .tab(.appearance),
      keywords: ["浏览器工作台", "远程设备", "局域网设备", "撤销设备连接", "配对设备", "Tailscale"],
      detail: String(localized: "查看并撤销已授权的局域网或远程浏览器设备连接。"),
      systemImage: "laptopcomputer.and.iphone"
    ),
    SettingsSearchItem(
      id: "appearance.updates",
      tab: .appearance,
      sectionTitle: String(localized: "应用版本与软件更新"),
      destination: .tab(.appearance),
      keywords: ["检查更新", "版本号", "构建号", "关于", "Sparkle", "软件升级", "Check for Updates"],
      detail: String(localized: "查看当前应用版本信息并手动检查新版本更新。"),
      systemImage: "arrow.down.circle"
    ),
    controlItem(
      .appearanceMode, id: "appearance.mode", title: String(localized: "外观模式"),
      keywords: ["深色模式", "浅色模式", "跟随系统", "dark mode", "light mode"],
      detail: String(localized: "选择应用的主题模式。"), systemImage: "circle.lefthalf.filled"
    ),
    controlItem(
      .accentColor, id: "appearance.accent", title: String(localized: "强调色"),
      keywords: ["主题色", "高亮颜色", "accent color"],
      detail: String(localized: "选择应用中按钮、链接等高亮元素的颜色。"), systemImage: "paintpalette"
    ),

    // 编辑器
    SettingsSearchItem(
      id: "editor.typography",
      tab: .editor,
      sectionTitle: String(localized: "排版与字号行距"),
      destination: .tab(.editor),
      keywords: [
        "字号", "行距", "行高", "正文最大宽度", "编辑器宽度", "字体", "等宽字体", "Font Size", "Line Spacing",
        "typography", "正文字体", "文字与版式", "正文宽度",
      ],
      detail: String(localized: "调整 Markdown 编辑区正文字号、行距与文本舒适阅读宽度。"),
      systemImage: "text.alignleft"
    ),
    SettingsSearchItem(
      id: "editor.comfort",
      tab: .editor,
      sectionTitle: String(localized: "编辑辅助"),
      destination: .tab(.editor),
      keywords: [
        "拼写检查", "自动配对", "纸张背景", "暖纸", "Spell Check", "Automatic Pairing", "柔和纸张背景",
        "自动补全括号、引号与代码标记",
      ],
      detail: String(localized: "调整拼写检查、符号自动配对与柔和纸张背景。"),
      systemImage: "sparkles"
    ),
    SettingsSearchItem(
      id: "editor.tools",
      tab: .editor,
      sectionTitle: String(localized: "编辑器自动化"),
      destination: .tab(.editor),
      keywords: ["自动化", "实时分析", "正文诊断", "文章大纲", "实时分析正文诊断与大纲", "Analysis", "Outline"],
      detail: String(localized: "设置输入时是否自动更新正文诊断与文章大纲。"),
      systemImage: "wrench.and.screwdriver"
    ),
    SettingsSearchItem(
      id: "editor.liveBlockPreviews",
      tab: .editor,
      sectionTitle: String(localized: "局部渲染预览"),
      destination: .tab(.editor),
      keywords: [
        "局部渲染预览", "局部预览", "块预览", "表格预览", "图表预览", "公式预览", "代码摘要",
        "live block preview", "block rendering", "table preview", "diagram preview", "math preview",
      ],
      detail: String(localized: "离开表格、图表或公式后显示预览，点击即可编辑源码；短代码仅显示摘要。"),
      systemImage: "eye",
      control: .editorLiveBlockPreviews
    ),
    controlItem(
      .editorBodyFont, id: "editor.bodyFont", title: String(localized: "正文字体"),
      keywords: ["编辑器字体", "衬线", "等宽", "editor font"],
      detail: String(localized: "这些值会应用到所有文章的编辑器。"), systemImage: "textformat"
    ),
    controlItem(
      .editorFontSize, id: "editor.fontSize", title: String(localized: "字号"),
      keywords: ["编辑器字号", "正文大小", "editor font size"],
      detail: String(localized: "这些值会应用到所有文章的编辑器。"), systemImage: "textformat.size"
    ),
    controlItem(
      .editorLineSpacing, id: "editor.lineSpacing", title: String(localized: "行距"),
      keywords: ["编辑器行距", "行高", "line spacing"],
      detail: String(localized: "这些值会应用到所有文章的编辑器。"), systemImage: "text.alignleft"
    ),
    controlItem(
      .editorBodyWidth, id: "editor.bodyWidth", title: String(localized: "正文宽度"),
      keywords: ["编辑器宽度", "正文最大宽度", "content width"],
      detail: String(localized: "这些值会应用到所有文章的编辑器。"), systemImage: "arrow.left.and.right"
    ),
    controlItem(
      .editorSpellCheck, id: "editor.spellCheck", title: String(localized: "拼写检查"),
      keywords: ["拼写", "spell check"],
      detail: String(localized: "在编辑器中使用 macOS 的连续拼写检查。"), systemImage: "checkmark.abc"
    ),
    controlItem(
      .editorWarmPaperBackground, id: "editor.warmPaperBackground",
      title: String(localized: "柔和纸张背景"),
      keywords: ["暖纸", "纸张背景", "warm paper"],
      detail: String(localized: "为编辑器使用自适应的暖白或暖黑背景。"), systemImage: "sun.max"
    ),
    controlItem(
      .editorAutomaticPairing, id: "editor.automaticPairing",
      title: String(localized: "自动补全括号、引号与代码标记"),
      keywords: ["自动配对", "括号补全", "引号补全", "automatic pairing"],
      detail: String(localized: "输入左侧符号时自动补全右侧符号；可随时撤销。"),
      systemImage: "curlybraces"
    ),
    controlItem(
      .editorRealtimeAnalysis, id: "editor.realtimeAnalysis",
      title: String(localized: "实时分析正文诊断与大纲"),
      keywords: ["实时分析", "正文诊断", "文章大纲", "realtime analysis"],
      detail: String(localized: "输入正文时自动更新诊断和文章大纲；关闭后仍可手动打开并分析。"),
      systemImage: "text.magnifyingglass"
    ),

    // RSS 阅读
    SettingsSearchItem(
      id: "rss.storage",
      tab: .rss,
      sectionTitle: String(localized: "RSS 离线缓存与全文提取"),
      destination: .tab(.rss),
      keywords: ["离线阅读", "自动提取全文", "Readability", "远程图片", "图片离线", "本地缓存", "Offline", "抓取全文"],
      detail: String(localized: "控制刷新时是否自动提取截断正文以及文章图片的离线缓存。"),
      systemImage: "arrow.down.doc"
    ),
    SettingsSearchItem(
      id: "rss.opml",
      tab: .rss,
      sectionTitle: String(localized: "OPML 订阅导入与备份"),
      destination: .tab(.rss),
      keywords: ["OPML", "导入订阅", "导出订阅", "备份订阅", "Feed 列表", "Inoreader", "Feedly", "RSS 导入"],
      detail: String(localized: "导入外部阅读器的 OPML 订阅列表或导出本机所有订阅源备份。"),
      systemImage: "arrow.left.arrow.right"
    ),
    SettingsSearchItem(
      id: "rss.translation",
      tab: .rss,
      sectionTitle: String(localized: "RSS 自动翻译偏好"),
      destination: .tab(.rss),
      keywords: ["自动翻译", "翻译语言", "英文翻译", "中文翻译", "Translation", "Translate"],
      detail: String(localized: "设置外语 RSS 文章的自动翻译和翻译引擎。"),
      systemImage: "translate"
    ),
    SettingsSearchItem(
      id: "rss.maintenance",
      tab: .rss,
      sectionTitle: String(localized: "历史文章保留与清理"),
      destination: .tab(.rss),
      keywords: ["保留天数", "已读清理", "历史文章", "定时清理", "清理缓存", "Prune", "Retention"],
      detail: String(localized: "设置已读文章的自动清理周期与数据库空间压缩。"),
      systemImage: "trash"
    ),
    SettingsSearchItem(
      id: "rss.governance",
      tab: .rss,
      sectionTitle: String(localized: "跨源去重、VIP 通知与自动化规则"),
      destination: .tab(.rss),
      keywords: [
        "去重", "重复链接", "VIP", "通知", "菜单栏", "MenuBar", "自动化规则", "智能视图", "deduplication", "rules",
      ],
      detail: String(localized: "管理跨订阅重复链接去重、VIP 通知、菜单栏速览与 RSS 自动化规则。"),
      systemImage: "gearshape.2"
    ),
    subsectionItem(
      .rssRefresh,
      id: "rss.refresh",
      keywords: ["刷新频率", "后台刷新", "缓存", "Refresh"]
    ),
    controlItem(
      .rssBackgroundRefresh, id: "rss.backgroundRefresh",
      title: String(localized: "后台自动刷新 RSS"),
      keywords: ["RSS 自动刷新", "后台刷新", "RSS refresh"],
      detail: String(localized: "关闭后会停止自动刷新计时器和失败订阅重试计时器；手动刷新仍可使用。"),
      systemImage: "arrow.clockwise"
    ),
    controlItem(
      .rssMarkReadAtEnd, id: "rss.markReadAtEnd",
      title: String(localized: "读到文章末尾时自动标记为已读"),
      keywords: ["自动已读", "滚动到底部已读", "阅读进度", "mark read"],
      detail: String(localized: "滚动阅读至文章底部时自动标为已读。"),
      systemImage: "checkmark.circle"
    ),
    controlItem(
      .rssPrivateNetwork, id: "rss.privateNetwork",
      title: String(localized: "允许访问内网 RSS"),
      keywords: ["内网", "局域网 RSS", "本地订阅", "localhost", "private network"],
      detail: String(localized: "默认只允许公网地址，仅在订阅位于本机或局域网时开启。"),
      systemImage: "network"
    ),
    controlItem(
      .rssAutomaticPruning, id: "rss.automaticPruning",
      title: String(localized: "启用自动清理"),
      keywords: ["自动清理", "已读清理", "RSS retention", "automatic pruning"],
      detail: String(localized: "只会清理超过保留期限、已读、未加入稍后阅读且没有高亮的文章；稍后阅读文章和批注不会被误删。"),
      systemImage: "trash"
    ),

    // 通用与外观中的内容遮挡
    controlItem(
      .privacyMasking, id: "privacy.maskingToggle",
      title: String(localized: "遮挡私密文章内容和路径（标题仍显示）"),
      keywords: ["遮挡", "隐私遮挡", "私密文章", "路径隐藏", "隐藏路径", "正文隐藏", "预览保护", "private content masking"],
      detail: String(localized: "开启后，列表、搜索和概览中的私密内容与路径会被遮挡；标题仍显示，此设置不加密本地数据。"),
      systemImage: "hand.raised"
    ),

    // 数据与备份
    SettingsSearchItem(
      id: "data.storage",
      tab: .dataManagement,
      sectionTitle: String(localized: "存储管理"),
      destination: .tab(.dataManagement),
      keywords: [
        "存储占用", "数据文件夹", "清理资料库", "存储位置", "Storage", "data folder",
      ],
      detail: String(localized: "查看空间占用，清理资料库数据，或更改存储位置。"),
      systemImage: "photo.stack"
    ),
    SettingsSearchItem(
      id: "data.drafts",
      tab: .dataManagement,
      sectionTitle: String(localized: "草稿版本历史与回收站"),
      destination: .data(.drafts),
      keywords: ["草稿生命周期", "版本快照", "版本历史", "自动保存版本", "回收站", "永久删除", "恢复草稿", "Versions", "Trash"],
      detail: String(localized: "管理本地草稿的历史版本保留数量、回收站与废纸篓恢复。"),
      systemImage: "clock.arrow.circlepath"
    ),
    SettingsSearchItem(
      id: "data.backup",
      tab: .dataManagement,
      sectionTitle: String(localized: "工作区完整备份与恢复"),
      destination: .data(.backup),
      keywords: [
        "工作区备份", "导出备份", "恢复工作区", "立即备份", "自动备份", "保存位置", "资料库备份", "RSS 备份", "iCloud", "灾备",
        "Backup", "Restore",
      ],
      detail: String(localized: "立即创建完整备份、预览恢复，或设置自动备份及保存位置。"),
      systemImage: "archivebox"
    ),
    SettingsSearchItem(
      id: "data.migration",
      tab: .dataManagement,
      sectionTitle: String(localized: "内容迁移与跨端交换"),
      destination: .data(.migration),
      keywords: [
        "内容迁移", "WordPress 导入", "Ghost 导入", "Notion 导入", "Hexo 迁移", "Markdown 批量迁移", "Migration",
        "Import", "跨端交换", "导出交换文件", "导入交换文件", "rpworkspaceexchange",
      ],
      detail: String(localized: "导入外部站点内容，或交换 iPhone、iPad 与 Mac 的站点配置、草稿和附件。"),
      systemImage: "arrow.triangle.2.circlepath.doc.on.clipboard"
    ),
  ]

  static func search(query: String) -> [SettingsSearchItem] {
    let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalized.isEmpty else { return [] }
    return allItems.enumerated()
      .compactMap { index, item -> (index: Int, score: Int, item: SettingsSearchItem)? in
        guard let score = item.relevanceScore(for: normalized) else { return nil }
        return (index, score, item)
      }
      .sorted { lhs, rhs in
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        return lhs.index < rhs.index
      }
      .map(\.item)
  }

}
