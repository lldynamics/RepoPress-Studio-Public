import AppKit
import Foundation
import PublishingKnowledgeCore
import SwiftUI

struct RSSSubscriptionDiscovery: Identifiable, Equatable {
  let id: UUID
  let sourceURL: URL
  let feedURLs: [URL]

  init(sourceURL: URL, feedURLs: [URL]) {
    id = UUID()
    self.sourceURL = sourceURL
    var seen = Set<URL>()
    self.feedURLs = feedURLs.filter { seen.insert($0).inserted }
  }

  var primaryURL: URL? { feedURLs.first }

  var alternativeURLs: [URL] { Array(feedURLs.dropFirst()) }
}

struct RSSSubscriptionDiscoveryView: View {
  @Environment(\.dismiss) private var dismiss
  let discovery: RSSSubscriptionDiscovery
  let onCancel: () -> Void
  let onAdd: ([URL]) -> Void
  @State private var selectedURLs: Set<URL>
  @State private var copiedFeedURL: URL?

  init(
    discovery: RSSSubscriptionDiscovery,
    onCancel: @escaping () -> Void,
    onAdd: @escaping ([URL]) -> Void
  ) {
    self.discovery = discovery
    self.onCancel = onCancel
    self.onAdd = onAdd
    _selectedURLs = State(initialValue: Set(discovery.feedURLs.prefix(1)))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("发现结果", systemImage: "dot.radiowaves.left.and.right")
        .font(.workbenchTitle2.weight(.semibold))

      HStack(alignment: .firstTextBaseline) {
        Text(
          String(
            format: String(localized: "在 %@ 找到 %lld 个 RSS / Atom 订阅。"),
            sourceDisplayName,
            Int64(discovery.feedURLs.count)
          )
        )
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)

        Spacer()

        if discovery.feedURLs.count > 1 {
          let selectedAll = selectedURLs.count == discovery.feedURLs.count
          Button(selectedAll ? "取消全选" : "选择全部") {
            if selectedAll {
              selectedURLs.removeAll()
            } else {
              selectedURLs = Set(discovery.feedURLs)
            }
          }
          .buttonStyle(.borderless)
          .accessibilityIdentifier("rss-discovery-select-all")
        }
      }

      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if let primaryURL = discovery.primaryURL {
            candidateRow(primaryURL, title: "推荐订阅")
          }

          if !discovery.alternativeURLs.isEmpty {
            Text("该站还发现了其他订阅")
              .font(.workbenchHeadline)
              .padding(.top, WorkbenchSpacing.tight)

            ForEach(discovery.alternativeURLs, id: \.self) { url in
              candidateRow(url, title: "其他订阅")
            }
          }
        }
        .padding(WorkbenchSpacing.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          .quaternary.opacity(0.14), in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
        )
      }
      .frame(maxHeight: 300)

      HStack {
        Text(
          String(
            format: String(localized: "已选择 %lld 个订阅"),
            Int64(selectedURLs.count)
          )
        )
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        Spacer()
        Button("取消", role: .cancel) {
          onCancel()
          dismiss()
        }
        .keyboardShortcut(.cancelAction)
        Button(
          String(
            format: String(localized: "添加选中的 %lld 个订阅"),
            Int64(selectedURLs.count)
          )
        ) {
          onAdd(selectedFeedURLs)
          dismiss()
        }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .disabled(selectedURLs.isEmpty)
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(minWidth: 560, minHeight: 420)
    .onExitCommand {
      onCancel()
      dismiss()
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-subscription-discovery")
  }

  private var sourceDisplayName: String {
    discovery.sourceURL.host ?? discovery.sourceURL.absoluteString
  }

  private var selectedFeedURLs: [URL] {
    discovery.feedURLs.filter { selectedURLs.contains($0) }
  }

  private func candidateRow(_ url: URL, title: LocalizedStringKey) -> some View {
    HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
      Toggle(isOn: selectionBinding(for: url)) {
        VStack(alignment: .leading, spacing: 3) {
          Text(title)
            .font(.workbenchMetadata.weight(.medium))
          Text(verbatim: url.absoluteString)
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(2)
            .textSelection(.enabled)
        }
      }
      .toggleStyle(.checkbox)
      .accessibilityLabel(title)
      .accessibilityValue(Text(verbatim: url.absoluteString))

      Spacer(minLength: 0)

      Button {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        copiedFeedURL = url
      } label: {
        if copiedFeedURL == url {
          Label("已复制", systemImage: "checkmark")
            .foregroundStyle(WorkbenchTheme.success)
        } else {
          Label("复制地址", systemImage: "doc.on.doc")
        }
      }
      .buttonStyle(.borderless)
      .font(.workbenchMetadata)
    }
  }

  private func selectionBinding(for url: URL) -> Binding<Bool> {
    Binding(
      get: { selectedURLs.contains(url) },
      set: { isSelected in
        if isSelected {
          selectedURLs.insert(url)
        } else {
          selectedURLs.remove(url)
        }
      }
    )
  }
}
