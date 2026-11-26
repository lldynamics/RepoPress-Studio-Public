import Foundation

extension SiteProfile {
  /// New editor images use an article-owned directory within the site's existing
  /// static sections. Existing attachments and explicitly configured patterns
  /// retain their recorded paths. The public reference is URL-encoded while
  /// repository components retain their original spaces and Unicode.
  public func jinfangDefaultImagePaths(filename: String, draft: ArticleDraft)
    -> (repositoryPath: String, publicPath: String)?
  {
    guard draft.belongs(toSiteProfileID: id), !draft.isPrivate,
      contentRoot == "content", assetRoot == "static",
      imagePathPattern == "static/images/{year}/{filename}",
      publicImagePathPattern == "/images/{year}/{filename}",
      Self.isSafeJinfangImagePathComponent(filename),
      usesJinfangRepositoryPaths
    else { return nil }

    let sourcePath: String
    if let storedPath = draft.repositoryPath {
      guard let binding = draft.repositoryBinding,
        binding.repositoryPath == storedPath,
        binding.identity == DraftRepositoryIdentity(profile: self),
        binding.projectFileContentDigest != nil || binding.verification == .verified
      else { return nil }
      if draft.importedFrontMatter != nil {
        // Imported slugs need not describe the source file or bundle directory.
        guard preservedJinfangSourcePath(for: draft) == storedPath else { return nil }
        sourcePath = storedPath
      } else {
        // Native drafts keep the normal slug/date move contract. Only newly
        // created attachments use this path; stored attachment URLs stay intact.
        sourcePath = markdownPath(for: draft)
      }
    } else {
      guard draft.repositoryBinding == nil else { return nil }
      sourcePath = markdownPath(for: draft)
    }

    var components = sourcePath.split(separator: "/", omittingEmptySubsequences: false)
      .map(String.init)
    guard Self.isSupportedJinfangArticlePath(sourcePath), let document = components.last
    else { return nil }
    components.removeFirst()
    components.removeLast()
    if document != "index.md" {
      let stem = String(document.dropLast(3))
      guard Self.isSafeJinfangImagePathComponent(stem) else { return nil }
      components.append(stem)
    } else if components.count < 2 {
      // A section index is not a leaf bundle.
      return nil
    }
    components.append(filename)

    let path = components.joined(separator: "/")
    let unreserved = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    let encoded = components.compactMap {
      $0.addingPercentEncoding(withAllowedCharacters: unreserved)
    }
    guard encoded.count == components.count else { return nil }
    return ("static/" + path, "/" + encoded.joined(separator: "/"))
  }

  var usesJinfangRepositoryPaths: Bool {
    siteKind == .jinfang
      || (siteKind == .zola
        && withLocalRepositoryRootAccess({ JinfangSiteRepository.matches(rootURL: $0) }) == true)
  }

  static let jinfangArticleSections = ["posts", "notes", "projects", "gallery"]
  static let jinfangExcludedPrivatePaths: Set<String> = ["private/content-health.md"]

  static func isSupportedJinfangArticlePath(_ path: String) -> Bool {
    let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard components.count >= 3, components.first == "content",
      jinfangArticleSections.contains(components[1]),
      components.allSatisfy(Self.isSafeJinfangImagePathComponent),
      let document = components.last, document.hasSuffix(".md"),
      document != "_index.md", document != ".md"
    else { return false }
    return document != "index.md" || components.count >= 4
  }

  static func isSupportedJinfangPrivateArticlePath(_ path: String) -> Bool {
    let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard components.count >= 2, components.first == Self.privateContentRoot else {
      return false
    }
    let normalized = components.joined(separator: "/").lowercased()
    guard !jinfangExcludedPrivatePaths.contains(normalized),
      components.dropFirst().allSatisfy(Self.isSafeJinfangImagePathComponent),
      let document = components.last, document.hasSuffix(".md"),
      document != "_index.md", document != ".md"
    else { return false }
    return document != "index.md" || components.count >= 3
  }

  private static func isSafeJinfangImagePathComponent(_ value: String) -> Bool {
    !value.isEmpty && !value.hasPrefix(".") && value != "private"
      && !value.contains(where: { $0 == "/" || $0 == "\\" || $0 == ":" })
      && value.rangeOfCharacter(from: .controlCharacters) == nil
  }
}
