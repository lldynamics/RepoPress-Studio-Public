import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Identifies a metadata family that can disclose information about an image's
/// origin, author, camera, or location.
public enum ImagePrivacySensitiveMetadata: String, CaseIterable, Hashable, Sendable {
  case gps
  case exif
  case exifAux
  case iptc
  case tiffAuthorOrDevice
  case maker
  case xmp
  case photoshop
  case formatMetadata
}

/// A value-only report of the metadata ImageIO can read from the first frame.
public struct ImagePrivacyInspection: Equatable, Sendable {
  public let imageTypeIdentifier: String
  public let pixelWidth: Int
  public let pixelHeight: Int
  public let orientation: Int?
  public let frameCount: Int
  public let sensitiveMetadata: Set<ImagePrivacySensitiveMetadata>

  public var requiresSanitization: Bool {
    !sensitiveMetadata.isEmpty
  }

  public init(
    imageTypeIdentifier: String,
    pixelWidth: Int,
    pixelHeight: Int,
    orientation: Int?,
    frameCount: Int,
    sensitiveMetadata: Set<ImagePrivacySensitiveMetadata>
  ) {
    self.imageTypeIdentifier = imageTypeIdentifier
    self.pixelWidth = pixelWidth
    self.pixelHeight = pixelHeight
    self.orientation = orientation
    self.frameCount = frameCount
    self.sensitiveMetadata = sensitiveMetadata
  }
}

public enum ImagePrivacySanitizationMethod: String, Equatable, Sendable {
  /// ImageIO copied the encoded image data while replacing its properties.
  case metadataCopy
  /// ImageIO decoded the image then wrote a clean encoded image as a fallback.
  case decodedReencode
}

public struct ImagePrivacySanitizationResult: Equatable, Sendable {
  public let sourceURL: URL
  public let destinationURL: URL
  public let method: ImagePrivacySanitizationMethod
  public let originalInspection: ImagePrivacyInspection
  public let sanitizedInspection: ImagePrivacyInspection

  /// Compatibility spelling for callers that treat sanitization as an input /
  /// output transformation.
  public var outputInspection: ImagePrivacyInspection {
    sanitizedInspection
  }

  public init(
    sourceURL: URL,
    destinationURL: URL,
    method: ImagePrivacySanitizationMethod,
    originalInspection: ImagePrivacyInspection,
    sanitizedInspection: ImagePrivacyInspection
  ) {
    self.sourceURL = sourceURL
    self.destinationURL = destinationURL
    self.method = method
    self.originalInspection = originalInspection
    self.sanitizedInspection = sanitizedInspection
  }
}

public enum ImagePrivacySanitizingError: LocalizedError, Equatable, Sendable {
  case sourceUnavailable(path: String)
  case destinationMustDiffer(path: String)
  case destinationExists(path: String)
  case unsupportedImage(typeIdentifier: String?)
  case multiFrameImage(frameCount: Int)
  case invalidImage(reason: String)
  case writeFailed(path: String, reason: String)

  public var errorDescription: String? {
    switch self {
    case .sourceUnavailable(let path):
      return CoreL10n.format("图片源文件不可读取：%@", path)
    case .destinationMustDiffer(let path):
      return CoreL10n.format("脱敏副本不能覆盖原图：%@", path)
    case .destinationExists(let path):
      return CoreL10n.format("脱敏副本目标已存在：%@", path)
    case .unsupportedImage(let typeIdentifier):
      return CoreL10n.format(
        "不支持的图片类型：%@",
        typeIdentifier ?? CoreL10n.text("未知类型")
      )
    case .multiFrameImage(let frameCount):
      return CoreL10n.format("为避免破坏动画或多帧图片，已拒绝处理 %@ 帧图片。", String(frameCount))
    case .invalidImage(let reason):
      return CoreL10n.format("图片无效：%@", reason)
    case .writeFailed(let path, let reason):
      return CoreL10n.format("无法写入脱敏副本：%@。%@", path, reason)
    }
  }
}

/// Reads and removes common identifying metadata from a single-frame raster
/// image. The original file is never changed: output is staged beside the
/// requested destination and only published after a clean re-inspection.
public struct ImagePrivacySanitizingService: Sendable {
  public init() {}

  public func inspect(at sourceURL: URL) throws -> ImagePrivacyInspection {
    try inspect(data: readSource(at: sourceURL))
  }

  /// Inspect the exact bytes a bounded importer or publish review has captured.
  package func inspect(data: Data) throws -> ImagePrivacyInspection {
    try inspection(for: validatedSource(data: data), data: data)
  }

  @discardableResult
  public func sanitize(
    at sourceURL: URL,
    to destinationURL: URL
  ) throws -> ImagePrivacySanitizationResult {
    let sourceURL = sourceURL.standardizedFileURL
    let destinationURL = destinationURL.standardizedFileURL
    guard sourceURL != destinationURL else {
      throw ImagePrivacySanitizingError.destinationMustDiffer(path: sourceURL.path)
    }

    let fileManager = FileManager.default
    guard !fileManager.fileExists(atPath: destinationURL.path) else {
      throw ImagePrivacySanitizingError.destinationExists(path: destinationURL.path)
    }
    guard fileManager.fileExists(atPath: destinationURL.deletingLastPathComponent().path) else {
      throw ImagePrivacySanitizingError.writeFailed(
        path: destinationURL.path,
        reason: "目标目录不存在。"
      )
    }

    let copy = try sanitizedCopy(of: readSource(at: sourceURL), name: destinationURL.path)
    do {
      _ = try ExclusiveFileWriter.write(
        copy.data, under: destinationURL.deletingLastPathComponent(),
        name: destinationURL.lastPathComponent)
    } catch {
      throw ImagePrivacySanitizingError.writeFailed(
        path: destinationURL.path, reason: error.localizedDescription)
    }
    return ImagePrivacySanitizationResult(
      sourceURL: sourceURL, destinationURL: destinationURL, method: copy.method,
      originalInspection: copy.original, sanitizedInspection: copy.verified)
  }

  /// Return only a re-inspected copy. Callers can choose a collision-safe output
  /// name atomically without reopening an external file or staging private bytes.
  package func sanitizedCopy(of data: Data, name: String) throws -> (
    data: Data, method: ImagePrivacySanitizationMethod, original: ImagePrivacyInspection,
    verified: ImagePrivacyInspection
  ) {
    let source = try validatedSource(data: data)
    let originalInspection = try inspection(for: source, data: data)
    guard originalInspection.frameCount == 1 else {
      throw ImagePrivacySanitizingError.multiFrameImage(
        frameCount: originalInspection.frameCount
      )
    }
    guard let imageType = CGImageSourceGetType(source) else {
      throw ImagePrivacySanitizingError.invalidImage(reason: "缺少图片类型。")
    }

    let sourceProperties =
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
      ?? [:]
    let methods: [ImagePrivacySanitizationMethod] =
      imageType as String == UTType.jpeg.identifier
      ? [.metadataCopy, .decodedReencode] : [.decodedReencode]
    for method in methods {
      let buffer = NSMutableData()
      guard let destination = CGImageDestinationCreateWithData(buffer, imageType, 1, nil)
      else { continue }
      if method == .metadataCopy {
        CGImageDestinationAddImageFromSource(
          destination, source, 0, metadataCopyOverrides(for: sourceProperties) as CFDictionary)
      } else {
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
        CGImageDestinationAddImage(
          destination, image, decodedReencodeProperties(from: sourceProperties) as CFDictionary)
      }
      guard CGImageDestinationFinalize(destination) else { continue }
      let bytes = buffer as Data
      guard let clean = CGImageSourceCreateWithData(bytes as CFData, nil) else { continue }
      let verified = try inspection(for: clean, data: bytes)
      guard !verified.requiresSanitization, verified.frameCount == 1,
        verified.pixelWidth == originalInspection.pixelWidth,
        verified.pixelHeight == originalInspection.pixelHeight,
        (verified.orientation ?? 1) == (originalInspection.orientation ?? 1)
      else { continue }
      return (bytes, method, originalInspection, verified)
    }
    throw ImagePrivacySanitizingError.writeFailed(
      path: name, reason: "ImageIO 未能编码可复检的脱敏副本。")
  }

  private func readSource(at sourceURL: URL) throws -> Data {
    do {
      return try SafeFileReader.data(at: sourceURL, maximumByteCount: 128 * 1024 * 1024)
    } catch {
      throw ImagePrivacySanitizingError.sourceUnavailable(path: sourceURL.path)
    }
  }

  private func validatedSource(data bytes: Data) throws -> CGImageSource {
    guard
      let source = CGImageSourceCreateWithData(
        bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary
      ), let imageType = CGImageSourceGetType(source)
    else {
      throw ImagePrivacySanitizingError.invalidImage(reason: "ImageIO 无法读取该文件。")
    }
    let typeIdentifier = imageType as String
    // Reaching this point already proves ImageIO recognized a decodable image
    // source. UTType conformance databases are not guaranteed to be available
    // in every command-line/test host, so use the concrete PDF exclusion here
    // instead of rejecting valid JPEG/PNG sources when `conforms(to:)` is false.
    guard typeIdentifier != UTType.pdf.identifier else {
      throw ImagePrivacySanitizingError.unsupportedImage(typeIdentifier: typeIdentifier)
    }
    guard CGImageSourceGetCount(source) > 0 else {
      throw ImagePrivacySanitizingError.invalidImage(reason: "图片不含可读取帧。")
    }
    return source
  }

  private func inspection(for source: CGImageSource, data: Data) throws -> ImagePrivacyInspection {
    guard let imageType = CGImageSourceGetType(source) else {
      throw ImagePrivacySanitizingError.invalidImage(reason: "缺少图片类型。")
    }
    let frameCount = CGImageSourceGetCount(source)
    guard frameCount > 0,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    else {
      throw ImagePrivacySanitizingError.invalidImage(reason: "无法读取图片属性。")
    }
    let width = properties[kCGImagePropertyPixelWidth] as? NSNumber
    let height = properties[kCGImagePropertyPixelHeight] as? NSNumber
    guard let width, let height, width.intValue > 0, height.intValue > 0,
      width.intValue <= 16_384, height.intValue <= 16_384,
      width.intValue * height.intValue <= 64_000_000
    else {
      throw ImagePrivacySanitizingError.invalidImage(reason: "图片尺寸无效。")
    }
    let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue
    var sensitive = sensitiveMetadata(in: properties)
    if imageType as String == UTType.png.identifier, hasPNGText(data) {
      sensitive.insert(.formatMetadata)
    }
    return ImagePrivacyInspection(
      imageTypeIdentifier: imageType as String,
      pixelWidth: width.intValue,
      pixelHeight: height.intValue,
      orientation: orientation,
      frameCount: frameCount,
      sensitiveMetadata: sensitive
    )
  }

  // ImageIO does not expose every application-defined PNG text keyword.
  private func hasPNGText(_ data: Data) -> Bool {
    data.withUnsafeBytes { bytes in
      var offset = 8
      while bytes.count - offset >= 12 {
        let size = Int(
          UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        guard size <= bytes.count - offset - 12 else { return true }
        let type = String(decoding: bytes[(offset + 4)..<(offset + 8)], as: UTF8.self)
        if ["tEXt", "iTXt", "zTXt"].contains(type) { return true }
        if type == "IEND" { return false }
        offset += 12 + size
      }
      return true
    }
  }

  private func sensitiveMetadata(in properties: [CFString: Any]) -> Set<
    ImagePrivacySensitiveMetadata
  > {
    var result: Set<ImagePrivacySensitiveMetadata> = []
    if containsMetadata(properties[kCGImagePropertyGPSDictionary]) { result.insert(.gps) }
    if containsSensitiveExifMetadata(properties[kCGImagePropertyExifDictionary]) {
      result.insert(.exif)
    }
    if containsMetadata(properties[kCGImagePropertyExifAuxDictionary]) { result.insert(.exifAux) }
    if containsMetadata(properties[kCGImagePropertyIPTCDictionary]) { result.insert(.iptc) }
    if containsMetadata(properties[xmpPropertyKey]) { result.insert(.xmp) }
    if containsMetadata(properties[kCGImageProperty8BIMDictionary]) { result.insert(.photoshop) }

    for (key, value) in properties {
      let name = key as String
      if name.hasPrefix("{"), name != "{TIFF}", name != "{Exif}",
        let fields = value as? [String: Any],
        fields.values.contains(where: containsText)
      {
        result.insert(.formatMetadata)
      }
      if name.localizedCaseInsensitiveContains("maker"), containsMetadata(value) {
        result.insert(.maker)
      }
    }
    if let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
      tiff.contains(where: {
        tiffSensitiveFieldNames.contains($0.key as String) && containsMetadata($0.value)
      })
    {
      result.insert(.tiffAuthorOrDevice)
    } else if let tiff = properties[kCGImagePropertyTIFFDictionary] as? [String: Any],
      tiff.contains(where: {
        tiffSensitiveFieldNames.contains($0.key) && containsMetadata($0.value)
      })
    {
      result.insert(.tiffAuthorOrDevice)
    }
    return result
  }

  /// A decoded image already carries its color space. Reusing the complete
  /// source property dictionary here can feed format-specific/read-only keys
  /// back to an encoder and make the privacy fallback fail. Preserve only the
  /// display orientation plus a high-quality lossy setting; no source metadata
  /// dictionaries are reintroduced.
  private func decodedReencodeProperties(
    from properties: [CFString: Any]
  ) -> [CFString: Any] {
    var result: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: 1.0
    ]
    if let orientation = properties[kCGImagePropertyOrientation] {
      result[kCGImagePropertyOrientation] = orientation
    }
    return result
  }

  /// `CGImageDestinationAddImageFromSource` inherits source metadata. ImageIO
  /// uses `kCFNull` (rather than an omitted key) as the explicit deletion
  /// instruction, so this intentionally contains only replacement overrides.
  private func metadataCopyOverrides(for properties: [CFString: Any]) -> [CFString: Any] {
    let deleteValue = kCFNull!
    var overrides: [CFString: Any] = [
      kCGImagePropertyGPSDictionary: deleteValue,
      kCGImagePropertyExifDictionary: deleteValue,
      kCGImagePropertyExifAuxDictionary: deleteValue,
      kCGImagePropertyIPTCDictionary: deleteValue,
      xmpPropertyKey: deleteValue,
      kCGImageProperty8BIMDictionary: deleteValue,
      kCGImagePropertyTIFFDictionary: deleteValue,
    ]
    for key in properties.keys
    where (key as String).hasPrefix("{")
      || (key as String).localizedCaseInsensitiveContains("maker")
    {
      overrides[key] = deleteValue
    }
    return overrides
  }

  private func containsText(_ value: Any) -> Bool {
    if let text = value as? String { return !text.isEmpty }
    if let fields = value as? [String: Any] { return fields.values.contains(where: containsText) }
    if let fields = value as? [Any] { return fields.contains(where: containsText) }
    return false
  }

  private func containsSensitiveExifMetadata(_ value: Any?) -> Bool {
    let safeStructuralKeys: Set<String> = [
      "ColorSpace", "PixelXDimension", "PixelYDimension",
    ]
    if let dictionary = value as? [CFString: Any] {
      return dictionary.contains {
        !safeStructuralKeys.contains($0.key as String) && containsMetadata($0.value)
      }
    }
    if let dictionary = value as? [String: Any] {
      return dictionary.contains {
        !safeStructuralKeys.contains($0.key) && containsMetadata($0.value)
      }
    }
    return containsMetadata(value)
  }

  private func containsMetadata(_ value: Any?) -> Bool {
    guard let value else { return false }
    if let dictionary = value as? [CFString: Any] { return !dictionary.isEmpty }
    if let dictionary = value as? [String: Any] { return !dictionary.isEmpty }
    return true
  }

  private var tiffSensitiveFieldNames: Set<String> {
    [
      "Artist", "Copyright", "DateTime", "DateTimeDigitized", "HostComputer",
      "ImageDescription", "Make", "Model", "Software",
    ]
  }

  /// ImageIO exposes XMP as the `XMP` property key on macOS, but does not
  /// import a Swift constant for that key on every SDK.
  private var xmpPropertyKey: CFString {
    "XMP" as CFString
  }
}
