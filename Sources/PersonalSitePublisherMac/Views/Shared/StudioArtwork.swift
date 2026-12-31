import SwiftUI

/// Bundle assets are decorative. Actions, labels and fallbacks remain native controls.
enum StudioArtwork: String, CaseIterable {
  case notebook, box, world, typewriter, pictures, books, radio, folder, search, check, chat,
    calendar
  case lake, journal, arch, paper, coast, camera, lamp, camp
  case publish, layers, branches, compress, index, cloud

  static let covers: [Self] = [.lake, .journal, .arch, .paper, .coast, .camera, .lamp, .camp]
  static let diagrams: [Self] = [.publish, .layers, .branches, .compress, .index, .cloud]

  var url: URL? {
    let ext = Self.covers.contains(self) || Self.diagrams.contains(self) ? "jpg" : "png"
    let name = "studio-" + rawValue
    if let root = Bundle.main.resourceURL,
      let package = Bundle(
        url: root.appendingPathComponent("PersonalSitePublisherMac_PersonalSitePublisherMac.bundle")
      ),
      let resource = package.url(forResource: name, withExtension: ext)
    {
      return resource
    }
    guard Bundle.main.bundleURL.pathExtension != "app" else { return nil }
    return Bundle.module.url(forResource: name, withExtension: ext)
  }

  @MainActor private static let cache = NSCache<NSString, NSImage>()

  @MainActor var image: NSImage? {
    let key = rawValue as NSString
    if let image = Self.cache.object(forKey: key) { return image }
    guard let url, let image = NSImage(contentsOf: url) else { return nil }
    Self.cache.setObject(image, forKey: key)
    return image
  }

  static func emptyState(for symbol: String) -> Self? {
    switch symbol {
    case "photo", "photo.on.rectangle", "photo.stack", "photo.on.rectangle.angled": .pictures
    case "books.vertical", "book.closed", "book", "book.pages": .books
    case "dot.radiowaves.left.and.right", "antenna.radiowaves.left.and.right", "newspaper": .radio
    case "tray", "folder.badge.questionmark", "folder", "folder.badge.plus", "tray.full",
      "archivebox":
      .folder
    case "magnifyingglass", "doc.text.magnifyingglass", "text.magnifyingglass": .search
    case "checkmark.circle", "checklist", "checkmark.seal": .check
    case "bubble.left.and.bubble.right", "bubble.left", "sparkles", "text.bubble": .chat
    case "calendar", "calendar.badge.clock", "clock.arrow.circlepath": .calendar
    case "doc", "doc.text", "square.and.pencil": .typewriter
    default: nil
    }
  }
}

struct StudioIllustration: View {
  let asset: StudioArtwork
  let size: CGFloat
  let fallback: String

  var body: some View {
    Group {
      if let image = asset.image {
        Image(nsImage: image).resizable().scaledToFit()
      } else {
        Image(systemName: fallback).font(.workbenchTitle2).foregroundStyle(.workbenchSecondary)
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
    .allowsHitTesting(false)
  }
}
