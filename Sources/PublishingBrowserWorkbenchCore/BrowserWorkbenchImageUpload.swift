import CoreGraphics
import Foundation
import ImageIO
import OSLog
import PublishingDomainContracts
import UniformTypeIdentifiers

public enum BrowserWorkbenchImageUpload {
  public static func stage(name: String, encoded: String, allowSVG: Bool = false) throws -> URL {
    let invalid = BrowserWorkbenchFailure(status: 400, message: "请选择有效的 PNG、JPEG 或 WebP 图片。")
    let unsupportedFormat = BrowserWorkbenchFailure(status: 400, message: "图片格式不支持")
    guard !name.isEmpty, name.utf8.count <= 240,
      !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
      name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
    else { throw invalid }
    let nameParts = name as NSString
    let ext = nameParts.pathExtension.lowercased()
    let maxBytes = 6 * 1024 * 1024
    guard encoded.utf8.count <= (maxBytes + 2) / 3 * 4 else {
      throw BrowserWorkbenchFailure(status: 413, message: "单张图片最多 6 MiB。")
    }

    let safeName = String(
      nameParts.deletingPathExtension.map { char -> Character in
        char.isLetter || char.isNumber || char == "_" || char == "-" ? char : "-"
      })
    let stem = safeName.isEmpty ? "image" : safeName

    if allowSVG && ext == "svg" {
      guard let data = Data(base64Encoded: encoded), !data.isEmpty, data.count <= maxBytes else {
        throw invalid
      }
      let safeSVG = try BrowserWorkbenchSVGValidator.validateStaticSVG(data)
      return try writeStagedData(safeSVG, filename: stem + ".svg")
    }

    let isHEIC = ext == "heic" || ext == "heif"
    let rasterTypes: [String: UTType] = [
      "jpg": .jpeg, "jpeg": .jpeg, "png": .png, "webp": .webP,
    ]
    if !isHEIC && rasterTypes[ext] == nil {
      throw invalid
    }

    let failureError = isHEIC ? unsupportedFormat : invalid
    guard let data = Data(base64Encoded: encoded), !data.isEmpty, data.count <= maxBytes,
      let source = CGImageSourceCreateWithData(
        data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      let type = CGImageSourceGetType(source),
      CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete,
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
      let width = props[kCGImagePropertyPixelWidth as String] as? Int,
      let height = props[kCGImagePropertyPixelHeight as String] as? Int,
      width > 0, width <= 32768, height > 0, height <= 32768, width * height <= 64_000_000
    else { throw failureError }

    if isHEIC {
      let typeID = type as String
      guard typeID == UTType.heic.identifier || typeID == UTType.heif.identifier else {
        throw unsupportedFormat
      }
      guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw unsupportedFormat
      }
      let jpegOutput = NSMutableData()
      guard
        let destination = CGImageDestinationCreateWithData(
          jpegOutput, UTType.jpeg.identifier as CFString, 1, nil)
      else { throw unsupportedFormat }
      CGImageDestinationAddImage(
        destination, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
      guard CGImageDestinationFinalize(destination) else {
        throw unsupportedFormat
      }
      let jpegData = jpegOutput as Data
      guard !jpegData.isEmpty else { throw unsupportedFormat }
      return try writeStagedData(jpegData, filename: stem + ".jpg")
    }

    guard let expected = rasterTypes[ext], type as String == expected.identifier else {
      throw invalid
    }
    return try writeStagedData(data, filename: stem + "." + ext)
  }

  private static func writeStagedData(_ data: Data, filename: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let url = directory.appendingPathComponent(filename)
    do {
      try data.write(to: url, options: .withoutOverwriting)
      return url
    } catch {
      removeStagingDirectory(directory)
      throw BrowserWorkbenchFailure(status: 500, message: "Mac 无法暂存图片。")
    }
  }

  public static func removeStagingDirectory(_ directory: URL) {
    do { try FileManager.default.removeItem(at: directory) } catch {
      Logger(subsystem: "com.jinfang.PersonalSitePublisherMac", category: "BrowserWorkbench")
        .error("Could not remove temporary browser image upload.")
    }
  }
}
