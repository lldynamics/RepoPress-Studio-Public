import PublishingDomainContracts
import SwiftUI

struct WritingCalendarDayDetail: View {
  @Environment(\.locale) private var locale
  let day: WritingCalendarDay?
  let onOpenDraft: (UUID) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let day {
        Text(day.date.formatted(date: .complete, time: .omitted))
          .font(.workbenchSectionTitle)
        GroupBox {
          VStack(alignment: .leading, spacing: 8) {
            let articleTotalText = day.archivedArticles.count.formatted(.number.locale(locale))
            let writingUnitsText =
              day.archivedCurrentWritingUnits.map {
                $0.formatted(.number.locale(locale))
              } ?? String(localized: "未知")
            Text("当日发布日期归档").font(.workbenchBody.weight(.semibold))
            Text(
              "\(articleTotalText) 篇 · 当前总字数（已保存）\(writingUnitsText) 字/词"
            )
            .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
            articleRows(day.archivedArticles)
          }.frame(maxWidth: .infinity, alignment: .leading)
        }

      }
    }
    .font(.workbenchBody)
    .accessibilityIdentifier("writing-calendar-day-detail")
  }

  private func articleRows(_ articles: [WritingCalendarArticle]) -> some View {
    ForEach(articles) { article in
      Button {
        onOpenDraft(article.id)
      } label: {
        HStack {
          Text(title(article)).multilineTextAlignment(.leading)
          Spacer()
          Text("\(article.currentWritingUnits.formatted(.number.locale(locale))) 字/词")
            .foregroundStyle(.workbenchSecondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private func title(_ article: WritingCalendarArticle) -> String {
    article.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? String(localized: "未命名文章") : article.title
  }
}
