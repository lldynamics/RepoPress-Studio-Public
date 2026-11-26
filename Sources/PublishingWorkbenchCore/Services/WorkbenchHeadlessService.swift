import Foundation
import PublishingKnowledgeCore

/// Explicit-root, local-only API for external agents. It never constructs the
/// application store, opens a window, reads credentials or starts background work.
public struct WorkbenchHeadlessService: Sendable {
  public static let maximumRequestBytes = 2 * 1_024 * 1_024
  public static let maximumResponseBytes = 8 * 1_024 * 1_024
  let dataRootURL: URL
  let allowsWrites: Bool
  let commitOperation:
    @Sendable (WorkbenchPersistence, WorkbenchPreparedPersistenceSave) throws
      -> WorkbenchPersistenceSaveResult

  public init(dataRootURL: URL, allowsWrites: Bool = false) {
    self.dataRootURL = dataRootURL
    self.allowsWrites = allowsWrites
    self.commitOperation = { try $0.commit($1) }
  }

  init(
    dataRootURL: URL, allowsWrites: Bool,
    commitOperation:
      @escaping @Sendable (WorkbenchPersistence, WorkbenchPreparedPersistenceSave) throws
      -> WorkbenchPersistenceSaveResult
  ) {
    self.dataRootURL = dataRootURL
    self.allowsWrites = allowsWrites
    self.commitOperation = commitOperation
  }

  /// One JSON request produces one JSON response; errors never escape on stdout
  /// as prose. The caller owns newline framing and must bound input before allocation.
  public func respond(to input: Data) -> Data {
    var requestID: WorkbenchHeadlessJSON = .null
    do {
      guard input.count <= Self.maximumRequestBytes else {
        throw WorkbenchHeadlessFailure(code: "request_too_large", message: "Request exceeds 2 MiB.")
      }
      let decoded = try JSONDecoder().decode(WorkbenchHeadlessJSON.self, from: input)
      guard case .object(let request) = decoded,
        Set(request.keys).isSubset(of: ["version", "id", "command", "arguments"]),
        case .string(let id) = request["id"], !id.isEmpty, id.utf8.count <= 128
      else { throw WorkbenchHeadlessFailure.invalid("Expected an object with a string id.") }
      requestID = .string(id)
      guard request["version"] == .number(1) else {
        throw WorkbenchHeadlessFailure(
          code: "unsupported_version", message: "Use protocol version 1.")
      }
      guard case .string(let command) = request["command"] else {
        throw WorkbenchHeadlessFailure.invalid("Missing command.")
      }
      let arguments: [String: WorkbenchHeadlessJSON]
      if let value = request["arguments"] {
        guard case .object(let object) = value else {
          throw WorkbenchHeadlessFailure.invalid("arguments must be an object.")
        }
        arguments = object
      } else {
        arguments = [:]
      }
      let result = try execute(command, arguments: .init(values: arguments))
      let response = try encode(
        .object([
          "version": .number(1), "id": requestID, "ok": .bool(true), "result": result,
        ]))
      guard response.count <= Self.maximumResponseBytes else {
        throw WorkbenchHeadlessFailure(
          code: "response_too_large", message: "Reduce the query limit.")
      }
      return response
    } catch let failure as WorkbenchHeadlessFailure {
      return errorResponse(id: requestID, code: failure.code, message: failure.message)
    } catch let failure as WorkbenchDataAccessLease.Failure {
      return errorResponse(
        id: requestID, code: "workspace_busy", message: failure.localizedDescription)
    } catch is DecodingError {
      return errorResponse(
        id: requestID, code: "invalid_request", message: "Malformed JSON request.")
    } catch {
      // Do not serialize a complete snapshot, URL credential or raw storage
      // error into a machine response. Existing data remains available for recovery.
      return errorResponse(
        id: requestID, code: "storage_error",
        message:
          "Cannot complete the operation. Re-read the workspace; use the app if recovery is needed."
      )
    }
  }

  private func encode(_ value: WorkbenchHeadlessJSON) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(value)
  }

  private func errorResponse(id: WorkbenchHeadlessJSON, code: String, message: String) -> Data {
    do {
      return try encode(
        .object([
          "version": .number(1), "id": id, "ok": .bool(false),
          "error": .object(["code": .string(code), "message": .string(message)]),
        ]))
    } catch {
      return Data(
        #"{"version":1,"id":null,"ok":false,"error":{"code":"encoding_error","message":"Cannot encode response."}}"#
          .utf8)
    }
  }

  private func execute(_ command: String, arguments: WorkbenchHeadlessArguments) throws
    -> WorkbenchHeadlessJSON
  {
    if command == "capabilities" {
      try arguments.allowing([])
      return .object([
        "protocolVersion": .number(1), "writesEnabled": .bool(allowsWrites),
        "commands": .array(Self.commandNames.map(WorkbenchHeadlessJSON.string)),
        "publicationEnabled": .bool(false), "rssAccess": .string("local_cache_only"),
        "mcpSupported": .bool(true), "nonBlockingInboxSupported": .bool(true),
      ])
    }
    guard Self.commandNames.contains(command) else {
      throw WorkbenchHeadlessFailure(code: "unknown_command", message: "Command is not supported.")
    }
    let isExclusiveWrite = command == "drafts.create" || command == "drafts.update"
    let requiresWritePermission = isExclusiveWrite || command == "inbox.stage"
    guard !requiresWritePermission || allowsWrites else {
      throw WorkbenchHeadlessFailure(
        code: "write_disabled",
        message: "Start with --allow-writes to edit drafts or stage inbox items.")
    }
    let layout = WorkbenchDataRootLayout(rootURL: dataRootURL)
    guard dataRootURL.isFileURL,
      case .existing(let manifest) = WorkbenchDataRootInspector().probe(at: dataRootURL),
      manifest.components.contains(.workbench)
    else {
      throw WorkbenchHeadlessFailure(
        code: "invalid_workspace", message: "Choose an existing RepoPress data root.")
    }
    let access = try WorkbenchDataAccessLease(
      rootURL: layout.rootURL, access: isExclusiveWrite ? .externalWrite : .application)
    defer { withExtendedLifetime(access) {} }
    guard
      try !WorkspaceBackupService.hasUnfinishedRestoreTransaction(
        persistenceFileURL: layout.workbenchFileURL)
    else {
      throw WorkbenchHeadlessFailure(
        code: "recovery_required", message: "Finish workspace restore in the app first.")
    }
    if command == "inbox.stage" {
      return try stageInboxItem(arguments: arguments, layout: layout)
    }
    if command.hasPrefix("rss.") {
      guard manifest.components.contains(.rssReader) else {
        throw WorkbenchHeadlessFailure(
          code: "rss_unavailable", message: "This workspace has no RSS cache.")
      }
      return try readRSS(command, arguments: arguments, layout: layout)
    }
    if command.hasPrefix("knowledge.") || command.hasPrefix("notes.") {
      guard manifest.components.contains(.knowledgeLibrary) else {
        throw WorkbenchHeadlessFailure(
          code: "knowledge_unavailable", message: "This workspace has no Knowledge Library.")
      }
      return try readKnowledge(command, arguments: arguments, layout: layout)
    }
    let persistence = WorkbenchPersistence(fileURL: layout.workbenchFileURL)
    let loaded = try persistence.loadWithRecovery()
    guard let snapshot = loaded.snapshot, loaded.recoveryMessage == nil,
      let revision = persistence.baseline.version(for: persistence.fileURL.path)
    else {
      throw WorkbenchHeadlessFailure(
        code: "recovery_required", message: "Open the app to recover this workspace first.")
    }
    if isExclusiveWrite {
      return try mutate(
        command, arguments: arguments, snapshot: snapshot,
        persistence: persistence, revision: revision)
    }
    if command == "site.health" || command == "site.links" || command == "attachments.list" {
      return try readExtendedWorkspace(
        command, arguments: arguments, snapshot: snapshot, revision: revision)
    }
    return try readWorkspace(command, arguments: arguments, snapshot: snapshot, revision: revision)
  }

  static let commandNames = [
    "capabilities", "workspace.describe", "articles.list", "articles.get",
    "drafts.create", "drafts.update", "rss.feeds", "rss.articles", "rss.get",
    "publish.preflight", "knowledge.search", "knowledge.get", "notes.list", "notes.get",
    "site.health", "site.links", "attachments.list", "inbox.stage",
  ]
}
