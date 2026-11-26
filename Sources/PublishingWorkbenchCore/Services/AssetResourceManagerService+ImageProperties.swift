import CoreGraphics
import Foundation
import ImageIO
import PublishingCoreSupport

extension AssetResourceManagerService {
  func isImageSyntaxPath(_ path: String) -> Bool {
    ImageFileSupport.isSupportedImagePath(path)
  }

  func imageDimensions(at url: URL) -> ImageDimensions? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
      let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
      width.intValue > 0,
      height.intValue > 0
    else {
      return nil
    }
    return ImageDimensions(width: width.intValue, height: height.intValue)
  }
}
