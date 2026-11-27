import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingMarkdownCore
import SwiftUI

struct JinfangGalleryEditorSnapshot: Equatable {
  let draftID: UUID
  let title: String
  let bodyMarkdown: String
  let bodyRevision: UInt64
  let editorMetadataRevision: UInt64

  var fullBodyRange: NSRange { NSRange(location: 0, length: (bodyMarkdown as NSString).length) }

  func matches(
    draftID: UUID, bodyMarkdown: String, bodyRevision: UInt64, editorMetadataRevision: UInt64
  ) -> Bool {
    self.draftID == draftID && self.bodyMarkdown.utf8.elementsEqual(bodyMarkdown.utf8)
      && self.bodyRevision == bodyRevision && self.editorMetadataRevision == editorMetadataRevision
  }
}

@MainActor
final class JinfangGalleryEditorSession: ObservableObject, Identifiable {
  let id = UUID()
  let snapshot: JinfangGalleryEditorSnapshot
  private let originalAttachments: [DraftAttachment]
  private let sourcePath: String
  private let publicRoute: String
  let document: JinfangGalleryDocument
  @Published var images: [JinfangGalleryDocument.Image]
  @Published private(set) var attachments: [DraftAttachment] = []
  @Published private(set) var isImporting = false
  @Published var isApplying = false
  @Published var message: String?
  private(set) var wasApplied = false
  private var importTask: Task<Void, Never>?
  private var isClosed = false
  private let terminationRegistrationID = UUID()
  private let repositoryAccessURL: URL?
  private let hasRepositoryAccess: Bool
  private let importAttachment: (URL, [DraftAttachment]) async throws -> DraftAttachment
  private let validateAttachments: ([DraftAttachment], [DraftAttachment]) throws -> Void
  private let pathConflictError: (String) -> any Error
  private let discardAttachments: ([DraftAttachment]) -> Void
  private let applyChanges: (JinfangGalleryEditorSnapshot, String, [DraftAttachment]) async -> Bool

  init(
    snapshot: JinfangGalleryEditorSnapshot, originalAttachments: [DraftAttachment],
    repositoryRootURL: URL?, sourcePath: String, publicRoute: String,
    importAttachment: @escaping (URL, [DraftAttachment]) async throws -> DraftAttachment,
    validateAttachments: @escaping ([DraftAttachment], [DraftAttachment]) throws -> Void,
    pathConflictError: @escaping (String) -> any Error,
    discardAttachments: @escaping ([DraftAttachment]) -> Void,
    applyChanges: @escaping (JinfangGalleryEditorSnapshot, String, [DraftAttachment]) async -> Bool
  ) {
    self.snapshot = snapshot
    self.originalAttachments = originalAttachments
    self.sourcePath = sourcePath
    self.publicRoute = publicRoute
    repositoryAccessURL = repositoryRootURL
    hasRepositoryAccess = repositoryAccessURL?.startAccessingSecurityScopedResource() ?? false
    document = JinfangGalleryDocument(source: snapshot.bodyMarkdown)
    images = document.images
    self.importAttachment = importAttachment
    self.validateAttachments = validateAttachments
    self.pathConflictError = pathConflictError
    self.discardAttachments = discardAttachments
    self.applyChanges = applyChanges
    WorkspaceTerminationCoordinator.shared.registerSecondaryEditor(
      id: terminationRegistrationID,
      hasUnsavedChanges: { [weak self] in
        guard let self else { return false }
        return self.hasChanges || self.isBusy
      },
      discardAndCleanup: { [weak self] in self?.close() }
    )
  }

  var isBusy: Bool { isImporting || isApplying }

  var hasChanges: Bool {
    do {
      let replacement = try replacementBody()
      return !replacement.utf8.elementsEqual(document.source.utf8)
    } catch {
      return true
    }
  }

  func replacementBody() throws -> String {
    try document.replacing(images: images, currentSource: snapshot.bodyMarkdown)
  }

  func move(_ id: UUID, to target: UUID) {
    guard !isBusy, id != target,
      let origin = images.firstIndex(where: { $0.id == id }),
      let destination = images.firstIndex(where: { $0.id == target })
    else { return }
    let value = images.remove(at: origin)
    images.insert(value, at: destination)
  }

  func move(_ id: UUID, by delta: Int) {
    guard !isBusy, let index = images.firstIndex(where: { $0.id == id }),
      images.indices.contains(index + delta)
    else { return }
    images.swapAt(index, index + delta)
  }

  func moveToEnd(_ id: UUID) {
    guard !isBusy, let index = images.firstIndex(where: { $0.id == id }) else { return }
    images.append(images.remove(at: index))
  }

  func importImages(_ urls: [URL]) {
    guard !isBusy, !isClosed else { return }
    let supported = ImageFileSupport.supportedImageURLs(in: urls)
    guard !supported.isEmpty else {
      message = String(localized: "没有可插入的图片文件。")
      return
    }
    isImporting = true
    message = nil
    importTask = Task { @MainActor in
      defer {
        isImporting = false
        importTask = nil
      }
      var failures: [String] = []
      for url in supported {
        guard !Task.isCancelled, !isClosed else { return }
        var imported: DraftAttachment?
        do {
          let reservation = originalAttachments + attachments
          let attachment = try await importAttachment(url, reservation)
          imported = attachment
          try Task.checkCancellation()
          guard !isClosed else {
            discardAttachments([attachment])
            return
          }
          try validateAttachments([attachment], reservation)
          // Also reserve unregistered source references and existing disk files.
          guard
            !images.contains(where: {
              Self.pathKey($0.source) == Self.pathKey(attachment.relativePublishPath)
            }),
            !repositoryFileExists(attachment.repositoryPath)
          else { throw pathConflictError(attachment.relativePublishPath) }
          let image = try JinfangGalleryDocument.importedImage(
            source: attachment.relativePublishPath, alt: attachment.altText)
          attachments.append(attachment)
          images.append(image)
        } catch is CancellationError {
          if let imported { discardAttachments([imported]) }
          return
        } catch {
          if let imported { discardAttachments([imported]) }
          failures.append(url.lastPathComponent + ": " + error.localizedDescription)
        }
      }
      if !failures.isEmpty { message = failures.joined(separator: "\n") }
    }
  }

  func markApplied() { wasApplied = true }

  func close() {
    guard !isClosed else { return }
    isClosed = true
    WorkspaceTerminationCoordinator.shared.unregisterSecondaryEditor(id: terminationRegistrationID)
    importTask?.cancel()
    if !wasApplied { discardAttachments(attachments) }
    if hasRepositoryAccess { repositoryAccessURL?.stopAccessingSecurityScopedResource() }
  }

  func thumbnailURL(for image: JinfangGalleryDocument.Image) -> URL? {
    if let attachment = (originalAttachments + attachments).first(where: {
      Self.pathKey($0.relativePublishPath) == Self.pathKey(image.source)
        || Self.pathKey($0.repositoryPath) == Self.pathKey(image.source)
    }), let path = attachment.sourceFilePath {
      return URL(fileURLWithPath: path)
    }
    guard let root = repositoryAccessURL else { return nil }
    return Self.repositoryThumbnailURL(
      reference: image.source, sourcePath: sourcePath, publicRoute: publicRoute, root: root)
  }

  static func repositoryThumbnailURL(
    reference: String, sourcePath: String, publicRoute route: String, root: URL
  ) -> URL? {
    var baseComponents = URLComponents()
    baseComponents.scheme = "https"
    baseComponents.host = "jinfang.invalid"
    baseComponents.path = route
    guard !reference.contains("\\"), !reference.hasPrefix("#"),
      !reference.hasPrefix("//"), !reference.contains(":"),
      let base = baseComponents.url,
      let resolved = URL(string: reference, relativeTo: base)?.absoluteURL,
      resolved.host == base.host,
      let decoded = resolved.path(percentEncoded: true).removingPercentEncoding
    else { return nil }
    let publicPath = decoded.precomposedStringWithCanonicalMapping
    let components = publicPath.split(separator: "/", omittingEmptySubsequences: true)
    guard !components.isEmpty, !components.contains(".."), !components.contains("."),
      !publicPath.contains("\\"), !publicPath.contains("\0")
    else { return nil }
    var candidates: [(URL, URL)] = []
    if sourcePath.hasSuffix("/index.md"), publicPath.hasPrefix(route) {
      let directory = root.appendingPathComponent(sourcePath).deletingLastPathComponent()
      candidates.append(
        (directory.appendingPathComponent(String(publicPath.dropFirst(route.count))), directory))
    }
    let staticRoot = root.appendingPathComponent("static")
    candidates.append(
      (staticRoot.appendingPathComponent(String(publicPath.dropFirst())), staticRoot))
    return candidates.compactMap { candidate, boundary -> URL? in
      let file = candidate.standardizedFileURL.resolvingSymlinksInPath()
      let parent = boundary.standardizedFileURL.resolvingSymlinksInPath()
      let repository = root.standardizedFileURL.resolvingSymlinksInPath()
      guard parent.path.hasPrefix(repository.path + "/"),
        file.path.hasPrefix(repository.path + "/"),
        file.path.hasPrefix(parent.path + "/"),
        (try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({
          $0.isRegularFile == true && $0.isSymbolicLink != true
        }) == true
      else { return nil }
      return file
    }.first
  }

  func apply() async -> Bool {
    let body: String
    do {
      body = try replacementBody()
    } catch {
      message = error.localizedDescription
      return false
    }
    return await applyChanges(snapshot, body, attachments)
  }

  private func repositoryFileExists(_ path: String) -> Bool {
    guard let root = repositoryAccessURL else { return false }
    return FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
  }

  private static func pathKey(_ value: String) -> String {
    (value.removingPercentEncoding ?? value).precomposedStringWithCanonicalMapping.lowercased()
  }
}
