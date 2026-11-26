import SwiftUI

struct RSSArticleTOCBar: View {
  let headings: [RSSArticleHeading]
  let onSelectHeading: (RSSArticleHeading) -> Void
  @State private var isPopoverPresented = false

  var body: some View {
    if !headings.isEmpty {
      Button {
        isPopoverPresented.toggle()
      } label: {
        Label("目录 (\(headings.count))", systemImage: "list.bullet.indent")
          .font(.workbenchMetadata)
      }
      .buttonStyle(.bordered)
      .help("浏览当前文章的标题大纲并跳转")
      .accessibilityLabel("文章目录")
      .accessibilityIdentifier("rss-reader-toc-button")
      .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          Text("文章大纲")
            .font(.workbenchHeadline)
          ScrollView {
            VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
              ForEach(headings) { heading in
                Button {
                  onSelectHeading(heading)
                  isPopoverPresented = false
                } label: {
                  HStack(spacing: WorkbenchSpacing.tight) {
                    Text(heading.title)
                      .font(
                        heading.level <= 2
                          ? Font.workbenchBody.weight(.medium) : Font.workbenchMetadata
                      )
                      .foregroundStyle(
                        heading.level <= 2
                          ? AnyShapeStyle(.primary) : AnyShapeStyle(.workbenchSecondary)
                      )
                      .lineLimit(2)
                      .multilineTextAlignment(.leading)
                      .padding(.leading, headingIndentWidth(for: heading.level))
                    Spacer(minLength: 0)
                  }
                  .padding(.vertical, WorkbenchSpacing.tight)
                  .padding(.horizontal, WorkbenchSpacing.tight)
                  .contentShape(Rectangle())
                }
                .buttonStyle(WorkbenchFocusRingButtonStyle())
                .accessibilityIdentifier("rss-reader-toc-item-\(heading.id)")
              }
            }
          }
          .frame(maxHeight: 320)
        }
        .padding(WorkbenchSpacing.card)
        .frame(width: 300, alignment: .leading)
      }
    }
  }

  private func headingIndentWidth(for level: Int) -> CGFloat {
    switch level {
    case ...1:
      0
    case 2:
      WorkbenchSpacing.control
    case 3:
      WorkbenchSpacing.content
    default:
      WorkbenchSpacing.spacious
    }
  }
}
