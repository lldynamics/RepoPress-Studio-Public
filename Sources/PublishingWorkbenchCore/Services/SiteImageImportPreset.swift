import Foundation
import ImageIO

/// Per-site options for the composer's managed copy. Original URLs are never written.
public struct SiteImageImportPreset: Sendable {
  public let maxEdge: Int
  public let jpegQuality: Int
  public let uniqueName: Bool

  public init(maxEdge: Int, jpegQuality: Int, uniqueName: Bool) {
    self.maxEdge = [1280, 1920, 2560].contains(maxEdge) ? maxEdge : 0
    self.jpegQuality = [75, 85, 95].contains(jpegQuality) ? jpegQuality : 0
    self.uniqueName = uniqueName
  }

  public struct Prepared: Sendable {
    public let url: URL
    fileprivate let directory: URL?
    public func discard() {
      guard let directory else { return }
      try? FileManager.default.removeItem(at: directory)
    }
  }

  public func prepare(_ original: URL) throws -> Prepared {
    let unchanged = Prepared(url: original, directory: nil)
    guard original.isFileURL, maxEdge > 0 || jpegQuality > 0 || uniqueName else { return unchanged }
    let suffix = original.pathExtension.lowercased()
    let service = SiteImageWorkbenchService()
    var resize = false
    if maxEdge > 0 || jpegQuality > 0, ["png", "jpg", "jpeg"].contains(suffix) {
      let source = try service.validatedImageSource(at: original)
      let edge = max(source.dimensions.width, source.dimensions.height)
      resize =
        CGImageSourceGetCount(source.source) == 1
        && ((maxEdge > 0 && edge > maxEdge) || (suffix != "png" && jpegQuality > 0))
    }
    guard resize || uniqueName else { return unchanged }
    try Task.checkCancellation()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let filename = uniqueName ? "image-\(UUID().uuidString).\(suffix)" : original.lastPathComponent
    let result = Prepared(url: directory.appendingPathComponent(filename), directory: directory)
    do {
      if resize {
        try service.writeResizedImage(
          from: original, to: result.url,
          maxPixelDimension: maxEdge == 0
            ? SiteImageWorkbenchService.maximumSafeInputPixelDimension : maxEdge,
          quality: jpegQuality == 0 ? 0.85 : CGFloat(jpegQuality) / 100)
      } else {
        try FileManager.default.copyItem(at: original, to: result.url)
      }
      return result
    } catch {
      result.discard()
      throw error
    }
  }
}
