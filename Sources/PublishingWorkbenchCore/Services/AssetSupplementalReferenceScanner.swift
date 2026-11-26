import Foundation
import PublishingCoreSupport

/// A bounded, conservative search for literal paths in common site sources.
/// This supplements Markdown scanning; it does not execute templates or claim
/// that the absence of a literal proves an asset is unused.
enum AssetSupplementalReferenceScanner {
  struct Candidate {
    let sourceURL: URL
    let sourcePath: String
    let rawPath: String
    let lineNumber: Int
  }

  struct Result {
    var scannedFileCount = 0
    var skippedFileCount = 0
    var wasTruncated = false
  }

  private static let sourceExtensions: Set<String> = [
    "css", "scss", "sass", "less", "html", "htm", "xml", "svg", "js", "mjs", "cjs",
    "jsx", "ts", "tsx", "json", "jsonc", "yaml", "yml", "toml", "liquid", "njk",
    "tmpl", "hbs", "mustache", "php", "vue", "svelte", "astro", "mdx",
  ]
  private static let skippedDirectoryNames: Set<String> = [
    ".git", ".cache", ".next", ".nuxt", ".vercel", ".vite", "build", "dist", "node_modules",
    "public", "target",
  ]
  private static let maximumCandidateCount = 100_000

  static func scan(
    fileManager: FileManager,
    root: URL,
    assetRoot: URL,
    totalByteBudget: Int64,
    onCandidate: (Candidate) throws -> Void
  ) throws -> Result {
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
    var enumerationFailed = false
    guard
      let enumerator = fileManager.enumerator(
        at: root, includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles, .skipsPackageDescendants],
        errorHandler: { _, _ in
          enumerationFailed = true
          return true
        }
      )
    else {
      return Result(skippedFileCount: 1)
    }

    let expressions = try [
      // Quoted literals cover HTML attributes, JS strings, CSS and config values.
      #"(?:\"([^\"\r\n]+)\"|'([^'\r\n]+)'|`([^`\r\n]+)`)"#,
      #"(?i)\burl\(\s*([^\s\"'()]+)\s*\)"#,
      #"(?i)\b(?:src|href|poster)\s*=\s*([^\s\"'`=<>]+)"#,
      #"(?m)^[\t ]*[\w.-]+[\t ]*[:=][\t ]*([^\"'`#\s{}\[\],]+)"#,
    ].map { try NSRegularExpression(pattern: $0) }
    var result = Result()
    var totalBytes: Int64 = 0
    var candidateCount = 0
    for case let sourceURL as URL in enumerator {
      try Task.checkCancellation()
      let values: URLResourceValues
      do {
        values = try sourceURL.resourceValues(forKeys: keys)
      } catch {
        result.skippedFileCount += 1
        continue
      }
      if values.isSymbolicLink == true {
        if values.isDirectory == true { enumerator.skipDescendants() }
        continue
      }
      if values.isDirectory == true {
        let isAssetRootOrParent =
          assetRoot.path == sourceURL.path
          || assetRoot.path.hasPrefix(sourceURL.path + "/")
        if skippedDirectoryNames.contains(sourceURL.lastPathComponent.lowercased())
          && !isAssetRootOrParent
        {
          enumerator.skipDescendants()
        }
        continue
      }
      guard values.isRegularFile == true,
        sourceExtensions.contains(sourceURL.pathExtension.lowercased())
      else { continue }
      guard result.scannedFileCount < AssetResourceManagerService.maximumMarkdownFileCount,
        totalBytes < totalByteBudget
      else {
        result.wasTruncated = true
        break
      }
      let remaining = totalByteBudget - totalBytes
      let maximum = min(Int64(AssetResourceManagerService.maximumMarkdownByteCount), remaining)
      let data: Data
      do {
        data = try BoundedFileReader.data(at: sourceURL, maximumByteCount: Int(maximum))
      } catch is CancellationError {
        throw CancellationError()
      } catch let error as BoundedFileReadError {
        if case .exceedsByteLimit = error,
          remaining < Int64(AssetResourceManagerService.maximumMarkdownByteCount)
        {
          result.wasTruncated = true
          break
        }
        result.skippedFileCount += 1
        continue
      } catch {
        result.skippedFileCount += 1
        continue
      }
      totalBytes += Int64(data.count)
      guard let text = String(data: data, encoding: .utf8) else {
        result.skippedFileCount += 1
        continue
      }
      result.scannedFileCount += 1
      let source = text as NSString
      var newlineOffsets: [Int] = []
      for offset in 0..<source.length where source.character(at: offset) == 10 {
        newlineOffsets.append(offset)
      }
      let sourcePath = String(sourceURL.path.dropFirst(root.path.count + 1))
      for expression in expressions {
        var searchOffset = 0
        while searchOffset < source.length,
          let match = expression.firstMatch(
            in: text, range: NSRange(location: searchOffset, length: source.length - searchOffset))
        {
          try Task.checkCancellation()
          searchOffset = NSMaxRange(match.range)
          guard
            let captureIndex = (1..<match.numberOfRanges).first(where: {
              match.range(at: $0).location != NSNotFound
            })
          else { continue }
          let range = match.range(at: captureIndex)
          let rawPath = source.substring(with: range)
          // Strings that cannot be file paths do not require filesystem lookup.
          guard rawPath.utf8.count <= 4_096,
            rawPath.contains("/") || rawPath.contains(".")
          else { continue }
          guard candidateCount < maximumCandidateCount else {
            result.wasTruncated = true
            break
          }
          candidateCount += 1
          let line = newlineOffsets.partitioningIndex { $0 >= range.location } + 1
          try onCandidate(
            Candidate(
              sourceURL: sourceURL, sourcePath: sourcePath, rawPath: rawPath, lineNumber: line
            ))
        }
        if result.wasTruncated { break }
      }
      if result.wasTruncated { break }
    }
    if enumerationFailed { result.skippedFileCount += 1 }
    return result
  }
}

extension Array where Element == Int {
  fileprivate func partitioningIndex(where predicate: (Int) -> Bool) -> Int {
    var low = 0
    var high = count
    while low < high {
      let middle = low + (high - low) / 2
      if predicate(self[middle]) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}
