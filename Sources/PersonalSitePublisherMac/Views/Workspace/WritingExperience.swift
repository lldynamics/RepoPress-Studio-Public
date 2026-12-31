import SwiftUI

/// Opt-in presets only supply defaults for untouched preferences. A change made
/// independently of the preset belongs to the writer on subsequent switches.
enum WritingExperience: String, CaseIterable, Identifiable {
  case simple, blog, professional

  static let key = "writing.experience"
  private static let ownedKey = "writing.experienceManagedPreferences"
  var id: String { rawValue }

  var title: String {
    switch self {
    case .simple: String(localized: "简洁写作")
    case .blog: String(localized: "博客发布")
    case .professional: String(localized: "专业工作台")
    }
  }

  var detail: String {
    switch self {
    case .simple: String(localized: "保留文章列表和常用格式，AI 与发布可从更多工具打开。")
    case .blog: String(localized: "优先显示发布检查、文章摘要与封面。")
    case .professional: String(localized: "使用三栏布局、完整格式工具和文章信息。")
    }
  }

  var layout: String {
    switch self {
    case .simple: "writing"
    case .blog: "publish"
    case .professional: "standard"
    }
  }

  private var flags: [String: Bool] {
    [
      "writing.compactFormatting": self == .simple,
      "workspace.markdownCompactHeader": self == .simple,
      "writing.toolbarLabels": self != .simple,
      "writing.showSummary": self != .simple,
      "writing.showCover": self == .blog,
    ]
  }

  func choose(in defaults: UserDefaults = .standard) {
    let prior = defaults.string(forKey: Self.key).flatMap(Self.init(rawValue:))
    let managed = Set(defaults.stringArray(forKey: Self.ownedKey) ?? [])
    var owned: [String] = []
    for (key, value) in flags {
      if let current = defaults.object(forKey: key) {
        guard managed.contains(key), let old = prior?.flags[key], current as? Bool == old else {
          continue
        }
      }
      defaults.set(value, forKey: key)
      owned.append(key)
    }
    let startup = "writing.preferredLayout"
    if defaults.object(forKey: startup) == nil
      || (managed.contains(startup) && defaults.string(forKey: startup) == prior?.layout)
    {
      defaults.set(layout, forKey: startup)
      owned.append(startup)
    }
    defaults.set(owned.sorted(), forKey: Self.ownedKey)
    defaults.set(rawValue, forKey: Self.key)
  }
}

struct FirstRunWritingExperiencePicker: View {
  @AppStorage(WritingExperience.key) private var selection = ""

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Text("写作方式").font(.workbenchHeadline)
      ViewThatFits(in: .horizontal) {
        HStack { choices }
        VStack(alignment: .leading) { choices }
      }
      Text(
        WritingExperience(rawValue: selection)?.detail
          ?? String(localized: "可稍后从“写作布局”切换，已自定义的显示选项会保留。")
      )
      .font(.workbenchSupporting)
      .foregroundStyle(.workbenchSecondary)
      .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("first-run-writing-experience")
  }

  private var choices: some View {
    ForEach(WritingExperience.allCases) { mode in
      Button {
        mode.choose()
      } label: {
        Label(mode.title, systemImage: selection == mode.id ? "checkmark.circle.fill" : "circle")
      }
      .help(mode.detail)
      .accessibilityAddTraits(selection == mode.id ? .isSelected : [])
      .accessibilityIdentifier("first-run-experience-" + mode.id)
    }
  }
}

struct SimpleWritingToolsMenu: View {
  let publish: PublishCommandAction
  let assistant: () -> Void
  let checks: () -> Void

  var body: some View {
    Menu {
      Button("AI 助手", action: assistant)
      Button("查看发布检查", action: checks)
      Divider()
      Button("发布这篇…") { publish.publishCurrentArticle() }
        .disabled(!publish.canPublishCurrentArticle || publish.isBusy)
      Button("发布全部仓库改动…") { publish.publishAll() }
        .disabled(!publish.canPublishAll || publish.isBusy)
    } label: {
      Label("更多写作工具", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
    }
    .help("更多写作工具")
    .accessibilityIdentifier("simple-writing-tools")
  }
}
