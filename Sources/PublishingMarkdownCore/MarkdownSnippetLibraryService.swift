import Foundation
import PublishingCoreSupport

public enum MarkdownSnippetKind: String, CaseIterable, Codable, Hashable, Sendable {
  case articleTemplate
  case snippet
}

public struct MarkdownSnippet: Identifiable, Codable, Hashable, Sendable {
  public var id: String
  public var title: String
  public var detail: String
  public var systemImage: String
  public var kind: MarkdownSnippetKind
  public var markdown: String
  public var siteProfileID: UUID?
  public var shortcut: String?
  public var previewKind: MarkdownSSGComponentKind?
  public var selectionToken: String?

  public init(
    id: String,
    title: String,
    detail: String,
    systemImage: String,
    kind: MarkdownSnippetKind,
    markdown: String,
    siteProfileID: UUID? = nil,
    shortcut: String? = nil,
    previewKind: MarkdownSSGComponentKind? = nil,
    selectionToken: String? = nil
  ) {
    self.id = id
    self.title = title
    self.detail = detail
    self.systemImage = systemImage
    self.kind = kind
    self.markdown = markdown
    self.siteProfileID = siteProfileID
    self.shortcut = shortcut
    self.previewKind = previewKind
    self.selectionToken = selectionToken
  }

  public var isSiteScoped: Bool {
    siteProfileID != nil
  }

  public var isSSGComponent: Bool {
    previewKind != nil
  }
}

public struct MarkdownSnippetExpansionContext: Hashable, Sendable {
  public let title: String
  public let slug: String

  public init(title: String, slug: String) {
    self.title = title
    self.slug = slug
  }
}

public enum MarkdownSnippetLibraryService {
  public static let maximumCustomSnippetCount = 100

  public static let builtIns: [MarkdownSnippet] =
    [
      MarkdownSnippet(
        id: "template-guide",
        title: "教程文章",
        detail: "背景、步骤、验证和常见问题",
        systemImage: "list.number",
        kind: .articleTemplate,
        markdown: """
          # {{title}}

          ## 背景

          简要说明问题与适用场景。

          ## 操作步骤

          1. 第一步
          2. 第二步
          3. 第三步

          ## 验证结果

          说明如何确认操作成功。

          ## 常见问题

          ### 问题一

          补充答案。
          """
      ),
      MarkdownSnippet(
        id: "template-review",
        title: "评测文章",
        detail: "结论、优缺点、适用人群与建议",
        systemImage: "star.bubble",
        kind: .articleTemplate,
        markdown: """
          # {{title}}

          ## 结论先行

          写下最重要的判断。

          ## 优点

          - （待补充）

          ## 局限

          - （待补充）

          ## 适合谁

          ## 最终建议
          """
      ),
      MarkdownSnippet(
        id: "template-jinfang-note",
        title: "微笔记",
        detail: "短句随记、摘录或日常片段（适配 Jinfang notes）",
        systemImage: "note.text",
        kind: .articleTemplate,
        markdown: """
          写下此刻的想法、摘录或观察。
          """
      ),
      MarkdownSnippet(
        id: "template-jinfang-project",
        title: "项目展示",
        detail: "定位、设计取舍、仓库链接与进展（适配 Jinfang projects）",
        systemImage: "hammer",
        kind: .articleTemplate,
        markdown: """
          ## 项目定位

          一句话说明这个项目解决什么问题。

          ## 设计与取舍

          - 核心架构：
          - 关键边界：

          ## 相关链接

          - 源码仓库：
          - 在线演示：
          """
      ),
      MarkdownSnippet(
        id: "snippet-callout",
        title: "提示卡片",
        detail: "插入醒目的提示引用",
        systemImage: "lightbulb",
        kind: .snippet,
        markdown: "> **提示**：在这里补充需要读者注意的内容。"
      ),
      MarkdownSnippet(
        id: "snippet-callout-letter",
        title: "书信卡片",
        detail: "插入 Jinfang [!LETTER] 书信体区块",
        systemImage: "envelope",
        kind: .snippet,
        markdown: "> [!LETTER]\n> 见字如面。\n>\n> 在这里写下信件正文。",
        shortcut: "letter",
        selectionToken: "在这里写下信件正文。"
      ),
      MarkdownSnippet(
        id: "snippet-sidenote",
        title: "旁注",
        detail: "插入 Tufte 风格边栏旁注引用与定义",
        systemImage: "text.append",
        kind: .snippet,
        markdown: "正文关键论述[^1]。\n\n[^1]: 这里补充边栏旁注说明。",
        shortcut: "sidenote",
        selectionToken: "这里补充边栏旁注说明。"
      ),
      MarkdownSnippet(
        id: "snippet-titled-code",
        title: "带标题代码块",
        detail: "支持 title=\"...\" 文件头与 {1,3-5} 行高亮",
        systemImage: "curlybraces",
        kind: .snippet,
        markdown: """
          ```ts title="engine/example.ts" {1}
          export const answer = 42;
          ```
          """,
        shortcut: "codecard",
        selectionToken: "engine/example.ts"
      ),
      MarkdownSnippet(
        id: "snippet-details",
        title: "折叠详情",
        detail: "插入 details/summary 区块",
        systemImage: "chevron.down.square",
        kind: .snippet,
        markdown: """
          <details>
          <summary>查看详情</summary>

          在这里补充内容。

          </details>
          """
      ),
      MarkdownSnippet(
        id: "snippet-footnote",
        title: "脚注",
        detail: "插入脚注引用与定义",
        systemImage: "text.badge.plus",
        kind: .snippet,
        markdown: "这里需要补充说明[^note]。\n\n[^note]: 脚注内容。"
      ),
      MarkdownSnippet(
        id: "snippet-mermaid",
        title: "Mermaid 基础流程图预览",
        detail: "插入可在预览中渲染的流程图",
        systemImage: "point.3.connected.trianglepath.dotted",
        kind: .snippet,
        markdown: """
          ```mermaid
          flowchart TD
            A[开始] --> B[处理]
            B --> C[完成]
          ```
          """
      ),
    ] + MarkdownSSGComponentLibraryService.builtInSnippets

  public static func expandedMarkdown(
    for snippet: MarkdownSnippet,
    context: MarkdownSnippetExpansionContext,
    date: Date = Date()
  ) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withFullDate]
    return snippet.markdown
      .replacingOccurrences(
        of: "{{title}}", with: context.title.trimmedForPublishing.nilIfEmpty ?? "未命名文章"
      )
      .replacingOccurrences(of: "{{slug}}", with: context.slug)
      .replacingOccurrences(of: "{{date}}", with: formatter.string(from: date))
  }

  public static func availableSnippets(
    for siteProfileID: UUID,
    customSnippets: [MarkdownSnippet]
  ) -> [MarkdownSnippet] {
    builtIns + customSnippets.filter { $0.siteProfileID == siteProfileID }
  }

  public static func savingCustomSnippet(
    id: String? = nil,
    title: String,
    detail: String,
    kind: MarkdownSnippetKind,
    markdown: String,
    siteProfileID: UUID,
    shortcut: String? = nil,
    previewKind: MarkdownSSGComponentKind? = nil,
    selectionToken: String? = nil,
    in existing: [MarkdownSnippet]
  ) -> [MarkdownSnippet] {
    let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalizedDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalizedMarkdown = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedTitle.isEmpty, !normalizedMarkdown.isEmpty else {
      return existing
    }

    let snippetID = id ?? "custom-\(UUID().uuidString.lowercased())"
    let resolvedPreviewKind =
      previewKind
      ?? MarkdownSSGComponentLibraryService.inferredPreviewKind(for: normalizedMarkdown)
    let snippet = MarkdownSnippet(
      id: snippetID,
      title: normalizedTitle,
      detail: normalizedDetail,
      systemImage: kind == .articleTemplate ? "doc.text" : "text.badge.plus",
      kind: kind,
      markdown: normalizedMarkdown,
      siteProfileID: siteProfileID,
      shortcut: normalizedShortcut(shortcut),
      previewKind: resolvedPreviewKind,
      selectionToken: selectionToken?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    )
    let remaining = existing.filter { $0.id != snippetID }
    return Array(([snippet] + remaining).prefix(maximumCustomSnippetCount))
  }

  public static func removingCustomSnippet(
    id: String,
    from existing: [MarkdownSnippet]
  ) -> [MarkdownSnippet] {
    existing.filter { $0.id != id }
  }

  public static func normalizedShortcut(_ value: String?) -> String? {
    guard var value else { return nil }
    value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    while value.hasPrefix("/") {
      value.removeFirst()
    }
    guard !value.isEmpty,
      !value.contains(where: { $0.isWhitespace }),
      !value.contains("/")
    else {
      return nil
    }
    let isValid = value.unicodeScalars.allSatisfy { scalar in
      CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-"
    }
    return isValid ? value.lowercased() : nil
  }

}
