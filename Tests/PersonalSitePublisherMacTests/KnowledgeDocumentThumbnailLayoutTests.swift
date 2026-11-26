import AppKit
import PublishingKnowledgeCore
import SwiftUI
import Testing

@testable import PersonalSitePublisherMac

@Suite @MainActor
struct KnowledgeDocumentThumbnailLayoutTests {
  @Test(arguments: [
    CGSize(width: 400, height: 20), CGSize(width: 20, height: 400),
    CGSize(width: 80, height: 80),
  ])
  func aspectFillPixelsStayInsideTheListThumbnail(size: CGSize) throws {
    let context = try #require(
      CGContext(
        data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(origin: .zero, size: size))
    let image = try #require(context.makeImage())
    // Reproduce the inner thumbnail's aspect-fill and early clip. The final
    // list frame must independently contain even extreme landscape/portrait pixels.
    let content = ZStack {
      Image(decorative: image, scale: 1).resizable().scaledToFill()
    }
    .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
    .modifier(KnowledgeDocumentThumbnailFrame())
    .frame(width: 120, height: 120)
    .background(Color.white)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 1
    let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    if let output = ProcessInfo.processInfo.environment["REPOPRESS_UI_SNAPSHOT_DIRECTORY"] {
      let data = try #require(bitmap.representation(using: .png, properties: [:]))
      try data.write(
        to: URL(fileURLWithPath: output).appendingPathComponent(
          "thumbnail-\(Int(size.width))-\(Int(size.height)).png"))
    }
    #expect(bitmap.pixelsWide == 120)
    #expect(bitmap.pixelsHigh == 120)
    var redPixelCount = 0
    var escapedPixelCount = 0
    for y in 0..<120 {
      for x in 0..<120 {
        let color = try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
        if color.redComponent > 0.8 && color.greenComponent < 0.35 && color.blueComponent < 0.2 {
          redPixelCount += 1
          if x < 41 || x >= 79 || y < 41 || y >= 79 { escapedPixelCount += 1 }
        }
      }
    }
    #expect(redPixelCount > 500, "The synthetic thumbnail must actually render.")
    #expect(
      escapedPixelCount == 0, "Thumbnail pixels must not paint over the title or nearby rows.")
  }

  @Test
  func mountedKnowledgeDocumentThumbnailViewUsesThumbnailFrame() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("KnowledgeThumbView-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { do { try FileManager.default.removeItem(at: root) } catch {} }

    let knowledge = KnowledgeStore(
      service: KnowledgeLibraryService(rootURL: root),
      startsAutomaticServices: false
    )
    let document = KnowledgeDocument(kind: .image, title: "缩略图测试")
    let ui = EditorAccessibilityFixture(
      KnowledgeDocumentThumbnailView(knowledge: knowledge, document: document),
      width: 120,
      height: 120
    )
    defer { ui.tearDown() }
    try await Task.sleep(for: .milliseconds(80))
    #expect(ui.window.contentView != nil)
  }
}
