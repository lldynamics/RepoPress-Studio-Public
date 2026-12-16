import SwiftUI

extension View {
  func reviewingAIRewrite(_ review: AIRewriteReview?) -> some View {
    modifier(AIRewriteReviewNotice(review: review))
  }
}

extension AIRewriteReview.Kind {
  fileprivate var title: String {
    switch self {
    case .date: String(localized: "日期")
    case .quantity: String(localized: "数值与单位")
    case .link: String(localized: "链接")
    case .image: String(localized: "图片路径")
    case .code: String(localized: "代码")
    }
  }
}

private struct AIRewriteReviewNotice: ViewModifier {
  let review: AIRewriteReview?
  @State private var completed: AIRewriteReview?
  @State private var changes: [AIRewriteReview.Change] = []
  @State private var showingDetails = false

  func body(content: Content) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      if completed == review, !changes.isEmpty {
        Button {
          showingDetails = true
        } label: {
          Label(
            String(
              format: String(localized: "请核对改动的%@"),
              changes.map { $0.kind.title }.formatted(.list(type: .and))
            ),
            systemImage: "exclamationmark.triangle"
          )
          .font(.workbenchMetadata.weight(.medium))
          .foregroundStyle(WorkbenchTheme.warning)
          .multilineTextAlignment(.leading)
        }
        .buttonStyle(.link)
        .accessibilityIdentifier("ai-rewrite-review-details")
        .popover(isPresented: $showingDetails) {
          AIRewriteReviewDetails(changes: changes)
        }
      }
      content
    }
    .task(id: review) {
      showingDetails = false
      guard let review else {
        completed = nil
        changes = []
        return
      }
      let result = await review.changes()
      guard !Task.isCancelled else { return }
      completed = review
      changes = result
    }
  }
}

struct AIRewriteReviewDetails: View {
  let changes: [AIRewriteReview.Change]

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Text("核对关键信息")
        .font(.workbenchHeadline)
      Text("仅在本机比对文字变化，未核实内容是否准确。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          ForEach(changes, id: \.kind) { change in
            Divider()
            Text(change.kind.title)
              .font(.workbenchBody.weight(.semibold))
            HStack(alignment: .top, spacing: WorkbenchSpacing.card) {
              column("修改前", values: change.removed)
              column("建议修改", values: change.added)
            }
          }
        }
        .textSelection(.enabled)
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(width: 490, height: 330)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ai-rewrite-review-comparison")
  }

  private func column(_ title: LocalizedStringKey, values: [String]) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      Text(title)
        .font(.workbenchMetadata.weight(.medium))
        .foregroundStyle(.workbenchSecondary)
      Text(verbatim: values.isEmpty ? "—" : values.joined(separator: "\n"))
        .font(.workbenchBody.monospaced())
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
