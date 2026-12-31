import SwiftUI

struct WritingHomeView: View {
  struct Article: Identifiable {
    let id: UUID
    let title: String
    let updated: Date
    let isLocal: Bool
    let isReady: Bool
    let needsReview: Bool
    let due: Date?
    var issue: Issue? = nil

    static func newer(_ lhs: Article, _ rhs: Article) -> Bool {
      lhs.updated == rhs.updated ? lhs.id.uuidString < rhs.id.uuidString : lhs.updated > rhs.updated
    }
  }

  enum Issue {
    case save, publish

    var name: String {
      switch self {
      case .save: String(localized: "项目写入失败")
      case .publish: String(localized: "发布失败")
      }
    }
  }

  enum SectionKind: String, Identifiable {
    case urgent, recent, review, ready, overdue
    var id: String { rawValue }
    var title: String {
      switch self {
      case .urgent: String(localized: "需要处理")
      case .recent: String(localized: "最近编辑")
      case .review: String(localized: "待核对")
      case .ready: String(localized: "待发布")
      case .overdue: String(localized: "超过 90 天未更新")
      }
    }

    var icon: String {
      switch self {
      case .urgent: "exclamationmark.triangle"
      case .recent: "clock"
      case .review: "checklist"
      case .ready: "paperplane"
      case .overdue: "calendar"
      }
    }

    func includes(_ article: Article, cutoff: Date) -> Bool {
      switch self {
      case .urgent: article.issue != nil
      case .recent: true
      case .review: article.needsReview
      case .ready: !article.isLocal && article.isReady
      case .overdue: !article.isLocal && article.updated < cutoff
      }
    }

    func all(in articles: [Article], cutoff: Date) -> [Article] {
      articles.filter { includes($0, cutoff: cutoff) }.sorted(by: Article.newer)
    }
  }

  struct Group {
    private(set) var count = 0
    private(set) var rows: [Article] = []

    mutating func add(_ article: Article) {
      count += 1
      let position = rows.firstIndex { Article.newer(article, $0) } ?? rows.count
      guard position < 5 else { return }
      rows.insert(article, at: position)
      if rows.count > 5 { rows.removeLast() }
    }
  }

  struct Summary {
    var urgent = Group()
    var recent = Group()
    var ready = Group()
    var review = Group()
    var overdue = Group()

    init(_ articles: [Article], cutoff: Date) {
      for article in articles {
        if SectionKind.urgent.includes(article, cutoff: cutoff) { urgent.add(article) }
        recent.add(article)
        if SectionKind.review.includes(article, cutoff: cutoff) { review.add(article) }
        if SectionKind.ready.includes(article, cutoff: cutoff) { ready.add(article) }
        if SectionKind.overdue.includes(article, cutoff: cutoff) { overdue.add(article) }
      }
    }
  }

  @Environment(\.workbenchAccentColor) private var accent
  let articles: [Article]
  let scope: String
  let isLocal: Bool
  let hasRepository: Bool
  let canResume: Bool
  let resume: () -> Void
  let open: (UUID) -> Void
  let create: () -> Void
  let importSite: () -> Void
  let recoveryCount: Int
  let showRecovery: () -> Void
  let saveFailed: Bool
  let writeProtected: Bool
  let resolveSave: () -> Void
  @State private var expanded: SectionKind?

  var body: some View {
    let cutoff =
      Calendar.current.date(
        byAdding: .day, value: -90, to: Calendar.current.startOfDay(for: Date()))
      ?? Date.distantPast
    let summary = Summary(articles, cutoff: cutoff)
    ScrollView {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.spacious) {
        HStack(spacing: WorkbenchSpacing.content) {
          StudioIllustration(asset: .typewriter, size: 74, fallback: "square.and.pencil")
          VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
            Text("写作首页").font(.workbenchTitle2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(verbatim: scope).font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
            if articles.isEmpty {
              Text("从一篇草稿开始，最近编辑的文章会显示在这里。")
                .font(.workbenchSupporting).fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        .padding(WorkbenchSpacing.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          accent.opacity(0.065), in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel))
        if recoveryCount > 0 || saveFailed || writeProtected { recoveryActions }
        if summary.urgent.count > 0 { section(.urgent, summary.urgent) }
        ViewThatFits(in: .horizontal) {
          HStack { actions(summary.recent.rows.first) }
          VStack(alignment: .leading) { actions(summary.recent.rows.first) }
        }
        if articles.isEmpty {
          emptyState
        } else {
          section(.recent, summary.recent)
          LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 290), spacing: WorkbenchSpacing.card)],
            alignment: .leading, spacing: WorkbenchSpacing.card
          ) {
            section(.review, summary.review)
            if !isLocal { section(.ready, summary.ready) }
          }
          HStack(spacing: WorkbenchSpacing.control) {
            Label("文章总数", systemImage: "doc.text")
            Text(summary.recent.count, format: .number).monospacedDigit()
            if !isLocal {
              Divider()
              Text("待发布")
              Text(summary.ready.count, format: .number).monospacedDigit()
            }
          }
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
          if !isLocal { section(.overdue, summary.overdue) }
        }
      }
      .padding(WorkbenchSpacing.spacious)
      .frame(maxWidth: 920, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("writing-home")
    .sheet(item: $expanded) { kind in
      VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
        HStack {
          Label(kind.title, systemImage: kind.icon).font(.workbenchHeadline)
          Spacer()
          Button("关闭") { expanded = nil }.keyboardShortcut(.cancelAction)
        }
        Text(verbatim: scope).foregroundStyle(.workbenchSecondary)
        List(kind.all(in: articles, cutoff: cutoff)) { item in
          row(item, kind: kind)
        }
      }
      .padding(WorkbenchSpacing.content)
      .frame(minWidth: 420, idealWidth: 540, minHeight: 300, idealHeight: 440)
      .accessibilityIdentifier("writing-home-all-" + kind.id)
    }
  }

  private var recoveryActions: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      if recoveryCount > 0 {
        Button(action: showRecovery) {
          Label("核对未保存草稿", systemImage: "clock.arrow.circlepath")
          Text(recoveryCount, format: .number).monospacedDigit()
        }
        .accessibilityIdentifier("writing-home-recovery")
      }
      if saveFailed || writeProtected {
        Label(
          writeProtected ? String(localized: "工作区处于只读恢复状态") : String(localized: "工作区保存失败"),
          systemImage: "exclamationmark.triangle"
        )
        .foregroundStyle(WorkbenchTheme.risk)
        Button(
          writeProtected ? String(localized: "查看备份与恢复") : String(localized: "重试保存"),
          action: resolveSave
        )
        .accessibilityIdentifier("writing-home-resolve-save")
      }
    }
  }

  @ViewBuilder
  private func actions(_ latest: Article?) -> some View {
    if let latest {
      Button("继续写作") {
        if canResume { resume() } else { open(latest.id) }
      }
      .workbenchProminentActionStyle()
      .accessibilityIdentifier("writing-home-resume")
    }
    Button(action: create) {
      Label(
        isLocal ? String(localized: "新建仅本地草稿") : String(localized: "新建 Markdown 草稿"),
        systemImage: "square.and.pencil")
    }
    .accessibilityIdentifier(isLocal ? "create-general-draft" : "create-markdown-draft")
  }

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      Text(isLocal ? String(localized: "还没有仅本地草稿") : String(localized: "暂无可展示的文章"))
        .font(.workbenchHeadline)
      if isLocal {
        Text("仅本地草稿不会直接发布到站点，适合存放跨站点灵感与通用底稿。")
      } else {
        Button(action: importSite) {
          Label(
            hasRepository ? String(localized: "前往站点页扫描导入") : String(localized: "选择本地站点仓库"),
            systemImage: "arrow.triangle.2.circlepath")
        }
        .accessibilityIdentifier("select-local-site-repository")
      }
    }
  }

  private func section(_ kind: SectionKind, _ items: Group) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Image(systemName: kind.icon)
          .foregroundStyle(kind == .urgent ? WorkbenchTheme.risk : accent)
          .accessibilityHidden(true)
        Text(kind.title).font(.workbenchHeadline).accessibilityAddTraits(.isHeader)
        Text(items.count, format: .number).monospacedDigit().foregroundStyle(.workbenchSecondary)
        Spacer()
        if items.count > 0 {
          Button("查看全部") { expanded = kind }
            .buttonStyle(.link)
            .accessibilityIdentifier("writing-home-show-all-" + kind.id)
        }
      }
      Divider()
      if items.rows.isEmpty {
        HStack(spacing: WorkbenchSpacing.control) {
          StudioIllustration(
            asset: kind == .overdue ? .calendar : .check, size: 38, fallback: kind.icon)
          Text("暂无").font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
        }
      }
      ForEach(items.rows) { item in row(item, kind: kind) }
      Spacer(minLength: 0)
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(
      WorkbenchBackgroundStyle.card, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
  }

  private func row(_ item: Article, kind: SectionKind) -> some View {
    Button {
      expanded = nil
      open(item.id)
    } label: {
      HStack {
        Text(verbatim: item.title).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: WorkbenchSpacing.control)
        if kind == .urgent, let issue = item.issue {
          Text(issue.name).font(.workbenchMetadata).foregroundStyle(WorkbenchTheme.risk)
        } else {
          Text(
            kind == .review ? item.due ?? item.updated : item.updated,
            format: .dateTime.month().day()
          )
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        }
      }
      .frame(minHeight: 24)
      .contentShape(Rectangle())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .help(item.title)
    .accessibilityIdentifier("writing-home-article-" + kind.icon + "-" + item.id.uuidString)
  }
}
