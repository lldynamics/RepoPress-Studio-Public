import Foundation
import PublishingBackupCore
import PublishingWorkbenchCore

extension WorkspaceBackupComponent {
  var workbenchDisplayNameSemanticKey: String {
    switch self {
    case .workbenchState: "display.workspace-backup-component.workbench-state"
    case .draftAttachments: "display.workspace-backup-component.draft-attachments"
    case .knowledgeLibrary: "display.workspace-backup-component.knowledge-library"
    case .rssReader: "display.workspace-backup-component.rss-reader"
    case .operationHistory: "display.workspace-backup-component.operation-history"
    }
  }

  var fallbackDisplayName: String { rawValue }
}

extension WorkspaceBackupFrequency {
  var workbenchDisplayNameSemanticKey: String {
    switch self {
    case .off: "display.workspace-backup-frequency.off"
    case .daily: "display.workspace-backup-frequency.daily"
    case .weekly: "display.workspace-backup-frequency.weekly"
    }
  }

  var fallbackDisplayName: String { displayName }
}

extension SiteKind {
  var workbenchDisplayNameSemanticKey: String {
    switch self {
    case .zola: "display.site-kind.zola"
    case .jinfang: "display.site-kind.jinfang"
    case .astro: "display.site-kind.astro"
    case .hugo: "display.site-kind.hugo"
    case .vitePress: "display.site-kind.vitepress"
    case .nextJS: "display.site-kind.nextjs"
    case .quartz: "display.site-kind.quartz"
    case .foam: "display.site-kind.foam"
    case .hexo: "display.site-kind.hexo"
    case .jekyll: "display.site-kind.jekyll"
    case .docusaurus: "display.site-kind.docusaurus"
    case .mkDocs: "display.site-kind.mkdocs"
    }
  }

  var fallbackDisplayName: String {
    switch self {
    case .zola: "Zola"
    case .jinfang: "锦方站点"
    case .astro: "Astro"
    case .hugo: "Hugo"
    case .vitePress: "VitePress"
    case .nextJS: "Next.js (Contentlayer / Velite)"
    case .quartz: "Quartz"
    case .foam: "Foam"
    case .hexo: "Hexo"
    case .jekyll: "Jekyll"
    case .docusaurus: "Docusaurus"
    case .mkDocs: "MkDocs"
    }
  }
}

extension MarkdownFrontMatterEditingIssue {
  var workbenchMessage: String {
    switch self {
    case .invalidDelimiter:
      return String(localized: "起止分隔符缺失或与当前站点的 Front Matter 格式不匹配。")
    case .concurrentBodyChange:
      return String(localized: "另一窗口已修改正文；恢复原文仍保留，未覆盖另一窗口的内容。")
    case .malformedLine(let line):
      return String(localized: "第 \(line) 行不是有效的键值格式。")
    case .missingDate:
      return String(localized: "缺少必需的 date 字段。")
    case .invalidDate:
      return String(localized: "date 字段不是有效日期。")
    case .invalidDraftFlag:
      return String(localized: "draft 字段必须使用有效的布尔值。")
    case .invalidVisibility:
      return String(localized: "visibility 字段不是受支持的可见性值。")
    }
  }
}

extension FrontMatterStyle {
  var workbenchDisplayNameSemanticKey: String {
    switch self {
    case .yaml: "display.front-matter-style.yaml"
    case .toml: "display.front-matter-style.toml"
    }
  }

  var fallbackDisplayName: String {
    switch self {
    case .yaml: "YAML"
    case .toml: "TOML"
    }
  }
}

extension SiteSlugValidationRule {
  var workbenchDisplayNameSemanticKey: String {
    switch self {
    case .lowercaseKebab: "display.site-slug-validation-rule.lowercase-kebab"
    case .relaxed: "display.site-slug-validation-rule.relaxed"
    case .disabled: "display.site-slug-validation-rule.disabled"
    }
  }

  var fallbackDisplayName: String {
    switch self {
    case .lowercaseKebab: "Lowercase/CJK Hyphenated"
    case .relaxed: "Relaxed Alphanumeric/CJK"
    case .disabled: "Non-empty Only"
    }
  }
}

extension RepositoryProvider {
  var workbenchDisplayNameSemanticKey: String {
    switch self {
    case .github: "display.repository-provider.github"
    case .gitlab: "display.repository-provider.gitlab"
    }
  }

  var fallbackDisplayName: String {
    switch self {
    case .github: "GitHub"
    case .gitlab: "GitLab"
    }
  }
}

extension RepositoryPublishStrategy {
  var workbenchDisplayNameSemanticKey: String {
    switch self {
    case .direct: "display.repository-publish-strategy.direct"
    case .reviewRequest: "display.repository-publish-strategy.review-request"
    }
  }

  var fallbackDisplayName: String {
    switch self {
    case .direct: "Direct Commit"
    case .reviewRequest: "Branch + Pull Request"
    }
  }
}

extension SiteProfilePurpose {
  var workbenchDisplayNameSemanticKey: String {
    switch self {
    case .publishing: "display.site-profile-purpose.publishing"
    case .repositoryBackup: "display.site-profile-purpose.repository-backup"
    case .generalDraftBackup: "display.site-profile-purpose.general-draft-backup"
    }
  }

  var fallbackDisplayName: String {
    switch self {
    case .publishing: "Publishing Workspace"
    case .repositoryBackup: "Repository Backup"
    case .generalDraftBackup: "Draft Library"
    }
  }
}

extension AIProviderPreset {
  var workbenchDisplayNameSemanticKey: String {
    switch self {
    case .codexAppServer: "display.ai-provider-preset.retired-account"
    case .openAICompatible: "display.ai-provider-preset.openai-compatible"
    case .deepSeek: "display.ai-provider-preset.deepseek"
    case .anthropic: "display.ai-provider-preset.anthropic"
    case .gemini: "display.ai-provider-preset.gemini"
    case .siliconFlow: "display.ai-provider-preset.siliconflow"
    case .moonshot: "display.ai-provider-preset.moonshot"
    case .zhipu: "display.ai-provider-preset.zhipu"
    case .openRouter: "display.ai-provider-preset.openrouter"
    case .local: "display.ai-provider-preset.local"
    case .custom: "display.ai-provider-preset.custom"
    }
  }

  var fallbackDisplayName: String {
    switch self {
    case .codexAppServer: "Retired account connection"
    case .openAICompatible: displayName
    case .deepSeek: "DeepSeek"
    case .anthropic: "Anthropic (Claude)"
    case .gemini: "Google Gemini"
    case .siliconFlow: "SiliconFlow (硅基流动)"
    case .moonshot: "Moonshot (Kimi)"
    case .zhipu: "智谱 GLM"
    case .openRouter: "OpenRouter"
    case .local: "Local Model"
    case .custom: "Custom"
    }
  }
}

extension AIWritingStylePreset {
  var workbenchDisplayNameSemanticKey: String {
    switch self {
    case .wechatArticle: "display.ai-writing-style-preset.wechat-article"
    case .techTutorial: "display.ai-writing-style-preset.tech-tutorial"
    case .newsBriefing: "display.ai-writing-style-preset.news-briefing"
    case .socialPost: "display.ai-writing-style-preset.social-post"
    case .technicalNote: "display.ai-writing-style-preset.technical-note"
    case .personalEssay: "display.ai-writing-style-preset.personal-essay"
    case .custom: "display.ai-writing-style-preset.custom"
    }
  }

  var fallbackDisplayName: String {
    switch self {
    case .wechatArticle: "微信公众号"
    case .techTutorial: "技术实战"
    case .newsBriefing: "快讯简报"
    case .socialPost: "社交问答"
    case .technicalNote: "Technical Note"
    case .personalEssay: "Personal Essay"
    case .custom: "Custom"
    }
  }
}

extension DeploymentProvider {
  var workbenchDisplayNameSemanticKey: String {
    switch self {
    case .githubPages: "display.deployment-provider.github-pages"
    case .gitlabPages: "display.deployment-provider.gitlab-pages"
    case .netlify: "display.deployment-provider.netlify"
    case .vercel: "display.deployment-provider.vercel"
    case .cloudflarePages: "display.deployment-provider.cloudflare-pages"
    case .custom: "display.deployment-provider.custom"
    }
  }

  var fallbackDisplayName: String {
    switch self {
    case .githubPages: "GitHub Pages"
    case .gitlabPages: "GitLab Pages"
    case .netlify: "Netlify"
    case .vercel: "Vercel"
    case .cloudflarePages: "Cloudflare Pages"
    case .custom: "Custom Endpoint"
    }
  }
}
