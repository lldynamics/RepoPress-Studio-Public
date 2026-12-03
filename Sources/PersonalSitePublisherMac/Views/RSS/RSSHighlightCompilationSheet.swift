import Foundation
import PublishingCoreSupport
import PublishingKnowledgeCore
import SwiftUI

struct RSSHighlightCompilationProfileOption: Identifiable, Equatable, Sendable {
  let id: UUID
  let name: String
}

struct RSSHighlightCompiledDraftPayload: Equatable, Sendable {
  let title: String
  let summary: String
  let bodyMarkdown: String
  let tags: [String]
  let asGeneralDraft: Bool
  let targetProfileID: UUID?
  let articleCount: Int
  let highlightCount: Int
}

enum RSSHighlightCompilationStyle: String, CaseIterable, Identifiable, Sendable {
  case readingNotes
  case weeklyDigest

  var id: String { rawValue }

  var displayTitle: String {
    switch self {
    case .readingNotes:
      String(localized: "结构化读书笔记（按语义色彩分类）")
    case .weeklyDigest:
      String(localized: "周刊 / 专题摘录（按文章来源汇总）")
    }
  }
}

struct RSSHighlightCompilationArticleEntry: Identifiable, Equatable, Sendable {
  var id: String { articleID }
  let articleID: String
  let articleTitle: String
  let articleLink: URL?
  let feedTitle: String
  let publishedAt: Date?
  let highlights: [RSSArticleHighlight]
}

enum RSSHighlightCompilationFormatter {
  @MainActor
  static func buildEntries(
    from store: RSSReaderStore,
    colorFilter: RSSHighlightColor? = nil
  ) -> [RSSHighlightCompilationArticleEntry] {
    let feedsByID = Dictionary(uniqueKeysWithValues: store.feeds.map { ($0.id, $0) })
    let headersByID = Dictionary(uniqueKeysWithValues: store.articleHeaders.map { ($0.id, $0) })
    let filteredHighlights = store.highlights.filter { highlight in
      guard let colorFilter else { return true }
      return highlight.color == colorFilter
    }
    let grouped = Dictionary(grouping: filteredHighlights, by: \.articleID)

    return grouped.compactMap { articleID, items -> RSSHighlightCompilationArticleEntry? in
      guard !items.isEmpty else { return nil }
      let header = headersByID[articleID]
      let feedTitle =
        header.flatMap { feedsByID[$0.feedID]?.displayTitle }
        ?? String(localized: "RSS 订阅")
      let orderedHighlights = items.sorted { lhs, rhs in
        if lhs.createdAt != rhs.createdAt {
          return lhs.createdAt < rhs.createdAt
        }
        return lhs.id.uuidString < rhs.id.uuidString
      }
      return RSSHighlightCompilationArticleEntry(
        articleID: articleID,
        articleTitle: header?.title ?? String(localized: "未命名文章"),
        articleLink: header?.link,
        feedTitle: feedTitle,
        publishedAt: header?.publishedAt,
        highlights: orderedHighlights
      )
    }
    .sorted { lhs, rhs in
      let leftLatest = lhs.highlights.map(\.updatedAt).max() ?? .distantPast
      let rightLatest = rhs.highlights.map(\.updatedAt).max() ?? .distantPast
      if leftLatest != rightLatest {
        return leftLatest > rightLatest
      }
      return lhs.articleID < rhs.articleID
    }
  }

  static func synthesizeMarkdown(
    introduction: String = "",
    style: RSSHighlightCompilationStyle,
    entries: [RSSHighlightCompilationArticleEntry],
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    let omittedCredentialLink = entries.contains {
      $0.articleLink.map(RSSCitationURLPrivacy.containsCredentials) == true
    }
    let entries = entries.map { entry in
      RSSHighlightCompilationArticleEntry(
        articleID: entry.articleID, articleTitle: entry.articleTitle,
        articleLink: entry.articleLink.flatMap(RSSCitationURLPrivacy.safeCitationURL),
        feedTitle: entry.feedTitle, publishedAt: entry.publishedAt, highlights: entry.highlights)
    }
    var sections: [String] = []
    if omittedCredentialLink {
      sections.append("> " + RSSCitationURLPrivacy.omissionNotice(locale: locale))
    }
    let trimmedIntro = introduction.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedIntro.isEmpty {
      sections.append(trimmedIntro)
    }

    switch style {
    case .weeklyDigest:
      sections.append(contentsOf: makeArticleGroupedSections(entries: entries, locale: locale))
    case .readingNotes:
      sections.append(contentsOf: makeSemanticColorSections(entries: entries, locale: locale))
    }

    let footnotes = makeSourceFootnotes(entries: entries, locale: locale)
    if !footnotes.isEmpty {
      sections.append(footnotes)
    }

    return sections.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
  }

  static func mergedTags(from entries: [RSSHighlightCompilationArticleEntry]) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for entry in entries {
      for highlight in entry.highlights {
        for tag in highlight.tags {
          let key = tag.lowercased()
          if seen.insert(key).inserted {
            result.append(tag)
          }
        }
      }
    }
    return Array(result.prefix(12))
  }

  static func filterEntries(
    _ entries: [RSSHighlightCompilationArticleEntry],
    searchText: String
  ) -> [RSSHighlightCompilationArticleEntry] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return entries }
    return entries.filter { entry in
      if entry.articleTitle.localizedCaseInsensitiveContains(query)
        || entry.feedTitle.localizedCaseInsensitiveContains(query)
      {
        return true
      }
      return entry.highlights.contains { highlight in
        highlight.text.localizedCaseInsensitiveContains(query)
          || highlight.note.localizedCaseInsensitiveContains(query)
          || highlight.tags.contains { $0.localizedCaseInsensitiveContains(query) }
      }
    }
  }

  private static func isEnglish(_ locale: Locale) -> Bool {
    locale.language.languageCode?.identifier.lowercased().hasPrefix("en") == true
  }

  private static func makeArticleGroupedSections(
    entries: [RSSHighlightCompilationArticleEntry],
    locale: Locale
  ) -> [String] {
    let english = isEnglish(locale)
    return entries.enumerated().map { index, entry in
      let footnoteRef = entry.articleLink != nil ? " [^\(index + 1)]" : ""
      let heading: String
      if let link = entry.articleLink {
        heading = "## [\(escapeLinkText(entry.articleTitle))](\(link.absoluteString))\(footnoteRef)"
      } else {
        heading = "## \(entry.articleTitle)"
      }
      let sourceLine = english ? "*Source: \(entry.feedTitle)*" : "*来源：\(entry.feedTitle)*"
      var lines: [String] = [heading, sourceLine]
      for highlight in entry.highlights {
        let semantic = highlight.color.shortSemanticLabel(locale: locale)
        let quoted = quoteLines(highlight.text)
        var block = "**[\(semantic)]**\n\(quoted)"
        let trimmedNote = highlight.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNote.isEmpty {
          block += english ? "\n\nNote: \(trimmedNote)" : "\n\n批注：\(trimmedNote)"
        }
        if !highlight.tags.isEmpty {
          let prefix = english ? "\n\nTags: " : "\n\n标签："
          block += prefix + highlight.tags.map { "`#\($0)`" }.joined(separator: " ")
        }
        lines.append(block)
      }
      return lines.joined(separator: "\n\n")
    }
  }

  private static func makeSemanticColorSections(
    entries: [RSSHighlightCompilationArticleEntry],
    locale: Locale
  ) -> [String] {
    let english = isEnglish(locale)
    var indexByArticleID: [String: Int] = [:]
    for (idx, entry) in entries.enumerated() where entry.articleLink != nil {
      indexByArticleID[entry.articleID] = idx + 1
    }

    return RSSHighlightColor.allCases.compactMap { color -> String? in
      var blocks: [String] = []
      for entry in entries {
        for highlight in entry.highlights where highlight.color == color {
          let quoted = quoteLines(highlight.text)
          let sourceText: String
          if let link = entry.articleLink {
            let fn = indexByArticleID[entry.articleID].map { " [^\($0)]" } ?? ""
            if english {
              sourceText =
                "— From [\(escapeLinkText(entry.articleTitle))](\(link.absoluteString)) (\(entry.feedTitle))\(fn)"
            } else {
              sourceText =
                "— 出自《[\(escapeLinkText(entry.articleTitle))](\(link.absoluteString))》（\(entry.feedTitle)）\(fn)"
            }
          } else if english {
            sourceText = "— From \(entry.articleTitle) (\(entry.feedTitle))"
          } else {
            sourceText = "— 出自《\(entry.articleTitle)》（\(entry.feedTitle)）"
          }
          var item = "\(quoted)\n>\n> \(sourceText)"
          let trimmedNote = highlight.note.trimmingCharacters(in: .whitespacesAndNewlines)
          if !trimmedNote.isEmpty {
            item +=
              english
              ? "\n\n**Notes & Reflection:** \(trimmedNote)"
              : "\n\n**思考与批注：** \(trimmedNote)"
          }
          blocks.append(item)
        }
      }
      guard !blocks.isEmpty else { return nil }
      return (["## \(color.displayTitle(locale: locale))"] + blocks).joined(separator: "\n\n")
    }
  }

  private static func makeSourceFootnotes(
    entries: [RSSHighlightCompilationArticleEntry],
    locale: Locale
  ) -> String {
    let lines = entries.enumerated().compactMap { index, entry -> String? in
      guard let link = entry.articleLink else { return nil }
      return "[^\(index + 1)]: \(entry.articleTitle) — \(entry.feedTitle): \(link.absoluteString)"
    }
    guard !lines.isEmpty else { return "" }
    let heading = isEnglish(locale) ? "## Sources" : "## 参考来源"
    return heading + "\n\n" + lines.joined(separator: "\n")
  }

  private static func quoteLines(_ text: String) -> String {
    text
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map { "> \($0)" }
      .joined(separator: "\n")
  }

  private static func escapeLinkText(_ text: String) -> String {
    text
      .replacingOccurrences(of: "[", with: "\\[")
      .replacingOccurrences(of: "]", with: "\\]")
  }
}

struct RSSHighlightCompilationSheet: View {
  @ObservedObject var rssStore: RSSReaderStore
  let profileOptions: [RSSHighlightCompilationProfileOption]
  let defaultProfileID: UUID?
  let initialArticleID: String?
  let onCreateDraft: (RSSHighlightCompiledDraftPayload) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var draftTitle: String
  @State private var introduction = ""
  @State private var style: RSSHighlightCompilationStyle = .readingNotes
  @State private var colorFilter: RSSHighlightColor?
  @State private var selectedArticleIDs: Set<String>
  @State private var saveAsGeneralDraft: Bool
  @State private var selectedProfileID: UUID?
  @State private var articleSearchText = ""
  @State private var showsMarkdownPreview = false
  @State private var didCopyMarkdown = false

  init(
    rssStore: RSSReaderStore,
    profileOptions: [RSSHighlightCompilationProfileOption] = [],
    defaultProfileID: UUID? = nil,
    initialArticleID: String? = nil,
    onCreateDraft: @escaping (RSSHighlightCompiledDraftPayload) -> Void
  ) {
    self.rssStore = rssStore
    self.profileOptions = profileOptions
    self.defaultProfileID = defaultProfileID
    self.initialArticleID = initialArticleID
    self.onCreateDraft = onCreateDraft
    let dateText = Date().formatted(date: .abbreviated, time: .omitted)
    _draftTitle = State(initialValue: String(localized: "阅读批注与精读摘录（\(dateText)）"))
    let allEntries = RSSHighlightCompilationFormatter.buildEntries(from: rssStore)
    let allIDs = Set(allEntries.map(\.articleID))
    _selectedArticleIDs = State(initialValue: allIDs)
    _saveAsGeneralDraft = State(initialValue: profileOptions.isEmpty)
    _selectedProfileID = State(
      initialValue: profileOptions.first { $0.id == defaultProfileID }?.id
        ?? profileOptions.first?.id
    )
  }

  private var availableEntries: [RSSHighlightCompilationArticleEntry] {
    RSSHighlightCompilationFormatter.buildEntries(from: rssStore, colorFilter: colorFilter)
  }

  private var filteredEntries: [RSSHighlightCompilationArticleEntry] {
    RSSHighlightCompilationFormatter.filterEntries(availableEntries, searchText: articleSearchText)
  }

  private var selectedEntries: [RSSHighlightCompilationArticleEntry] {
    availableEntries.filter { selectedArticleIDs.contains($0.articleID) }
  }

  private var selectedHighlightCount: Int {
    selectedEntries.reduce(0) { $0 + $1.highlights.count }
  }

  private var synthesizedPreviewMarkdown: String {
    RSSHighlightCompilationFormatter.synthesizeMarkdown(
      introduction: introduction,
      style: style,
      entries: selectedEntries
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        Text("多篇高亮批注汇总成稿")
          .font(.workbenchHeadline)
        Text("勾选需要纳入的 RSS 文章高亮与批注，按语义分类或文章来源一键生成结构化读书 / 周刊草稿。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      Form {
        Section("草稿模板与目标") {
          TextField(String(localized: "草稿标题"), text: $draftTitle)
            .accessibilityLabel("汇总草稿标题")
            .accessibilityIdentifier("rss-highlight-compile-title")

          TextField(String(localized: "导语或本期综述（可选）"), text: $introduction)
            .accessibilityLabel("汇总草稿导语")
            .accessibilityIdentifier("rss-highlight-compile-intro")

          Picker("整理结构", selection: $style) {
            ForEach(RSSHighlightCompilationStyle.allCases) { mode in
              Text(mode.displayTitle).tag(mode)
            }
          }
          .accessibilityIdentifier("rss-highlight-compile-style")

          Picker("语义高亮筛选", selection: $colorFilter) {
            Text("全部高亮色彩").tag(RSSHighlightColor?.none)
            ForEach(RSSHighlightColor.allCases) { color in
              Text(color.displayTitle).tag(Optional(color))
            }
          }
          .accessibilityIdentifier("rss-highlight-compile-color-filter")

          if !profileOptions.isEmpty {
            Toggle("保存为通用草稿（暂不绑定具体站点）", isOn: $saveAsGeneralDraft)
              .accessibilityIdentifier("rss-highlight-compile-general-toggle")
            if !saveAsGeneralDraft {
              Picker("目标站点", selection: $selectedProfileID) {
                ForEach(profileOptions) { profile in
                  Text(profile.name).tag(Optional(profile.id))
                }
              }
              .accessibilityIdentifier("rss-highlight-compile-profile-picker")
            }
          }
        }

        Section {
          if availableEntries.isEmpty {
            Text("当前筛选条件下暂无已保存的高亮批注。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          } else {
            HStack(spacing: WorkbenchSpacing.icon) {
              Image(systemName: "magnifyingglass")
                .foregroundStyle(.workbenchSecondary)
              TextField(String(localized: "筛选文章标题、订阅源或批注内容"), text: $articleSearchText)
                .textFieldStyle(.plain)
                .accessibilityLabel("筛选高亮文章")
                .accessibilityIdentifier("rss-highlight-compile-search")
              if !articleSearchText.isEmpty {
                Button {
                  articleSearchText = ""
                } label: {
                  Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.workbenchSecondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("清空高亮文章筛选")
                .accessibilityIdentifier("rss-highlight-compile-search-clear")
              }
            }

            if filteredEntries.isEmpty {
              Text("未找到匹配当前筛选词的高亮文章。")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
            } else {
              ForEach(filteredEntries) { entry in
                Toggle(
                  isOn: Binding(
                    get: { selectedArticleIDs.contains(entry.articleID) },
                    set: { isOn in
                      didCopyMarkdown = false
                      if isOn {
                        selectedArticleIDs.insert(entry.articleID)
                      } else {
                        selectedArticleIDs.remove(entry.articleID)
                      }
                    }
                  )
                ) {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(entry.articleTitle)
                      .font(.workbenchBody.weight(.medium))
                      .lineLimit(1)
                    Text("\(entry.feedTitle) · \(entry.highlights.count) 条高亮")
                      .font(.workbenchMetadata)
                      .foregroundStyle(.workbenchSecondary)
                  }
                }
                .accessibilityIdentifier("rss-highlight-compile-article-\(entry.articleID)")
              }
            }
          }
        } header: {
          HStack(spacing: WorkbenchSpacing.control) {
            Text("勾选文章（已选 \(selectedEntries.count) 篇 / \(selectedHighlightCount) 条高亮）")
            Spacer()
            if let initialArticleID,
              availableEntries.contains(where: { $0.articleID == initialArticleID })
            {
              Button("仅当前文章") {
                didCopyMarkdown = false
                selectedArticleIDs = [initialArticleID]
              }
              .buttonStyle(.borderless)
              .accessibilityIdentifier("rss-highlight-compile-only-current")
            }
            Button("全选") {
              didCopyMarkdown = false
              selectedArticleIDs.formUnion(filteredEntries.map(\.articleID))
            }
            .buttonStyle(.borderless)
            .disabled(filteredEntries.isEmpty)
            .accessibilityIdentifier("rss-highlight-compile-select-all")
            Button("清空") {
              didCopyMarkdown = false
              selectedArticleIDs.subtract(filteredEntries.map(\.articleID))
            }
            .buttonStyle(.borderless)
            .disabled(selectedEntries.isEmpty)
            .accessibilityIdentifier("rss-highlight-compile-clear-selection")
          }
        }

        if !selectedEntries.isEmpty {
          Section {
            DisclosureGroup(isExpanded: $showsMarkdownPreview) {
              ScrollView {
                Text(synthesizedPreviewMarkdown)
                  .font(.workbenchMetadata.monospaced())
                  .textSelection(.enabled)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .padding(.vertical, WorkbenchSpacing.tight)
              }
              .frame(maxHeight: 160)
            } label: {
              Text("预览合成 Markdown")
                .font(.workbenchBody)
            }
            .accessibilityIdentifier("rss-highlight-compile-preview-toggle")
          }
        }
      }
      .formStyle(.grouped)

      HStack(spacing: WorkbenchSpacing.control) {
        Button {
          ClipboardWriter.copy(
            synthesizedPreviewMarkdown,
            successMessage: String(localized: "已复制合成 Markdown。")
          ) { _ in
            didCopyMarkdown = true
          }
        } label: {
          Label(
            didCopyMarkdown ? "已复制 Markdown" : "复制 Markdown",
            systemImage: didCopyMarkdown ? "checkmark" : "doc.on.doc"
          )
        }
        .buttonStyle(.bordered)
        .disabled(selectedEntries.isEmpty)
        .accessibilityIdentifier("rss-highlight-compile-copy-markdown")

        Spacer()
        Button("取消") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("rss-highlight-compile-cancel")
        Button("合成结构化草稿") {
          compileDraft()
        }
        .workbenchProminentActionStyle()
        .disabled(selectedEntries.isEmpty)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("rss-highlight-compile-confirm")
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(minWidth: 560, minHeight: 540)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-highlight-compilation-sheet")
  }

  private func compileDraft() {
    let chosen = selectedEntries
    guard !chosen.isEmpty else { return }
    let body = RSSHighlightCompilationFormatter.synthesizeMarkdown(
      introduction: introduction,
      style: style,
      entries: chosen
    )
    let mergedTags = RSSHighlightCompilationFormatter.mergedTags(from: chosen)
    let targetProfile = profileOptions.first { $0.id == selectedProfileID }
    let asGeneral = saveAsGeneralDraft || targetProfile == nil
    let fallbackTitle = String(localized: "阅读批注汇总")
    let resolvedTitle =
      draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? fallbackTitle

    onCreateDraft(
      RSSHighlightCompiledDraftPayload(
        title: resolvedTitle,
        summary: introduction.trimmingCharacters(in: .whitespacesAndNewlines),
        bodyMarkdown: body,
        tags: mergedTags,
        asGeneralDraft: asGeneral,
        targetProfileID: asGeneral ? nil : targetProfile?.id,
        articleCount: chosen.count,
        highlightCount: selectedHighlightCount
      )
    )
    dismiss()
  }
}
