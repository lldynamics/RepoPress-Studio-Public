import Foundation

extension AssetResourceManagerService {
  struct SupplementalReferences {
    let referencesByPath: [String: [AssetResourceReferenceLocation]]
    let result: AssetSupplementalReferenceScanner.Result
  }

  func scanSupplementalReferences(
    root: URL,
    assetRoot: URL,
    assetRootPath: String,
    initialReferences: [String: [AssetResourceReferenceLocation]]
  ) throws -> SupplementalReferences {
    var references = initialReferences
    let result = try AssetSupplementalReferenceScanner.scan(
      fileManager: fileManager, root: root, assetRoot: assetRoot,
      totalByteBudget: supplementalByteBudget
    ) { candidate in
      guard
        let resolution = resolve(
          rawPath: candidate.rawPath, isImageSyntax: false,
          sourceDocumentURL: candidate.sourceURL, root: root, assetRoot: assetRoot,
          assetRootPath: assetRootPath
        ),
        let path = resolution.existingAssetPath
      else { return }
      references[path, default: []].append(
        AssetResourceReferenceLocation(
          sourceMarkdownPath: candidate.sourcePath, lineNumber: candidate.lineNumber,
          rawPath: candidate.rawPath, isImageSyntax: false
        ))
    }
    return SupplementalReferences(referencesByPath: references, result: result)
  }
}
