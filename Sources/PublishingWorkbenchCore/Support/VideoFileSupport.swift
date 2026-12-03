import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

public enum DraftAttachmentMediaKind: String, Sendable {
  case image
  case video
}

extension DraftAttachment {
  public var mediaKind: DraftAttachmentMediaKind {
    if VideoFileSupport.isSupportedVideoPath(originalFilename)
      || VideoFileSupport.isSupportedVideoPath(repositoryPath)
      || sourceFilePath.map(VideoFileSupport.isSupportedVideoPath) == true
    {
      return .video
    }
    return .image
  }
}
