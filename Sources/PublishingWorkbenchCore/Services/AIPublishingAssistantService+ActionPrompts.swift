import Foundation

extension AIPublishingAssistantService {
  public func prompt(for request: AIPublishingActionRequest) -> String {
    prompt(for: request, budget: .standard)
  }

  func prompt(
    for request: AIPublishingActionRequest,
    budget: AIPublishingPromptBudget
  ) -> String {
    let privacy = AIOutboundPayloadPrivacyService()
    var request = request
    let recipe = request.contextRecipe
    let kind = request.convergence?.canonicalActionKind ?? request.kind
    if request.usesArticleBodyInPrompt {
      request.draft = privacy.sanitizedDraft(request.draft)
    }
    if recipe == .selection {
      request.selectedText = request.selectedText.map { privacy.sanitize($0).text }
      if case .rewriteSelection(var rewriteConfiguration) = request.convergence {
        rewriteConfiguration.customInstruction = rewriteConfiguration.customInstruction.map {
          privacy.sanitize($0).text
        }
        rewriteConfiguration.previousCandidate = rewriteConfiguration.previousCandidate.map {
          privacy.sanitize($0).text
        }
        request.convergence = .rewriteSelection(rewriteConfiguration)
      }
    }
    if request.sendsKnowledgeContext {
      request.knowledgeContext = privacy.sanitizedKnowledgeContext(request.knowledgeContext)
    }
    let language = AIOutputLanguage.detect(for: request).map { $0.promptInstruction + "\n" } ?? ""
    let context = language + actionContext(for: request)
    let withoutBody = privacy.sanitize(
      composedActionPrompt(for: request, context: context, body: "")
    ).text
    guard request.usesArticleBodyInPrompt else { return withoutBody }

    let window = AIArticleBodyWindowService(tokenizer: budget.tokenizer).window(
      for: request.draft.bodyMarkdown,
      focus: kind.bodyWindowFocus,
      maximumTokens: budget.remainingTokens(afterMessages: [actionSystemPrompt, withoutBody])
    )
    return privacy.sanitize(
      composedActionPrompt(
        for: request, context: context,
        body: window.text.isEmpty && window.isTruncated
          ? "正文未全文发送。" : window.text)
    ).text
  }

  func selectedTextPrompt(
    context: String,
    request: AIPublishingActionRequest,
    instruction: String
  ) -> String {
    """
    \(context)

    \(instruction)
    没有选中文本时，返回一句提示让用户先选择文本。

    选中文本：
    \(request.selectedText?.nilIfEmpty ?? "")
    """
  }

  func convergedPrompt(
    for convergence: AIPublishingActionConvergence,
    context: String,
    request: AIPublishingActionRequest,
    body: String
  ) -> String {
    switch convergence {
    case .publishAssetPack(let configuration):
      let assets = configuration.normalizedAssets
      let assetLines = assets.map {
        "- \($0.displayName)：\($0.promptInstruction)"
      }.joined(separator: "\n")
      return articleDraftPrompt(
        context: context,
        body: body,
        instruction: """
          请一次生成用户选择的发布资产，使用 Markdown 二级标题分别输出，不要输出未选择的资产。

          已选择的资产：
          \(assetLines)

          统一要求：所有内容必须基于当前文章；不要编造外部验证、读者反馈、发布数据、真实链接、产品画面或已经完成的检查；信息不足时明确标记“待补充”或“需要人工确认”。
          """
      )
    case .rewriteSelection(let configuration):
      var lines = [
        "请对选中文本执行“\(configuration.operation.displayName)”操作，采用“\(configuration.style.displayName)”风格。\(configuration.operation.promptInstruction)",
        "风格要求：\(configuration.style.promptInstruction)",
      ]
      if let customInstruction = configuration.customInstruction {
        lines.append("用户补充微调要求（仅调整文字表达与篇幅，不得违背事实边界）：\(customInstruction)")
      }
      if let previousCandidate = configuration.previousCandidate {
        lines.append(
          "当前 AI 候选稿（在此基础上微调，同时严格以“选中文本”为事实依据）：\n\(String(previousCandidate.prefix(8_000)))")
      }
      lines.append("保留代码、链接和 Markdown 结构，不新增正文没有的事实，不添加解释。")
      return selectedTextPrompt(
        context: context,
        request: request,
        instruction: lines.joined(separator: "\n")
      )
    case .contentReview(let configuration):
      let checks = configuration.normalizedChecks
      let checkLines = checks.map {
        "- \($0.displayName)：\($0.promptInstruction)"
      }.joined(separator: "\n")
      return articleDraftPrompt(
        context: context,
        body: body,
        instruction: """
          请一次完成下列内容审查，并按对应二级标题输出。每项只报告当前文章能支持的观察；无法确认的地方写“待验证”或“需要人工确认”，不要把建议当成已经完成的验证。

          审查范围：
          \(checkLines)

          统一要求：建议应具体、可执行；不要联网查证，不要声称访问过外部网页，不要假装运行过代码或看到了未发送的图片。
          """
      )
    case .articleInfo(let configuration):
      return articleDraftPrompt(
        context: context,
        body: body,
        instruction: articleInfoInstruction(for: configuration)
      )
    }
  }

  private func articleInfoInstruction(
    for configuration: AIPublishingArticleInfoConfiguration
  ) -> String {
    let maximumCandidates = AIPublishingArticleInfoConfiguration.maximumCandidatesPerField
    let maximumSummaryCharacters = AIPublishingMetadataSuggestionParser.maximumSummaryCharacters
    let fields = configuration.normalizedFields.map { field in
      switch field {
      case .title:
        return "- `## 标题`：最多 \(maximumCandidates) 个候选，每行一个。标题具体、清楚，避免夸大。"
      case .slug:
        return "- `## Slug`：最多 \(maximumCandidates) 个候选，每行一个。"
          + "使用小写 kebab-case，仅含小写英文字母、数字和连字符，省略日期、路径和扩展名。"
      case .summary:
        return "- `## 摘要`：一条具体、克制的列表页、RSS 和社交分享摘要。"
          + "长度为 60 到 160 个中文字符，或 25 到 45 个英文单词，最多 \(maximumSummaryCharacters) 个字符。"
      case .tags:
        return "- `## Tags`：3 到 8 个短而可复用的标签，每行一个。优先使用文章已有的技术名词、项目名和主题名。"
      }
    }
    return """
      请基于当前文章，只为用户选中的字段生成候选。按下列固定 Markdown 二级标题输出，候选内容遵循输出语言。
      \(fields.joined(separator: "\n"))
      省略未选字段以及依据不足的字段。不要输出正文改写、front matter 或说明，不编造文章没有的事实。
      """
  }

  func articleDraftPrompt(
    context: String,
    body: String,
    instruction: String
  ) -> String {
    """
    \(context)

    \(instruction)
    当前文章没有足够上下文时，返回一句提示让用户先补充标题、摘要或正文。

    当前文章：
    正文：
    \(body)
    """
  }
}

extension AIPublishingActionRequest {
  public var sendsKnowledgeContext: Bool {
    contextRecipe.sendsKnowledgeContext && (convergence?.sendsKnowledgeContext ?? true)
  }

  var usesArticleBodyInPrompt: Bool {
    contextRecipe.sendsArticleBody
      && (convergence?.canonicalActionKind ?? kind) != .pullRequestDescription
  }
}
