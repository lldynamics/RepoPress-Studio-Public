import Foundation
import PublishingCoreSupport

enum KnowledgeImportPreviewExecutionPolicy {
  static func priority(
    for sourceURLs: [URL],
    sourceTreeContainsPDF: Bool = false
  ) -> TaskPriority {
    if sourceTreeContainsPDF
      || sourceURLs.contains(where: {
        ["pdf", "jpg", "jpeg", "png", "heic", "heif", "webp"].contains(
          $0.pathExtension.lowercased())
      })
    {
      return .background
    }
    return .userInitiated
  }
}

extension KnowledgeLibraryService {
  public func makeImportPreview(
    sourceURL: URL,
    options: KnowledgeImportOptions = KnowledgeImportOptions(),
    progress: (@Sendable (KnowledgeImportProgress) -> Void)? = nil
  ) async throws -> KnowledgeImportPreview {
    let service = self
    let execution = KnowledgeImportExecution(progress: progress)
    return try await makeLocalImportPreview(sourceURLs: [sourceURL], execution: execution) {
      try service.makeImportPreviewSynchronously(
        sourceURL: sourceURL, options: options, execution: execution
      )
    }
  }

  public func makeImportPreview(
    sourceURLs: [URL],
    options: KnowledgeImportOptions = KnowledgeImportOptions(),
    progress: (@Sendable (KnowledgeImportProgress) -> Void)? = nil
  ) async throws -> KnowledgeImportPreview {
    let service = self
    let execution = KnowledgeImportExecution(progress: progress)
    return try await makeLocalImportPreview(sourceURLs: sourceURLs, execution: execution) {
      try service.makeImportPreviewSynchronously(
        sourceURLs: sourceURLs,
        options: options,
        execution: execution
      )
    }
  }

  private func makeLocalImportPreview(
    sourceURLs: [URL],
    execution: KnowledgeImportExecution,
    operation: @escaping @Sendable () throws -> KnowledgeImportPreview
  ) async throws -> KnowledgeImportPreview {
    let directPriority = KnowledgeImportPreviewExecutionPolicy.priority(for: sourceURLs)
    if directPriority == .background {
      return try await runDetachedImportPreview(
        priority: directPriority,
        execution: execution,
        operation: operation
      )
    }

    let containsDirectory = sourceURLs.contains { sourceURL in
      var isDirectory: ObjCBool = false
      return fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory)
        && isDirectory.boolValue
    }
    guard containsDirectory else {
      return try await runDetachedImportPreview(
        priority: directPriority,
        execution: execution,
        operation: operation
      )
    }

    let service = self
    let inspectionTask = Task.detached(priority: .background) {
      try Task.checkCancellation()
      return try service.containsPDFSource(in: sourceURLs)
    }
    let sourceTreeContainsPDF = try await withTaskCancellationHandler {
      try await inspectionTask.value
    } onCancel: {
      inspectionTask.cancel()
      execution.cancel()
    }
    try Task.checkCancellation()

    let priority = KnowledgeImportPreviewExecutionPolicy.priority(
      for: sourceURLs,
      sourceTreeContainsPDF: sourceTreeContainsPDF
    )
    return try await runDetachedImportPreview(
      priority: priority, execution: execution, operation: operation
    )
  }

  private func runDetachedImportPreview(
    priority: TaskPriority,
    execution: KnowledgeImportExecution,
    operation: @escaping @Sendable () throws -> KnowledgeImportPreview
  ) async throws -> KnowledgeImportPreview {
    let task = Task.detached(priority: priority) {
      try execution.checkCancellation()
      let preview = try operation()
      try execution.checkCancellation()
      return preview
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
      execution.cancel()
    }
  }

  private func containsPDFSource(in sourceURLs: [URL]) throws -> Bool {
    for sourceURL in sourceURLs {
      try Task.checkCancellation()
      if ["pdf", "jpg", "jpeg", "png", "heic", "heif", "webp"].contains(
        sourceURL.pathExtension.lowercased())
      {
        return true
      }

      var isDirectory: ObjCBool = false
      guard fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory),
        isDirectory.boolValue,
        let enumerator = fileManager.enumerator(
          at: sourceURL,
          includingPropertiesForKeys: [.isRegularFileKey],
          options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
      else {
        continue
      }

      for case let fileURL as URL in enumerator {
        try Task.checkCancellation()
        guard
          ["pdf", "jpg", "jpeg", "png", "heic", "heif", "webp"].contains(
            fileURL.pathExtension.lowercased())
        else { continue }
        let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
        if values?.isRegularFile == true {
          return true
        }
      }
    }
    return false
  }

  public func makeWebImportPreview(url: URL) async throws -> KnowledgeImportPreview {
    var request = URLRequest(url: url)
    request.timeoutInterval = 25
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue(
      "text/html,application/xhtml+xml,text/plain;q=0.8", forHTTPHeaderField: "Accept")

    let download: KnowledgeWebDownloadResponse
    do {
      download = try await KnowledgeWebDownloadClient().download(
        request: request,
        maximumByteCount: 12 * 1_024 * 1_024
      )
    } catch KnowledgeWebDownloadError.invalidURL {
      throw KnowledgeLibraryError.invalidWebURL
    } catch KnowledgeWebDownloadError.byteLimitExceeded {
      throw KnowledgeLibraryError.sourceLimitExceeded(CoreL10n.text("网页内容超过 12 MB，下载已停止，请改用文件导入。"))
    } catch {
      throw KnowledgeLibraryError.networkFailure(error.localizedDescription)
    }
    let finalURL = download.response.url ?? url

    let candidate = try candidate(
      data: download.data,
      sourceName: finalURL.host ?? finalURL.absoluteString,
      sourceURL: finalURL,
      fileExtension: finalURL.pathExtension.nilIfEmpty ?? "html",
      preferredKind: .webpage,
      sourceModifiedAt: nil
    )
    return KnowledgeImportPreview(sourceName: finalURL.absoluteString, candidates: [candidate])
  }

  public func makeRSSImportPreview(article: RSSArticle) async throws -> KnowledgeImportPreview {
    let service = self
    let task = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      return try service.makeRSSImportPreviewSynchronously(article: article)
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  func makeImportPreviewSynchronously(
    sourceURL: URL,
    options: KnowledgeImportOptions,
    execution: KnowledgeImportExecution? = nil
  ) throws -> KnowledgeImportPreview {
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory) else {
      throw KnowledgeLibraryError.unreadableSource(sourceURL.path)
    }

    if isDirectory.boolValue {
      return try makeFolderPreview(sourceURL, options: options, execution: execution)
    }

    let candidate = try fileCandidate(sourceURL, options: options, execution: execution)
    return KnowledgeImportPreview(sourceName: sourceURL.lastPathComponent, candidates: [candidate])
  }

  func makeRSSImportPreviewSynchronously(article: RSSArticle) throws -> KnowledgeImportPreview {
    let contentHTML = article.contentHTML.trimmingCharacters(in: .whitespacesAndNewlines)
    let summaryHTML = article.summaryHTML.trimmingCharacters(in: .whitespacesAndNewlines)
    let snapshotHTML =
      article.webPageSnapshotHTML?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let cachedHTML =
      !contentHTML.isEmpty
      ? article.contentHTML
      : !summaryHTML.isEmpty
        ? article.summaryHTML
        : snapshotHTML
    guard !cachedHTML.isEmpty else {
      throw KnowledgeLibraryError.emptyContent(
        article.title.nilIfEmpty ?? CoreL10n.text("RSS 文章")
      )
    }

    let sourceName = article.link?.host?.nilIfEmpty ?? "RSS"
    var importedCandidate = try candidate(
      data: Data(cachedHTML.utf8),
      sourceName: sourceName,
      sourceURL: article.link,
      fileExtension: "html",
      preferredKind: .article,
      sourceModifiedAt: article.fetchedAt
    )
    importedCandidate.title = article.title.nilIfEmpty ?? importedCandidate.title
    importedCandidate.authors = article.author?.nilIfEmpty.map { [$0] } ?? []
    importedCandidate.summary = article.readableSummary
    importedCandidate.tags = article.tags
    importedCandidate.capturedText = article.readableText.nilIfEmpty

    return KnowledgeImportPreview(
      sourceName: "RSS · \(importedCandidate.title)",
      candidates: [importedCandidate]
    )
  }

  func makeImportPreviewSynchronously(
    sourceURLs: [URL],
    options: KnowledgeImportOptions,
    execution: KnowledgeImportExecution? = nil
  ) throws -> KnowledgeImportPreview {
    var seenTopLevelPaths = Set<String>()
    let uniqueSourceURLs = sourceURLs.compactMap { sourceURL -> URL? in
      guard sourceURL.isFileURL else { return nil }
      let canonicalURL = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
      return seenTopLevelPaths.insert(canonicalURL.path).inserted ? canonicalURL : nil
    }

    guard !uniqueSourceURLs.isEmpty else {
      throw KnowledgeLibraryError.noImportableSources("请拖入本机文件或文件夹。")
    }
    guard uniqueSourceURLs.count <= 100 else {
      throw KnowledgeLibraryError.sourceLimitExceeded(CoreL10n.text("一次最多拖入 100 个文件或文件夹，请分批导入。"))
    }

    var candidates: [KnowledgeImportCandidate] = []
    var warnings: [String] = []
    var seenSourcePaths = Set<String>()
    var seenContentHashes = Set<String>()
    var totalOriginalBytes = 0

    for sourceURL in uniqueSourceURLs {
      try Task.checkCancellation()
      let preview: KnowledgeImportPreview
      do {
        preview = try makeImportPreviewSynchronously(
          sourceURL: sourceURL,
          options: options,
          execution: execution
        )
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        warnings.append("\(sourceURL.lastPathComponent)：\(error.localizedDescription)")
        continue
      }

      warnings.append(contentsOf: preview.warnings)
      for candidate in preview.candidates {
        try Task.checkCancellation()
        let sourcePath = candidate.sourceURL?
          .standardizedFileURL
          .resolvingSymlinksInPath()
          .path
        let repeatsSource = sourcePath.map { !seenSourcePaths.insert($0).inserted } ?? false
        let repeatsContent = !seenContentHashes.insert(candidate.originalContentHash).inserted
        guard !repeatsSource, !repeatsContent else {
          warnings.append("跳过了重复拖入的资料：\(candidate.sourceName)")
          continue
        }

        totalOriginalBytes += candidate.originalData?.count ?? 0
        guard candidates.count < 500 else {
          throw KnowledgeLibraryError.sourceLimitExceeded(CoreL10n.text("一次最多导入 500 个资料文件，请分批重试。"))
        }
        guard totalOriginalBytes <= 100 * 1_024 * 1_024 else {
          throw KnowledgeLibraryError.sourceLimitExceeded(CoreL10n.text("拖入资料总量超过 100 MB，请分批导入。"))
        }
        candidates.append(candidate)
      }
    }

    guard !candidates.isEmpty else {
      throw KnowledgeLibraryError.noImportableSources(
        warnings.joined(separator: "；").nilIfEmpty ?? "没有找到支持的文件。"
      )
    }

    let sourceName =
      uniqueSourceURLs.count == 1
      ? uniqueSourceURLs[0].lastPathComponent
      : "\(uniqueSourceURLs.count) 个拖放项目"
    return KnowledgeImportPreview(
      sourceName: sourceName,
      candidates: candidates,
      warnings: warnings
    )
  }

  func makeFolderPreview(
    _ directoryURL: URL,
    options: KnowledgeImportOptions,
    execution: KnowledgeImportExecution? = nil
  ) throws -> KnowledgeImportPreview {
    let canonicalRoot = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
    guard
      let enumerator = fileManager.enumerator(
        at: directoryURL,
        includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
      )
    else {
      throw KnowledgeLibraryError.unreadableSource(directoryURL.path)
    }

    var candidates: [KnowledgeImportCandidate] = []
    var warnings: [String] = []
    var totalBytes = 0
    let supportedExtensions = Set([
      "md", "markdown", "mdx", "txt", "text", "html", "htm", "mhtml", "mht", "pdf", "jpg", "jpeg",
      "png", "heic", "heif", "webp", "epub", "docx", "rtf", "bib", "bibtex", "ris",
    ])

    for case let fileURL as URL in enumerator {
      try Task.checkCancellation()
      guard supportedExtensions.contains(fileURL.pathExtension.lowercased()) else { continue }
      guard candidates.count < 500 else {
        throw KnowledgeLibraryError.sourceLimitExceeded(
          CoreL10n.text("一次最多导入 500 个资料文件，请拆分文件夹后重试。")
        )
      }

      let canonicalFile = fileURL.standardizedFileURL.resolvingSymlinksInPath()
      let rootPrefix =
        canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
      guard canonicalFile.path.hasPrefix(rootPrefix) else {
        warnings.append("跳过了指向所选文件夹外部的符号链接：\(fileURL.lastPathComponent)")
        continue
      }

      let values = try canonicalFile.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      guard values.isRegularFile == true else { continue }
      let fileBytes = values.fileSize ?? 0
      totalBytes += fileBytes
      guard totalBytes <= 100 * 1_024 * 1_024 else {
        throw KnowledgeLibraryError.sourceLimitExceeded(CoreL10n.text("文件夹资料总量超过 100 MB，请分批导入。"))
      }

      do {
        candidates.append(try fileCandidate(canonicalFile, options: options, execution: execution))
      } catch let error as KnowledgeLibraryError {
        warnings.append(error.localizedDescription)
      } catch let error as KnowledgePDFOCRExtractionFailure {
        warnings.append("\(canonicalFile.lastPathComponent)：\(error.localizedDescription)")
      }
    }

    return KnowledgeImportPreview(
      sourceName: directoryURL.lastPathComponent,
      candidates: candidates,
      warnings: warnings
    )
  }

  func fileCandidate(
    _ sourceURL: URL,
    options: KnowledgeImportOptions,
    execution: KnowledgeImportExecution? = nil
  ) throws -> KnowledgeImportCandidate {
    try execution?.checkCancellation()
    execution?.report(.readingSource(sourceName: sourceURL.lastPathComponent))
    let values = try sourceURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
    let fileSize = values.fileSize ?? 0
    guard fileSize <= 50 * 1_024 * 1_024 else {
      throw KnowledgeLibraryError.sourceLimitExceeded(
        CoreL10n.format("文件超过 50 MB：%@", sourceURL.lastPathComponent)
      )
    }
    let lowerExtension = sourceURL.pathExtension.lowercased()
    let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp"]
    let isImage = imageExtensions.contains(lowerExtension)
    if isImage, fileSize > 25 * 1_024 * 1_024 {
      throw KnowledgeLibraryError.sourceLimitExceeded(
        CoreL10n.format("图片超过 25 MB：%@", sourceURL.lastPathComponent)
      )
    }
    // Store the bytes read here unchanged. Image extraction below validates the
    // actual type, frame count and pixel budget and generates OCR separately.
    guard
      let data = try? BoundedFileReader.data(
        at: sourceURL,
        maximumByteCount: (isImage ? 25 : 50) * 1_024 * 1_024
      )
    else {
      throw KnowledgeLibraryError.unreadableSource(sourceURL.path)
    }
    return try candidate(
      data: data,
      sourceName: sourceURL.lastPathComponent,
      sourceURL: isImage ? nil : sourceURL.standardizedFileURL,
      fileExtension: lowerExtension,
      preferredKind: nil,
      sourceModifiedAt: values.contentModificationDate,
      options: options,
      execution: execution
    )
  }

  func candidate(
    data: Data,
    sourceName: String,
    sourceURL: URL?,
    fileExtension: String,
    preferredKind: KnowledgeDocumentKind?,
    sourceModifiedAt: Date?,
    options: KnowledgeImportOptions = KnowledgeImportOptions(),
    execution: KnowledgeImportExecution? = nil
  ) throws -> KnowledgeImportCandidate {
    let lowerExtension = fileExtension.lowercased()
    let originalHash = KnowledgeChunkingService.contentHash(for: data)
    let isImageExtension = ["jpg", "jpeg", "png", "heic", "heif", "webp"].contains(lowerExtension)
    let isOCREligibleExtension = isImageExtension || lowerExtension == "pdf"
    var effectiveOptions = options
    var precheckedDuplicateDocument: KnowledgeDocument?
    if isOCREligibleExtension,
      let precheck = try database().existingDocument(
        sourceURL: isImageExtension ? nil : sourceURL,
        originalHash: originalHash,
        normalizedHash: "",
        parserVersion: Self.parserVersion,
        kind: isImageExtension ? .image : .pdf
      ),
      precheck.identical,
      !precheck.document.isArchived
    {
      precheckedDuplicateDocument = precheck.document
      effectiveOptions.performsPDFOCR = false
      effectiveOptions.performsImageOCR = false
    }

    var extraction = try contentExtractionService.extract(
      data: data,
      sourceName: sourceName,
      fileExtension: lowerExtension,
      preferredKind: preferredKind,
      options: effectiveOptions,
      execution: execution
    )
    if let duplicate = precheckedDuplicateDocument,
      extraction.sections.isEmpty || (extraction.kind == .image && extraction.capturedText == nil),
      let storedText = try normalizedText(documentID: duplicate.id).nilIfEmpty
    {
      extraction.sections = [KnowledgeExtractedSection(text: storedText)]
      extraction.warnings = []
    }
    let normalizedImageExtension: String?
    if extraction.kind == .image {
      guard let metadata = extraction.imageMetadata,
        imageExtension(lowerExtension, matches: metadata.imageTypeIdentifier)
      else {
        throw KnowledgeLibraryError.unsupportedSource("图片扩展名与实际类型不一致：\(sourceName)")
      }
      normalizedImageExtension =
        metadata.imageTypeIdentifier == "public.jpeg" ? "jpg" : lowerExtension
    } else {
      normalizedImageExtension = lowerExtension.nilIfEmpty
    }

    let normalizedText = normalizedText(from: extraction.sections)
    guard !normalizedText.isEmpty else {
      throw KnowledgeLibraryError.emptyContent(sourceName)
    }

    let normalizedHash = KnowledgeChunkingService.contentHash(for: normalizedText)
    let existing = try database().existingDocument(
      sourceURL: extraction.kind == .image ? nil : sourceURL,
      originalHash: originalHash,
      normalizedHash: normalizedHash,
      parserVersion: Self.parserVersion,
      kind: extraction.kind
    )
    let disposition: KnowledgeImportDisposition
    if let existing {
      disposition = existing.identical ? .duplicate : .update
    } else {
      disposition = .new
    }

    return KnowledgeImportCandidate(
      existingDocumentID: existing?.document.id,
      expectedCurrentRevisionID: existing?.document.currentRevisionID,
      disposition: disposition,
      kind: preferredKind ?? extraction.kind,
      title: extraction.title.nilIfEmpty ?? contentExtractionService.humanizedFilename(sourceName),
      authors: extraction.authors,
      language: extraction.language,
      summary: extraction.summary,
      tags: extraction.tags,
      sourceURL: extraction.kind == .image ? nil : sourceURL,
      sourceName: sourceName,
      sourceModifiedAt: sourceModifiedAt,
      allowsLocalSemanticIndex: extraction.kind == .image ? false : nil,
      originalFilenameExtension: normalizedImageExtension,
      imageMetadata: extraction.imageMetadata,
      originalData: data,
      capturedText: extraction.capturedText,
      originalContentHash: originalHash,
      normalizedText: normalizedText,
      normalizedContentHash: normalizedHash,
      sections: extraction.sections,
      warnings: extraction.warnings
    )
  }

  private func imageExtension(_ fileExtension: String, matches typeIdentifier: String) -> Bool {
    switch typeIdentifier {
    case "public.jpeg": return ["jpg", "jpeg"].contains(fileExtension)
    case "public.png": return fileExtension == "png"
    case "public.heic": return fileExtension == "heic"
    case "public.heif": return fileExtension == "heif"
    case "org.webmproject.webp": return fileExtension == "webp"
    default: return false
    }
  }

  func normalizedText(from sections: [KnowledgeExtractedSection]) -> String {
    KnowledgeChunkingService.normalizedText(
      sections.map { section in
        var parts: [String] = []
        if let heading = section.headingPath?.nilIfEmpty { parts.append("# \(heading)") }
        if let locator = section.locator?.nilIfEmpty { parts.append("[\(locator)]") }
        parts.append(section.text)
        return parts.joined(separator: "\n\n")
      }.joined(separator: "\n\n")
    )
  }

}
