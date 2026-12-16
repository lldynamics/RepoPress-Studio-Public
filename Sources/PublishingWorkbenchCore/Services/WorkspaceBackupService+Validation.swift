import CryptoKit
import Foundation
import PublishingBackupCore
import PublishingKnowledgeCore

extension WorkspaceBackupService {
  func categorySummaries(
    for records: [WorkspaceBackupFileRecord],
    selectedCategories: Set<WorkspaceBackupCategory>
  ) -> [WorkspaceBackupCategorySummary] {
    WorkspaceBackupCategory.allCases.filter { selectedCategories.contains($0) }.map { category in
      let matching = records.filter { record in
        switch category {
        case .workbench:
          return record.component == .workbenchState || record.component == .draftAttachments
        case .knowledgeLibrary: return record.component == .knowledgeLibrary
        case .rssReader: return record.component == .rssReader
        case .operationHistory: return record.component == .operationHistory
        }
      }
      return WorkspaceBackupCategorySummary(
        category: category, fileCount: matching.count,
        byteCount: matching.reduce(0) { $0 + $1.byteCount }
      )
    }
  }

  func validateCategoryClosure(
    manifest: WorkspaceBackupManifest,
    selectedCategories: Set<WorkspaceBackupCategory>
  ) throws {
    let records = manifest.files
    func has(_ component: WorkspaceBackupComponent) -> Bool {
      records.contains { $0.component == component }
    }
    guard has(.workbenchState) == selectedCategories.contains(.workbench),
      !has(.draftAttachments) || selectedCategories.contains(.workbench),
      has(.knowledgeLibrary) == selectedCategories.contains(.knowledgeLibrary),
      has(.rssReader) == selectedCategories.contains(.rssReader),
      has(.operationHistory) == selectedCategories.contains(.operationHistory)
    else {
      throw WorkspaceBackupError.invalidManifest(CoreL10n.text("备份类别与文件依赖不一致"))
    }
    if selectedCategories.contains(.workbench),
      records.first(where: { $0.relativePath == Self.workbenchRelativePath }) == nil
    {
      throw WorkspaceBackupError.missingFile(Self.workbenchRelativePath)
    }
    if selectedCategories.contains(.knowledgeLibrary),
      !records.contains(where: { $0.relativePath.hasPrefix(Self.knowledgePackageName + "/") })
    {
      throw WorkspaceBackupError.missingFile(Self.knowledgePackageName)
    }
    if selectedCategories.contains(.rssReader),
      !records.contains(where: { $0.relativePath == Self.rssDatabaseRelativePath })
    {
      throw WorkspaceBackupError.missingFile(Self.rssDatabaseRelativePath)
    }
    if selectedCategories.contains(.operationHistory),
      !records.contains(where: { $0.relativePath == Self.operationHistoryRelativePath })
    {
      throw WorkspaceBackupError.missingFile(Self.operationHistoryRelativePath)
    }
  }

  func validatedBackup(
    at packageURL: URL,
    currentApplicationVersion: String? = nil
  ) throws -> ValidatedBackup {
    try Task.checkCancellation()
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: packageURL.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      throw WorkspaceBackupError.sourceUnavailable(packageURL.path)
    }
    let packageValues = try packageURL.resourceValues(forKeys: [.isSymbolicLinkKey])
    guard packageValues.isSymbolicLink != true else {
      throw WorkspaceBackupError.invalidPath(packageURL.path)
    }

    let manifestURL = packageURL.appendingPathComponent(Self.manifestFileName)
    let manifestData = try boundedData(
      at: manifestURL,
      maximumByteCount: limits.maximumManifestByteCount,
      relativePath: Self.manifestFileName
    )
    let manifest: WorkspaceBackupManifest
    do {
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      manifest = try decoder.decode(WorkspaceBackupManifest.self, from: manifestData)
    } catch {
      throw WorkspaceBackupError.invalidManifest(error.localizedDescription)
    }
    guard manifest.formatVersion >= WorkspaceBackupManifest.minimumSupportedFormatVersion,
      manifest.formatVersion <= WorkspaceBackupManifest.currentFormatVersion
    else {
      throw WorkspaceBackupError.unsupportedFormat(manifest.formatVersion)
    }
    guard !manifest.includesAPIKeys else {
      throw WorkspaceBackupError.apiKeysNotAllowed
    }
    guard manifest.fileCount == manifest.files.count else {
      throw WorkspaceBackupError.invalidManifest(CoreL10n.text("文件数量与清单不一致"))
    }
    guard manifest.attachmentReferenceCount == manifest.attachmentReferences.count else {
      throw WorkspaceBackupError.invalidManifest(
        CoreL10n.text("附件引用数量与清单不一致")
      )
    }
    // Check all declared budgets before summary arithmetic or payload access.
    let declaredTotalByteCount = try validateFileLimits(manifest.files)
    guard declaredTotalByteCount == manifest.totalByteCount else {
      throw WorkspaceBackupError.invalidManifest(CoreL10n.text("总大小与文件清单不一致"))
    }
    let selectedCategories: Set<WorkspaceBackupCategory>
    if manifest.formatVersion >= 4 {
      guard let declared = manifest.selectedCategories,
        !declared.isEmpty,
        Set(declared).count == declared.count,
        let summaries = manifest.categorySummaries
      else {
        throw WorkspaceBackupError.invalidManifest(CoreL10n.text("备份类别清单无效"))
      }
      selectedCategories = Set(declared)
      guard
        summaries == categorySummaries(for: manifest.files, selectedCategories: selectedCategories)
      else {
        throw WorkspaceBackupError.invalidManifest(CoreL10n.text("备份类别统计与文件清单不一致"))
      }
      try validateCategoryClosure(manifest: manifest, selectedCategories: selectedCategories)
    } else {
      selectedCategories = Set(WorkspaceBackupCategory.allCases)
    }

    var filesByPath: [String: WorkspaceBackupFileRecord] = [:]
    for record in manifest.files {
      try Task.checkCancellation()
      try validateRelativePath(record.relativePath)
      guard filesByPath.updateValue(record, forKey: record.relativePath) == nil else {
        throw WorkspaceBackupError.invalidManifest(
          CoreL10n.format("文件路径重复：%@", record.relativePath)
        )
      }
      guard component(for: record.relativePath) == record.component else {
        throw WorkspaceBackupError.invalidManifest(
          CoreL10n.format("组件与文件路径不一致：%@", record.relativePath)
        )
      }
      if record.relativePath.hasPrefix(Self.retiredFeatureArchivesRelativePrefix + "/"),
        manifest.formatVersion < WorkspaceBackupManifest.retiredArchivesFormatVersion
      {
        throw WorkspaceBackupError.invalidManifest(
          CoreL10n.text("退役归档要求 v5 备份格式")
        )
      }
    }
    let fileSystem = try WorkspaceRestoreFileSystem(rootURL: packageURL)
    var remainingByteCount = declaredTotalByteCount
    for record in manifest.files {
      try validateBackupPayload(
        record, under: packageURL, fileSystem: fileSystem,
        remainingByteCount: &remainingByteCount)
    }
    let actualPaths = try regularFilePaths(in: packageURL).filter {
      $0 != Self.manifestFileName
    }
    let actualPathSet = Set(actualPaths)
    guard actualPathSet.count == filesByPath.count,
      filesByPath.keys.allSatisfy(actualPathSet.contains)
    else {
      let missing = filesByPath.keys.filter { !actualPathSet.contains($0) }.sorted()
      let extra = actualPathSet.filter { filesByPath[$0] == nil }.sorted()
      let missingSummary = missing.joined(separator: ", ").nilIfEmpty ?? CoreL10n.text("无")
      let extraSummary = extra.joined(separator: ", ").nilIfEmpty ?? CoreL10n.text("无")
      throw WorkspaceBackupError.invalidManifest(
        CoreL10n.format(
          "实际文件与清单不同；缺少 %@，多出 %@",
          missingSummary,
          extraSummary
        )
      )
    }
    guard
      manifest.components
        == componentSummaries(
          for: manifest.files,
          formatVersion: manifest.formatVersion
        )
    else {
      throw WorkspaceBackupError.invalidManifest(
        CoreL10n.text("组件统计与文件清单不一致")
      )
    }

    var snapshot: WorkbenchSnapshot?
    if manifest.formatVersion < 4 || selectedCategories.contains(.workbench) {
      let workbenchData = try verifiedPayloadData(
        relativePath: Self.workbenchRelativePath,
        under: packageURL,
        fileSystem: fileSystem,
        manifest: manifest,
        maximumByteCount: Int(clamping: limits.maximumWorkbenchByteCount)
      )
      do {
        let decoded = try JSONDecoder.workbench.decode(WorkbenchSnapshot.self, from: workbenchData)
        try WorkbenchSnapshotSemanticValidator.validate(decoded)
        try DraftEditingActivityTransport.validateCompatibility(
          DraftEditingActivityTransport.allDrafts(in: decoded))
        guard
          manifest.formatVersion >= 6
            || !DraftEditingActivityTransport.containsActivity(in: decoded)
        else {
          throw WorkspaceBackupError.invalidWorkbenchSnapshot("Editing activity requires backup v6")
        }
        snapshot = decoded
      } catch {
        throw WorkspaceBackupError.invalidWorkbenchSnapshot(error.localizedDescription)
      }
      guard let snapshot else { throw WorkspaceBackupError.missingFile(Self.workbenchRelativePath) }
      try validateAttachmentReferences(
        in: snapshot, references: manifest.attachmentReferences, filesByPath: filesByPath)
      guard manifest.profileCount == snapshot.profiles.count,
        manifest.draftCount == snapshot.drafts.count,
        manifest.draftVersionCount == snapshot.draftVersions.count,
        manifest.releaseRecordCount == snapshot.releaseRecords.count,
        manifest.unresolvedAttachmentCount == unresolvedAttachmentCount(in: snapshot)
      else {
        throw WorkspaceBackupError.invalidManifest(CoreL10n.text("工作区数据统计与快照不一致"))
      }
    } else if manifest.attachmentReferences.isEmpty,
      manifest.profileCount == 0, manifest.draftCount == 0,
      manifest.draftVersionCount == 0, manifest.releaseRecordCount == 0,
      manifest.attachmentReferenceCount == 0, manifest.unresolvedAttachmentCount == 0
    {
      snapshot = nil
    } else {
      throw WorkspaceBackupError.invalidManifest(CoreL10n.text("未选择工作台却包含工作台数据"))
    }

    var operationRecordCount: Int?
    if manifest.formatVersion >= 3,
      manifest.formatVersion < 4 || selectedCategories.contains(.operationHistory)
    {
      try Task.checkCancellation()
      guard
        manifest.files.contains(where: {
          $0.relativePath == Self.operationHistoryRelativePath
            && $0.component == .operationHistory
        })
      else {
        throw WorkspaceBackupError.missingFile(Self.operationHistoryRelativePath)
      }
      let operationHistoryData = try verifiedPayloadData(
        relativePath: Self.operationHistoryRelativePath,
        under: packageURL,
        fileSystem: fileSystem,
        manifest: manifest,
        maximumByteCount: WorkbenchOperationLedgerPersistence.maximumLedgerByteCount
      )
      do {
        operationRecordCount = try WorkbenchOperationLedgerPersistence.decodedDocument(
          from: operationHistoryData
        ).records.count
      } catch {
        throw WorkspaceBackupError.invalidManifest(error.localizedDescription)
      }
    }

    let knowledgeURL = packageURL.appendingPathComponent(Self.knowledgePackageName)
    var knowledgeDocumentCount: Int?
    if manifest.formatVersion < 4 || selectedCategories.contains(.knowledgeLibrary) {
      do {
        knowledgeDocumentCount = try KnowledgeLibraryService(
          rootURL: knowledgeURL, fileManager: fileManager
        )
        .inspectBackupSynchronously(at: knowledgeURL).documentCount
      } catch {
        throw WorkspaceBackupError.knowledgeLibraryInvalid(error.localizedDescription)
      }
    }

    let includesRSS = manifest.files.contains {
      $0.relativePath == Self.rssDatabaseRelativePath && $0.component == .rssReader
    }
    var rssInspection: RSSReaderBackupInspection?
    if manifest.formatVersion == 2 || includesRSS
      || (manifest.formatVersion >= 4 && selectedCategories.contains(.rssReader))
    {
      guard includesRSS else {
        throw WorkspaceBackupError.missingFile(Self.rssDatabaseRelativePath)
      }
      do {
        rssInspection = try RSSReaderBackupService(fileManager: fileManager).inspectBackup(
          at: packageURL.appendingPathComponent(Self.rssDatabaseRelativePath)
        )
      } catch {
        throw WorkspaceBackupError.rssReaderInvalid(error.localizedDescription)
      }
    }

    var preview = WorkspaceBackupPreview(
      backupURL: packageURL,
      createdAt: manifest.createdAt,
      applicationVersion: manifest.applicationVersion,
      formatVersion: manifest.formatVersion,
      compatibility: compatibility(
        backupApplicationVersion: manifest.applicationVersion,
        currentApplicationVersion: currentApplicationVersion
      ),
      includesAPIKeys: manifest.includesAPIKeys,
      profileCount: manifest.profileCount,
      draftCount: manifest.draftCount,
      draftVersionCount: manifest.draftVersionCount,
      releaseRecordCount: manifest.releaseRecordCount,
      attachmentReferenceCount: manifest.attachmentReferenceCount,
      unresolvedAttachmentCount: manifest.unresolvedAttachmentCount,
      components: manifest.components,
      fileCount: manifest.fileCount,
      totalByteCount: manifest.totalByteCount
    )
    preview.operationRecordCount = operationRecordCount
    preview.knowledgeDocumentCount = knowledgeDocumentCount
    preview.rssFeedCount = rssInspection?.feedCount
    preview.rssArticleCount = rssInspection?.articleCount
    preview.manifestDigest = Data(SHA256.hash(data: manifestData))
    preview.verifiedCategories = availableCategories(in: manifest)
    return ValidatedBackup(
      manifest: manifest, filesByPath: filesByPath, snapshot: snapshot, preview: preview)
  }

  func compatibility(
    backupApplicationVersion: String,
    currentApplicationVersion: String?
  ) -> WorkspaceBackupCompatibility {
    guard let currentApplicationVersion,
      let backupComponents = versionComponents(backupApplicationVersion),
      let currentComponents = versionComponents(currentApplicationVersion)
    else {
      return .unknownApplicationVersion
    }
    if backupComponents == currentComponents {
      return .compatible
    }
    return backupComponents.lexicographicallyPrecedes(currentComponents)
      ? .createdByOlderApplication
      : .createdByNewerApplication
  }

  func versionComponents(_ rawVersion: String) -> [Int]? {
    let components = rawVersion.split { character in
      !character.isNumber
    }
    let numbers = components.compactMap { Int($0) }
    guard !numbers.isEmpty else {
      return nil
    }
    var normalized = numbers
    while normalized.last == 0, normalized.count > 1 {
      normalized.removeLast()
    }
    return normalized
  }

  func validateAttachmentReferences(
    in snapshot: WorkbenchSnapshot,
    references: [WorkspaceBackupAttachmentReference],
    filesByPath: [String: WorkspaceBackupFileRecord]
  ) throws {
    var markers = Set<String>()
    var archivePaths = Set<String>()
    var restoredPaths = Set<String>()
    for reference in references {
      guard reference.marker.hasPrefix(Self.attachmentMarkerPrefix),
        reference.marker.dropFirst(Self.attachmentMarkerPrefix.count).isEmpty == false,
        markers.insert(reference.marker).inserted
      else {
        throw WorkspaceBackupError.invalidAttachmentReference(reference.marker)
      }
      try validateRelativePath(reference.archiveRelativePath)
      try validateRelativePath(reference.restoredRelativePath)
      guard reference.archiveRelativePath.hasPrefix(Self.attachmentsDirectoryName + "/"),
        reference.restoredRelativePath.hasPrefix("WorkspaceBackup/"),
        filesByPath[reference.archiveRelativePath]?.component == .draftAttachments,
        archivePaths.insert(reference.archiveRelativePath).inserted,
        restoredPaths.insert(reference.restoredRelativePath).inserted
      else {
        throw WorkspaceBackupError.invalidAttachmentReference(reference.marker)
      }
    }
    for attachment in allAttachments(in: snapshot) {
      guard let sourcePath = attachment.sourceFilePath,
        !sourcePath.isEmpty
      else {
        continue
      }
      guard sourcePath.hasPrefix(Self.attachmentMarkerPrefix),
        markers.contains(sourcePath)
      else {
        throw WorkspaceBackupError.invalidAttachmentReference(sourcePath)
      }
    }
  }

  func unresolvedAttachmentCount(in snapshot: WorkbenchSnapshot) -> Int {
    allAttachments(in: snapshot).reduce(into: 0) { count, attachment in
      guard
        let sourcePath = attachment.sourceFilePath?.trimmingCharacters(in: .whitespacesAndNewlines),
        !sourcePath.isEmpty
      else {
        count += 1
        return
      }
    }
  }

  func component(for relativePath: String) -> WorkspaceBackupComponent? {
    if relativePath == Self.workbenchRelativePath { return .workbenchState }
    if relativePath.hasPrefix(Self.retiredFeatureArchivesRelativePrefix + "/") {
      return .workbenchState
    }
    if relativePath == Self.operationHistoryRelativePath { return .operationHistory }
    if relativePath.hasPrefix(Self.attachmentsDirectoryName + "/") {
      return .draftAttachments
    }
    if relativePath.hasPrefix(Self.knowledgePackageName + "/") {
      return .knowledgeLibrary
    }
    if relativePath == Self.rssDatabaseRelativePath
      || relativePath.hasPrefix(Self.rssMediaRelativePrefix + "/")
    {
      return .rssReader
    }
    return nil
  }

  func componentSummaries(
    for records: [WorkspaceBackupFileRecord],
    formatVersion: Int
  ) -> [WorkspaceBackupComponentSummary] {
    let components = WorkspaceBackupComponent.allCases.filter { component in
      switch component {
      case .rssReader:
        return formatVersion >= 2
      case .operationHistory:
        return formatVersion >= 3
      case .workbenchState, .draftAttachments, .knowledgeLibrary:
        return true
      }
    }
    return components.map { component in
      let matching = records.filter { $0.component == component }
      return WorkspaceBackupComponentSummary(
        component: component,
        fileCount: matching.count,
        byteCount: matching.reduce(0) { $0 + $1.byteCount }
      )
    }
  }

  func recordsInDirectory(
    _ directoryURL: URL,
    relativePrefix: String,
    component: WorkspaceBackupComponent,
    under rootURL: URL
  ) throws -> [WorkspaceBackupFileRecord] {
    let files = try regularFileURLs(in: directoryURL)
    return try files.map { fileURL in
      try Task.checkCancellation()
      let relativePath = try relativePath(of: fileURL, under: rootURL)
      guard relativePath.hasPrefix(relativePrefix + "/") else {
        throw WorkspaceBackupError.invalidPath(relativePath)
      }
      return try fileRecord(
        relativePath: relativePath,
        component: component,
        under: rootURL
      )
    }
  }

  func regularFilePaths(in directoryURL: URL) throws -> [String] {
    try regularFileURLs(in: directoryURL).map {
      try relativePath(of: $0, under: directoryURL)
    }
  }

  func regularFileURLs(in directoryURL: URL) throws -> [URL] {
    guard fileManager.fileExists(atPath: directoryURL.path) else { return [] }
    let rootValues = try directoryURL.resourceValues(
      forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
    )
    guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
      throw WorkspaceBackupError.invalidPath(directoryURL.path)
    }
    guard
      let enumerator = fileManager.enumerator(
        at: directoryURL,
        includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
        options: []
      )
    else {
      throw WorkspaceBackupError.sourceUnavailable(directoryURL.path)
    }
    var files: [URL] = []
    for case let url as URL in enumerator {
      try Task.checkCancellation()
      let values = try url.resourceValues(
        forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
      )
      guard values.isSymbolicLink != true else {
        throw WorkspaceBackupError.invalidPath(url.path)
      }
      if values.isDirectory == true { continue }
      guard values.isRegularFile == true else {
        throw WorkspaceBackupError.invalidPath(url.path)
      }
      files.append(url)
    }
    return files.sorted { $0.path < $1.path }
  }

  func relativePath(of fileURL: URL, under rootURL: URL) throws -> String {
    let rootPath = rootURL.standardizedFileURL.path
    let filePath = fileURL.standardizedFileURL.path
    let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    guard filePath.hasPrefix(prefix) else {
      throw WorkspaceBackupError.invalidPath(filePath)
    }
    let relativePath = String(filePath.dropFirst(prefix.count))
    try validateRelativePath(relativePath)
    return relativePath
  }

  func validateRelativePath(_ path: String) throws {
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    guard !path.isEmpty,
      !path.hasPrefix("/"),
      !path.contains("\\"),
      !path.contains("\0"),
      components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
    else {
      throw WorkspaceBackupError.invalidPath(path)
    }
  }

  func fileRecord(
    relativePath: String,
    component: WorkspaceBackupComponent,
    under rootURL: URL
  ) throws -> WorkspaceBackupFileRecord {
    try Task.checkCancellation()
    try validateRelativePath(relativePath)
    let url = rootURL.appendingPathComponent(relativePath)
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true else {
      throw WorkspaceBackupError.missingFile(relativePath)
    }
    let byteCount = try fileSize(of: url, relativePath: relativePath)
    guard byteCount <= limits.maximumSingleFileByteCount else {
      throw WorkspaceBackupError.fileTooLarge(
        path: relativePath,
        maximumByteCount: limits.maximumSingleFileByteCount
      )
    }
    return WorkspaceBackupFileRecord(
      relativePath: relativePath,
      component: component,
      byteCount: byteCount,
      sha256: try sha256(of: url, relativePath: relativePath)
    )
  }

  func verifiedPayloadData(
    relativePath: String,
    under rootURL: URL,
    fileSystem: WorkspaceRestoreFileSystem,
    manifest: WorkspaceBackupManifest,
    maximumByteCount: Int
  ) throws -> Data {
    guard
      let expected = manifest.files.first(where: { $0.relativePath == relativePath })
    else {
      throw WorkspaceBackupError.missingFile(relativePath)
    }
    let data = try fileSystem.read(
      rootURL.appendingPathComponent(relativePath),
      maximumByteCount: maximumByteCount
    )
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard digest == expected.sha256.lowercased(),
      Int64(data.count) == expected.byteCount
    else {
      throw WorkspaceBackupError.checksumMismatch(relativePath)
    }
    return data
  }

}
