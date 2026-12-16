import CoreGraphics
import Foundation
import PublishingCoreSupport
import os

public struct JPEGCompressionPreview: Sendable {
  public let original: CGImage
  public let compressed: CGImage
  public let originalBytes: Int64
  public let compressedBytes: Int64

  public var savedBytes: Int64 { max(0, originalBytes - compressedBytes) }
}

/// One on-demand trial at a time, including previews from different windows.
/// Only bounded thumbnails outlive the trial. A later batch owns its own output.
public actor JPEGCompressionPreviewRenderer {
  public static let shared = JPEGCompressionPreviewRenderer()
  private static let logger = Logger(subsystem: "com.repopress", category: "JPEGPreview")
  private let scratchRoot: URL
  private let service = SiteImageWorkbenchService()

  init(scratchRoot: URL = FileManager.default.temporaryDirectory) {
    self.scratchRoot = scratchRoot
  }

  public func render(source: URL) throws -> JPEGCompressionPreview? {
    try Task.checkCancellation()
    guard source.isFileURL, service.isJPEGFilename(source.lastPathComponent) else { return nil }
    let name = source.lastPathComponent
    guard let size = service.fileByteSize(at: source), size > 0 else {
      throw ImageWorkbenchError.cannotCreateOptimizedImage(name)
    }
    let limit = Int(clamping: size)
    let digest = try BoundedFileReader.sha256(at: source, maximumByteCount: limit)
    try Task.checkCancellation()

    let folder = scratchRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let output = folder.appendingPathComponent("preview.jpg")
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer {
      do {
        try FileManager.default.removeItem(at: folder)
      } catch {
        Self.logger.warning(
          "JPEG preview cleanup failed: \(error.localizedDescription, privacy: .private)")
      }
    }
    return try autoreleasepool {
      guard
        try service.writeOptimizedJPEG(
          from: source, to: output, quality: SiteImageWorkbenchService.defaultJPEGQuality)
      else { return nil }
      try Task.checkCancellation()
      guard let outputSize = service.fileByteSize(at: output), outputSize > 0 else {
        throw ImageWorkbenchError.cannotFinalizeOptimizedImage(name)
      }
      func thumbnail(_ url: URL) throws -> CGImage {
        try Task.checkCancellation()
        return try service.thumbnail(
          from: service.validatedImageSource(at: url).source, maximumPixelSize: 960, filename: name)
      }
      let preview = try JPEGCompressionPreview(
        original: thumbnail(source), compressed: thumbnail(output),
        originalBytes: size, compressedBytes: outputSize)
      try Task.checkCancellation()
      guard try BoundedFileReader.sha256(at: source, maximumByteCount: limit) == digest else {
        throw ImageWorkbenchError.cannotCreateOptimizedImage(name)
      }
      try Task.checkCancellation()
      return preview
    }
  }
}
