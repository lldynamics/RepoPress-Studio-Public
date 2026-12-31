import Foundation
import ImageIO
import PublishingBrowserWorkbenchCore
import PublishingCoreSupport
import PublishingDomainContracts
import UniformTypeIdentifiers

extension RepositoryImageInventoryService {
  package func importImage(
    _ source: URL, folder: String, inventory: RepositoryImageInventory, profile: SiteProfile
  ) throws -> String {
    try writeImportedImage(
      source, folder: folder, inventory: inventory, profile: profile, sanitizeMetadata: false
    ).name
  }

  package func importImageItem(
    _ source: URL, folder: String, inventory: RepositoryImageInventory, profile: SiteProfile,
    sanitizeMetadata: Bool, repeated: Bool = false
  ) -> RepositoryImageImportReport.Item {
    let outcome: RepositoryImageImportReport.Outcome
    do {
      guard source.isFileURL, !source.lastPathComponent.hasPrefix("."),
        ImageFileSupport.isSupportedImageURL(source) || source.pathExtension.lowercased() == "tif"
      else { throw RepositoryImageImportReport.Skip.unsupported }
      guard !repeated else { throw RepositoryImageImportReport.Skip.duplicate }
      outcome = .imported(
        try writeImportedImage(
          source, folder: folder, inventory: inventory, profile: profile,
          sanitizeMetadata: sanitizeMetadata))
    } catch let reason as RepositoryImageImportReport.Skip {
      outcome = .skipped(reason)
    } catch SafeFileReadError.exceedsByteLimit {
      outcome = .failed(CoreL10n.text("原图超过 32 MB 的导入上限。"))
    } catch is SafeFileReadError {
      outcome = .failed(CoreL10n.text("无法读取原图，请检查文件和访问权限。"))
    } catch {
      outcome = .failed(error.localizedDescription)
    }
    return .init(filename: source.lastPathComponent, outcome: outcome)
  }

  private func writeImportedImage(
    _ source: URL, folder: String, inventory: RepositoryImageInventory, profile: SiteProfile,
    sanitizeMetadata: Bool
  ) throws -> RepositoryImageImportReport.Copy {
    let error = RepositoryImageInventoryError.pathOutsideAssetRoot
    guard source.isFileURL, !source.lastPathComponent.hasPrefix("."),
      profile.id == inventory.profileID,
      inventory.assetRootPath == profile.assetRoot.normalizedRelativePath(),
      !inventory.assetRootPath.isEmpty,
      folder == inventory.assetRootPath || folder.hasPrefix(inventory.assetRootPath + "/"),
      !folder.split(separator: "/").contains(where: { $0.lowercased() == ".git" })
    else { throw error }
    let scoped = source.startAccessingSecurityScopedResource()
    defer { if scoped { source.stopAccessingSecurityScopedResource() } }
    let bytes = try SafeFileReader.data(at: source, maximumByteCount: 32 * 1024 * 1024)
    let data: Data
    let privacy: RepositoryImageImportReport.Privacy
    if source.pathExtension.lowercased() == "svg" {
      data = try BrowserWorkbenchSVGValidator.validateStaticSVG(bytes)
      guard !sanitizeMetadata else { throw RepositoryImageImportReport.Skip.cannotSanitize }
      privacy = .notFullyChecked
    } else {
      guard let image = CGImageSourceCreateWithData(bytes as CFData, nil),
        let type = CGImageSourceGetType(image), let actual = UTType(type as String),
        let expected = UTType(filenameExtension: source.pathExtension),
        expected.conforms(to: .image), actual.conforms(to: expected),
        let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? Int,
        let height = properties[kCGImagePropertyPixelHeight] as? Int,
        (1...SiteImageWorkbenchService.maximumSafeInputPixelDimension).contains(width),
        (1...SiteImageWorkbenchService.maximumSafeInputPixelDimension).contains(height),
        width * height <= SiteImageWorkbenchService.maximumSafeInputPixelCount
      else { throw RepositoryImageInventoryError.unsupportedImageFormat }
      (data, privacy) = try importCopy(
        bytes, name: source.lastPathComponent, sanitizeMetadata: sanitizeMetadata)
    }
    guard
      let name = try profile.withLocalRepositoryRootAccess({ url -> String in
        let root = AssetResourceManagerService().canonicalFileURL(url)
        guard
          root.standardizedFileURL.resolvingSymlinksInPath().path == inventory.repositoryRootPath
        else { throw error }
        let target = root.appendingPathComponent(folder).appendingPathComponent(
          source.lastPathComponent)
        guard source.standardizedFileURL.resolvingSymlinksInPath() != target.standardizedFileURL
        else {
          throw RepositoryImageImportReport.Skip.alreadyInFolder
        }
        return try ExclusiveFileWriter.write(
          data, under: root, folder: folder, name: source.lastPathComponent, allowSuffix: true)
      })
    else { throw RepositoryImageInventoryError.repositoryUnavailable }
    return .init(name: name, privacy: privacy, savedBytes: Int64(bytes.count - data.count))
  }

  private func importCopy(
    _ bytes: Data, name: String, sanitizeMetadata: Bool
  ) throws -> (Data, RepositoryImageImportReport.Privacy) {
    let sanitizer = ImagePrivacySanitizingService()
    let inspection: ImagePrivacyInspection
    do {
      inspection = try sanitizer.inspect(data: bytes)
    } catch {
      // Never publish unchecked input as a sanitized copy.
      if sanitizeMetadata { throw error }
      return (bytes, .notFullyChecked)
    }
    guard inspection.frameCount == 1 else {
      guard !sanitizeMetadata else { throw RepositoryImageImportReport.Skip.cannotSanitize }
      return (bytes, .notFullyChecked)
    }
    guard inspection.requiresSanitization else { return (bytes, .noFindings) }
    guard sanitizeMetadata else {
      return (bytes, .retained(hasGPS: inspection.sensitiveMetadata.contains(.gps)))
    }
    let copy = try sanitizer.sanitizedCopy(of: bytes, name: name)
    return (copy.data, .sanitized)
  }
}
