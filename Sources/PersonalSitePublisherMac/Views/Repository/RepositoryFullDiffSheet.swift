import AppKit
import PublishingWorkbenchCore
import SwiftUI

enum RepositoryDiffPresentation {
  enum LineKind: Equatable, Sendable {
    case metadata
    case hunkHeader
    case addition
    case deletion
    case context
  }

  struct Line: Identifiable, Equatable, Sendable {
    let id: Int
    let kind: LineKind
    let text: String
  }

  struct Summary: Equatable, Sendable {
    let addedCount: Int
    let removedCount: Int
    let lines: [Line]
  }

  static func parse(_ rawDiff: String, hunksOnly: Bool = false) -> Summary {
    guard !rawDiff.isEmpty else {
      return Summary(addedCount: 0, removedCount: 0, lines: [])
    }
    var added = 0
    var removed = 0
    let parsedLines =
      rawDiff
      .split(separator: "\n", omittingEmptySubsequences: false)
      .enumerated()
      .map { index, substring -> Line in
        let line = String(substring)
        let kind: LineKind
        if line.hasPrefix("diff --git ")
          || line.hasPrefix("index ")
          || (!hunksOnly && (line.hasPrefix("--- ") || line.hasPrefix("+++ ")))
          || line.hasPrefix("new file mode ")
          || line.hasPrefix("deleted file mode ")
        {
          kind = .metadata
        } else if line.hasPrefix("@@") {
          kind = .hunkHeader
        } else if line.hasPrefix("+") {
          kind = .addition
          added += 1
        } else if line.hasPrefix("-") {
          kind = .deletion
          removed += 1
        } else {
          kind = .context
        }
        return Line(id: index, kind: kind, text: line)
      }
    return Summary(addedCount: added, removedCount: removed, lines: parsedLines)
  }

  static func filteredLines(_ lines: [Line], searchText: String) -> [Line] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return lines }
    return lines.filter {
      $0.text.range(
        of: query,
        options: [.caseInsensitive, .diacriticInsensitive],
        range: nil,
        locale: .autoupdatingCurrent
      ) != nil
    }
  }
}

struct RepositoryFullDiffSheet: View {
  let file: RepositoryChangedFile
  let profile: SiteProfile
  let source: RepositoryChangedFileSource
  let upstreamName: String?
  @State private var diff: String?
  @State private var parsedSummary: RepositoryDiffPresentation.Summary?
  @State private var searchText = ""
  @State private var wrapsLines = false
  @State private var didCopyDiff = false
  @State private var didCopyPath = false
  @State private var errorMessage: String?
  @Environment(\.dismiss) private var dismiss

  private var existingLocalFileURL: URL? {
    guard let rootURL = profile.localRepositoryRootURL else { return nil }
    let candidate = rootURL.appendingPathComponent(file.path)
    return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      headerSection

      if let errorMessage {
        Text(errorMessage)
          .foregroundStyle(.workbenchSecondary)
          .textSelection(.enabled)
      } else if let diff, let parsedSummary {
        if diff.isEmpty {
          Text("没有可显示的文本差异。")
            .foregroundStyle(.workbenchSecondary)
        } else {
          searchBar(summary: parsedSummary)
          diffBody(summary: parsedSummary)
        }
      } else {
        ProgressView("正在读取差异…")
      }
      Spacer(minLength: 0)
      HStack {
        Spacer()
        Button("完成") { dismiss() }
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(WorkbenchSpacing.page)
    .frame(minWidth: 680, idealWidth: 920, minHeight: 500, idealHeight: 680)
    .onExitCommand { dismiss() }
    .task {
      do {
        guard source != .remote || upstreamName != nil else {
          throw RepositoryFullDiffError.unavailable
        }
        let file = file
        let profile = profile
        let upstreamName = upstreamName
        let loadedDiff = try await Task.detached(priority: .utility) {
          let raw = try LocalRepositoryService().fullDiff(
            for: file, profile: profile, upstreamName: upstreamName
          )
          return (raw, RepositoryDiffPresentation.parse(raw))
        }.value
        try Task.checkCancellation()
        diff = loadedDiff.0
        parsedSummary = loadedDiff.1
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled else { return }
        errorMessage = error.localizedDescription
      }
    }
  }

  private var headerSection: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      HStack(spacing: WorkbenchSpacing.control) {
        Text("完整差异")
          .font(.workbenchHeadline)

        if let parsedSummary, !parsedSummary.lines.isEmpty {
          let addedText = parsedSummary.addedCount.formatted()
          let removedText = parsedSummary.removedCount.formatted()
          Text(verbatim: "+\(addedText)")
            .font(.workbenchMetadata.monospacedDigit().weight(.semibold))
            .foregroundStyle(WorkbenchTheme.success)
            .padding(.horizontal, WorkbenchSpacing.icon)
            .padding(.vertical, WorkbenchSpacing.tight)
            .background(WorkbenchTheme.success.opacity(0.10), in: Capsule())

          Text(verbatim: "−\(removedText)")
            .font(.workbenchMetadata.monospacedDigit().weight(.semibold))
            .foregroundStyle(WorkbenchTheme.risk)
            .padding(.horizontal, WorkbenchSpacing.icon)
            .padding(.vertical, WorkbenchSpacing.tight)
            .background(WorkbenchTheme.risk.opacity(0.10), in: Capsule())
        }

        Spacer()

        if let existingLocalFileURL {
          Button {
            NSWorkspace.shared.activateFileViewerSelecting([existingLocalFileURL])
          } label: {
            Label("在访达中显示", systemImage: "folder")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityIdentifier("repository-full-diff-reveal-in-finder")
        }

        if let diff, !diff.isEmpty {
          Button {
            ClipboardWriter.copy(
              diff,
              successMessage: String(localized: "已复制完整差异。"),
              announce: EditorAccessibilityAnnouncementCenter.announce
            ) { _ in
              didCopyDiff = true
              Task { @MainActor in
                do {
                  try await Task.sleep(for: .milliseconds(1500))
                } catch {
                  return
                }
                didCopyDiff = false
              }
            }
          } label: {
            if didCopyDiff {
              Label("已复制差异", systemImage: "checkmark")
                .foregroundStyle(WorkbenchTheme.success)
            } else {
              Label("复制差异", systemImage: "doc.on.doc")
            }
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityIdentifier("repository-full-diff-copy-diff")
        }
      }

      HStack(spacing: WorkbenchSpacing.control) {
        Text(file.path)
          .font(.workbenchMetadata.monospaced())
          .foregroundStyle(.workbenchSecondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)

        Button {
          ClipboardWriter.copy(
            file.path,
            successMessage: String(localized: "已复制文件路径。"),
            announce: EditorAccessibilityAnnouncementCenter.announce
          ) { _ in
            didCopyPath = true
            Task { @MainActor in
              do {
                try await Task.sleep(for: .milliseconds(1500))
              } catch {
                return
              }
              didCopyPath = false
            }
          }
        } label: {
          if didCopyPath {
            Label("已复制", systemImage: "checkmark")
              .foregroundStyle(WorkbenchTheme.success)
          } else {
            Label("复制路径", systemImage: "doc.on.doc")
          }
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle())
        .font(.workbenchMetadata)
        .accessibilityIdentifier("repository-full-diff-copy-path")
      }
    }
  }

  private func searchBar(summary: RepositoryDiffPresentation.Summary) -> some View {
    let visibleCount = RepositoryDiffPresentation.filteredLines(
      summary.lines, searchText: searchText
    ).count
    let visibleCountText = visibleCount.formatted()
    return HStack(spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.icon) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.workbenchSecondary)
          .accessibilityHidden(true)
        TextField("在差异中筛选行", text: $searchText)
          .textFieldStyle(.plain)
          .accessibilityLabel("在差异中筛选行")
          .accessibilityIdentifier("repository-full-diff-search")
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
              .frame(minWidth: 24, minHeight: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle())
          .help("清空差异筛选")
          .accessibilityLabel("清空差异筛选")
          .accessibilityIdentifier("repository-full-diff-search-clear")
        }
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.icon)
      .background(
        WorkbenchBackgroundStyle.control,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )

      if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Text("匹配 \(visibleCountText) 行")
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
      }

      Toggle("自动换行", isOn: $wrapsLines)
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .font(.workbenchMetadata)
    }
  }

  @ViewBuilder
  private func diffBody(summary: RepositoryDiffPresentation.Summary) -> some View {
    let filtered = RepositoryDiffPresentation.filteredLines(
      summary.lines, searchText: searchText
    )
    if filtered.isEmpty {
      EmptyStateView(
        title: "没有匹配的差异行",
        systemImage: "magnifyingglass",
        density: .compactPane,
        actionTitle: "清空差异筛选",
        actionSystemImage: "xmark.circle"
      ) {
        searchText = ""
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if wrapsLines {
      ScrollView(.vertical) {
        diffLinesStack(filtered, wrapsLines: true)
      }
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
      )
      .accessibilityElement(children: .contain)
      .accessibilityLabel("完整差异")
      .accessibilityIdentifier("repository-full-diff-content")
    } else {
      GeometryReader { geometry in
        ScrollView([.horizontal, .vertical]) {
          diffLinesStack(filtered, wrapsLines: false)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: geometry.size.width, alignment: .leading)
        }
      }
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
      )
      .accessibilityElement(children: .contain)
      .accessibilityLabel("完整差异")
      .accessibilityIdentifier("repository-full-diff-content")
    }
  }

  private func diffLinesStack(
    _ lines: [RepositoryDiffPresentation.Line],
    wrapsLines: Bool
  ) -> some View {
    LazyVStack(alignment: .leading, spacing: 1) {
      ForEach(lines) { line in
        HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
          Text(verbatim: "\(line.id + 1)")
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
            .frame(minWidth: 38, alignment: .trailing)
            .accessibilityHidden(true)
          Text(verbatim: line.text.isEmpty ? " " : line.text)
            .font(.workbenchBody.monospaced())
            .foregroundStyle(foregroundColor(for: line.kind))
            .fixedSize(horizontal: !wrapsLines, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, WorkbenchSpacing.icon)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(backgroundColor(for: line.kind))
      }
    }
    .textSelection(.enabled)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func foregroundColor(for kind: RepositoryDiffPresentation.LineKind) -> Color {
    switch kind {
    case .addition:
      WorkbenchTheme.success
    case .deletion:
      WorkbenchTheme.risk
    case .hunkHeader:
      WorkbenchTheme.info
    case .metadata:
      WorkbenchTheme.secondaryText
    case .context:
      .primary
    }
  }

  private func backgroundColor(for kind: RepositoryDiffPresentation.LineKind) -> Color {
    switch kind {
    case .addition:
      WorkbenchTheme.success.opacity(0.08)
    case .deletion:
      WorkbenchTheme.risk.opacity(0.08)
    case .hunkHeader:
      WorkbenchTheme.info.opacity(0.08)
    case .metadata, .context:
      .clear
    }
  }
}
