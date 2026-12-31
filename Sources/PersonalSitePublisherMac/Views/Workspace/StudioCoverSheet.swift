import AppKit
import SwiftUI

enum StudioCoverTheme: String, CaseIterable, Identifiable {
  case lake, journal, paper, camp
  var id: String { rawValue }

  var name: String {
    switch self {
    case .lake: String(localized: "晨雾")
    case .journal: String(localized: "手记")
    case .paper: String(localized: "折页")
    case .camp: String(localized: "星夜")
    }
  }

  var artwork: StudioArtwork {
    switch self {
    case .lake: .lake
    case .journal: .journal
    case .paper: .paper
    case .camp: .camp
    }
  }
}

/// Render at a fixed pixel size regardless of the display scale and app appearance.
struct StudioCoverCard: View {
  let theme: StudioCoverTheme
  let title: String
  let site: String

  var body: some View {
    ZStack {
      Color(red: 0.065, green: 0.18, blue: 0.17)
      if let image = theme.artwork.image {
        Image(nsImage: image).resizable().scaledToFill()
      }
      switch theme {
      case .lake:
        LinearGradient(
          colors: [.clear, .black.opacity(0.83)], startPoint: .top, endPoint: .bottom)
        lettering()
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
          .padding(WorkbenchSpacing.spacious * 3)
      case .journal:
        lettering()
          .foregroundStyle(Color(red: 0.22, green: 0.15, blue: 0.10))
          .padding(WorkbenchSpacing.control * 7)
          .frame(width: 678, height: 510, alignment: .leading)
          .background(Color(red: 1, green: 0.98, blue: 0.92).opacity(0.94))
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.leading, WorkbenchSpacing.page * 3)
      case .paper:
        Color.black.opacity(0.53)
        Rectangle().strokeBorder(.white.opacity(0.74), lineWidth: 2).padding(
          WorkbenchSpacing.icon * 7)
        lettering(centered: true)
          .foregroundStyle(.white).padding(WorkbenchSpacing.control * 11)
      case .camp:
        LinearGradient(
          colors: [.black.opacity(0.63), .clear], startPoint: .top, endPoint: .bottom)
        lettering(centered: true)
          .foregroundStyle(.white)
          .shadow(color: .black.opacity(0.6), radius: 8, y: 2)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          .padding(WorkbenchSpacing.spacious * 3)
      }
    }
    .frame(width: 1200, height: 630)
    .clipped()
    .environment(\.colorScheme, .light)
  }

  private func lettering(centered: Bool = false) -> some View {
    VStack(alignment: centered ? .center : .leading, spacing: WorkbenchSpacing.spacious) {
      Text(verbatim: site)
        .font(.workbenchCoverSite).tracking(3)
        .lineLimit(theme == .journal ? 2 : 1).minimumScaleFactor(0.65)
      if theme == .journal || theme == .paper {
        Rectangle().frame(width: 72, height: 4)
      }
      Text(verbatim: title)
        .font(.workbenchCoverTitle(for: theme))
        .multilineTextAlignment(centered ? .center : .leading)
        .lineLimit(theme == .journal ? 4 : 3).minimumScaleFactor(0.52)
    }
  }

  @MainActor
  func png() throws -> Data {
    let renderer = ImageRenderer(content: self)
    renderer.scale = 1
    guard let image = renderer.cgImage,
      let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { throw CocoaError(.fileWriteUnknown) }
    return data
  }
}

struct StudioCoverSheet: View {
  let title: String
  let site: String
  let save: (Data) async throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var theme: StudioCoverTheme = .lake
  @State private var failure: String?
  @State private var saving = false

  private var card: StudioCoverCard {
    StudioCoverCard(theme: theme, title: title, site: site)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("制作分享封面").font(.workbenchTitle2.weight(.semibold))
      Picker("封面样式", selection: $theme) {
        ForEach(StudioCoverTheme.allCases) { style in Text(style.name).tag(style) }
      }
      .pickerStyle(.segmented)
      card.scaleEffect(0.45).frame(width: 540, height: 283.5)
        .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
      Text("新封面会作为 1200 × 630 图片加入文章，原图仍保留在附件中。")
        .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
      if let failure { Text(verbatim: failure).foregroundStyle(WorkbenchTheme.risk) }
      HStack {
        Spacer()
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("设为封面") {
          saving = true
          Task { await apply() }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .disabled(saving)
    .interactiveDismissDisabled(saving)
  }

  @MainActor
  private func apply() async {
    defer { saving = false }
    do {
      try await save(card.png())
      dismiss()
    } catch {
      failure = error.localizedDescription
    }
  }
}
