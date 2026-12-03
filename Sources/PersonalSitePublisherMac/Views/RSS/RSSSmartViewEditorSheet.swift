import PublishingKnowledgeCore
import SwiftUI

struct RSSSmartViewEditorSheet: View {
  let existingView: RSSSmartView?
  let availableFolders: [String]
  let onSave: (RSSSmartView) throws -> Void
  let onDelete: ((UUID) throws -> Void)?

  @Environment(\.dismiss) private var dismiss
  @State private var name: String
  @State private var iconName: String
  @State private var unreadOnly: Bool
  @State private var starredOnly: Bool
  @State private var hasHighlights: Bool
  @State private var hasAudioEnclosure: Bool
  @State private var withinDaysOption: Int
  @State private var folderFilter: String
  @State private var tagsText: String
  @State private var queryText: String
  @State private var errorMessage: String?

  private static let iconOptions: [(name: String, label: String)] = [
    ("tray.full", "收件箱"),
    ("sparkles", "精选"),
    ("star.circle", "收藏"),
    ("highlighter", "高亮批注"),
    ("headphones", "音频播客"),
    ("bolt.fill", "速览"),
    ("tag", "主题标签"),
    ("folder", "专题"),
  ]

  init(
    existingView: RSSSmartView? = nil,
    availableFolders: [String],
    onSave: @escaping (RSSSmartView) throws -> Void,
    onDelete: ((UUID) throws -> Void)? = nil
  ) {
    self.existingView = existingView
    self.availableFolders = availableFolders
    self.onSave = onSave
    self.onDelete = onDelete
    self._name = State(initialValue: existingView?.name ?? "")
    self._iconName = State(initialValue: existingView?.iconName ?? "sparkles")
    self._unreadOnly = State(initialValue: existingView?.unreadOnly ?? false)
    self._starredOnly = State(initialValue: existingView?.starredOnly ?? false)
    self._hasHighlights = State(initialValue: existingView?.hasHighlights ?? false)
    self._hasAudioEnclosure = State(initialValue: existingView?.hasAudioEnclosure ?? false)
    self._withinDaysOption = State(initialValue: existingView?.publishedWithinDays ?? 0)
    self._folderFilter = State(initialValue: existingView?.folder ?? "")
    self._tagsText = State(initialValue: existingView?.tags.joined(separator: ", ") ?? "")
    self._queryText = State(initialValue: existingView?.query ?? "")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      Text(existingView == nil ? "新建智能视图" : "编辑智能视图")
        .font(.workbenchHeadline)

      Form {
        Section("基本信息") {
          TextField(String(localized: "视图名称"), text: $name)
            .accessibilityLabel("智能视图名称")
            .accessibilityIdentifier("rss-smart-view-name")

          Picker("图标", selection: $iconName) {
            ForEach(Self.iconOptions, id: \.name) { option in
              Label(option.label, systemImage: option.name).tag(option.name)
            }
          }
          .accessibilityIdentifier("rss-smart-view-icon")
        }

        Section {
          Toggle("仅未读文章", isOn: $unreadOnly)
            .accessibilityIdentifier("rss-smart-view-unread")
          Toggle("仅已加入稍后阅读", isOn: $starredOnly)
            .accessibilityIdentifier("rss-smart-view-starred")
          Toggle("包含高亮批注", isOn: $hasHighlights)
            .accessibilityIdentifier("rss-smart-view-highlights")
          Toggle("包含音频播客附件", isOn: $hasAudioEnclosure)
            .accessibilityIdentifier("rss-smart-view-audio")

          Picker("时间范围", selection: $withinDaysOption) {
            Text("不限时间").tag(0)
            Text("最近 1 天").tag(1)
            Text("最近 3 天").tag(3)
            Text("最近 7 天").tag(7)
            Text("最近 30 天").tag(30)
          }
          .accessibilityIdentifier("rss-smart-view-days")

          Picker("限定订阅分组", selection: $folderFilter) {
            Text("全部分组").tag("")
            ForEach(availableFolders, id: \.self) { folder in
              Text(folder).tag(folder)
            }
          }
          .accessibilityIdentifier("rss-smart-view-folder")

          TextField(String(localized: "必须包含的标签（逗号分隔）"), text: $tagsText)
            .accessibilityLabel("智能视图包含标签")
            .accessibilityIdentifier("rss-smart-view-tags")

          VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
            HStack(spacing: WorkbenchSpacing.icon) {
              TextField(
                String(localized: "布尔检索词（支持 AND / OR / -排除 / \"短语\"）"),
                text: $queryText
              )
              .accessibilityLabel("智能视图检索式")
              .accessibilityIdentifier("rss-smart-view-query")

              if !queryText.isEmpty {
                Button {
                  queryText = ""
                } label: {
                  Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.workbenchSecondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("清空检索式")
                .accessibilityIdentifier("rss-smart-view-query-clear")
              }
            }

            HStack(spacing: WorkbenchSpacing.icon) {
              Text("插入语法：")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
              ForEach(["AND", "OR", "-", "\"\""], id: \.self) { token in
                Button(token) {
                  queryText = Self.appendingQueryToken(token, to: queryText)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .font(.workbenchMetadata.monospaced())
              }
            }
          }
        } header: {
          HStack {
            Text("筛选条件")
            Spacer()
            if hasActiveCriteria {
              Button("重置条件") {
                resetCriteria()
              }
              .buttonStyle(.borderless)
              .accessibilityIdentifier("rss-smart-view-reset-criteria")
            }
          }
        }
      }
      .formStyle(.grouped)

      if let errorMessage {
        AccessibleStatusMessage(message: errorMessage, severity: .error)
      }

      HStack {
        if let existingView, !existingView.isBuiltIn, let onDelete {
          Button("删除视图", role: .destructive) {
            do {
              try onDelete(existingView.id)
              dismiss()
            } catch {
              errorMessage = error.localizedDescription
            }
          }
          .accessibilityIdentifier("rss-smart-view-delete")
        }
        Spacer()
        Button("取消") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("rss-smart-view-cancel")
        Button("保存") {
          do {
            try onSave(builtSmartView())
            dismiss()
          } catch {
            errorMessage = error.localizedDescription
          }
        }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("rss-smart-view-save")
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(minWidth: 480, minHeight: 500)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-smart-view-editor-sheet")
  }

  private var hasActiveCriteria: Bool {
    unreadOnly
      || starredOnly
      || hasHighlights
      || hasAudioEnclosure
      || withinDaysOption > 0
      || !folderFilter.isEmpty
      || !Self.parseTags(tagsText).isEmpty
      || !queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func resetCriteria() {
    unreadOnly = false
    starredOnly = false
    hasHighlights = false
    hasAudioEnclosure = false
    withinDaysOption = 0
    folderFilter = ""
    tagsText = ""
    queryText = ""
  }

  static func appendingQueryToken(_ token: String, to current: String) -> String {
    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return token }
    return "\(trimmed) \(token)"
  }

  func builtSmartView() -> RSSSmartView {
    RSSSmartView(
      id: existingView?.id ?? UUID(),
      name: name,
      iconName: iconName,
      kind: existingView?.kind ?? .custom,
      unreadOnly: unreadOnly,
      starredOnly: starredOnly,
      hasHighlights: hasHighlights,
      hasAudioEnclosure: hasAudioEnclosure,
      publishedWithinDays: withinDaysOption > 0 ? withinDaysOption : nil,
      folder: folderFilter.nilIfEmpty,
      tags: Self.parseTags(tagsText),
      query: queryText,
      isBuiltIn: existingView?.isBuiltIn ?? false,
      sortOrder: existingView?.sortOrder ?? 100
    )
  }

  static func parseTags(_ raw: String) -> [String] {
    raw
      .replacingOccurrences(of: "，", with: ",")
      .split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }
}
