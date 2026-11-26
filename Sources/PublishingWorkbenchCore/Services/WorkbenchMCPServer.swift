import Foundation

/// Standard Model Context Protocol (MCP) JSON-RPC 2.0 stdio adapter layered
/// directly over `WorkbenchHeadlessService`. Preserves every local-only,
/// credential-free, revision-checked, and `--allow-writes` boundary.
public struct WorkbenchMCPServer: Sendable {
  public static let supportedProtocolVersions = ["2025-03-26", "2024-11-05"]
  public static let defaultProtocolVersion = "2025-03-26"
  public static let serverName = "repopress-studio"
  public static let serverVersion = "1.0.0"

  private let headlessService: WorkbenchHeadlessService
  private let allowsWrites: Bool

  public init(dataRootURL: URL, allowsWrites: Bool = false) {
    self.headlessService = WorkbenchHeadlessService(
      dataRootURL: dataRootURL,
      allowsWrites: allowsWrites
    )
    self.allowsWrites = allowsWrites
  }

  /// Processes one JSON-RPC 2.0 line. Returns `nil` for valid notifications
  /// that do not expect a response (for example `notifications/initialized`).
  public func handleMessage(_ input: Data) -> Data? {
    guard input.count <= WorkbenchHeadlessService.maximumRequestBytes else {
      return jsonRPCError(id: .null, code: -32600, message: "Request exceeds 2 MiB.")
    }
    let decoded: WorkbenchHeadlessJSON
    do {
      decoded = try JSONDecoder().decode(WorkbenchHeadlessJSON.self, from: input)
    } catch {
      return jsonRPCError(id: .null, code: -32700, message: "Parse error: malformed JSON.")
    }
    guard case .object(let message) = decoded,
      message["jsonrpc"] == .string("2.0"),
      case .string(let method) = message["method"], !method.isEmpty
    else {
      let id = extractID(from: decoded)
      return jsonRPCError(id: id ?? .null, code: -32600, message: "Invalid JSON-RPC 2.0 request.")
    }

    let requestID = message["id"]
    let isNotification = requestID == nil

    if method.hasPrefix("notifications/") {
      return nil
    }
    guard let id = requestID, isValidJSONRPCID(id) else {
      if isNotification { return nil }
      return jsonRPCError(id: .null, code: -32600, message: "Invalid JSON-RPC request id.")
    }

    let params: [String: WorkbenchHeadlessJSON]
    if let rawParams = message["params"] {
      guard case .object(let dict) = rawParams else {
        return jsonRPCError(id: id, code: -32602, message: "params must be an object.")
      }
      params = dict
    } else {
      params = [:]
    }

    switch method {
    case "initialize":
      return handleInitialize(id: id, params: params)
    case "ping":
      return jsonRPCResult(id: id, result: .object([:]))
    case "tools/list":
      return jsonRPCResult(id: id, result: .object(["tools": .array(toolDefinitions())]))
    case "tools/call":
      return handleToolCall(id: id, params: params)
    case "resources/list":
      return jsonRPCResult(id: id, result: .object(["resources": .array(resourceDefinitions())]))
    case "resources/read":
      return handleResourceRead(id: id, params: params)
    default:
      return jsonRPCError(id: id, code: -32601, message: "Method not found: \(method)")
    }
  }

  private func handleInitialize(
    id: WorkbenchHeadlessJSON,
    params: [String: WorkbenchHeadlessJSON]
  ) -> Data {
    let negotiatedVersion: String
    if case .string(let requested) = params["protocolVersion"],
      Self.supportedProtocolVersions.contains(requested)
    {
      negotiatedVersion = requested
    } else {
      negotiatedVersion = Self.defaultProtocolVersion
    }
    return jsonRPCResult(
      id: id,
      result: .object([
        "protocolVersion": .string(negotiatedVersion),
        "capabilities": .object([
          "tools": .object(["listChanged": .bool(false)]),
          "resources": .object(["subscribe": .bool(false), "listChanged": .bool(false)]),
        ]),
        "serverInfo": .object([
          "name": .string(Self.serverName),
          "version": .string(Self.serverVersion),
        ]),
      ])
    )
  }

  private func handleToolCall(
    id: WorkbenchHeadlessJSON,
    params: [String: WorkbenchHeadlessJSON]
  ) -> Data {
    guard case .string(let rawName) = params["name"], !rawName.isEmpty else {
      return jsonRPCError(id: id, code: -32602, message: "Missing tool name.")
    }
    guard let command = resolveCommandName(forTool: rawName) else {
      return jsonRPCError(id: id, code: -32602, message: "Unknown tool: \(rawName)")
    }
    let toolArguments: [String: WorkbenchHeadlessJSON]
    if let rawArgs = params["arguments"] {
      guard case .object(let dict) = rawArgs else {
        return jsonRPCError(id: id, code: -32602, message: "Tool arguments must be an object.")
      }
      toolArguments = dict
    } else {
      toolArguments = [:]
    }

    let headlessRequest: WorkbenchHeadlessJSON = .object([
      "version": .number(1),
      "id": .string("mcp-\(UUID().uuidString)"),
      "command": .string(command),
      "arguments": .object(toolArguments),
    ])

    let requestData: Data
    do {
      requestData = try encodeJSON(headlessRequest)
    } catch {
      return jsonRPCError(id: id, code: -32603, message: "Failed to encode tool invocation.")
    }
    let responseData = headlessService.respond(to: requestData)
    let responseText = String(decoding: responseData, as: UTF8.self)
    var isError = true
    do {
      let decoded = try JSONDecoder().decode(WorkbenchHeadlessJSON.self, from: responseData)
      if case .object(let envelope) = decoded, case .bool(let ok) = envelope["ok"] {
        isError = !ok
      }
    } catch {
      isError = true
    }

    return jsonRPCResult(
      id: id,
      result: .object([
        "content": .array([
          .object([
            "type": .string("text"),
            "text": .string(responseText),
          ])
        ]),
        "isError": .bool(isError),
      ])
    )
  }

  private func handleResourceRead(
    id: WorkbenchHeadlessJSON,
    params: [String: WorkbenchHeadlessJSON]
  ) -> Data {
    guard case .string(let uri) = params["uri"] else {
      return jsonRPCError(id: id, code: -32602, message: "Missing resource uri.")
    }
    let command: String
    switch uri {
    case "repopress://workspace/describe":
      command = "workspace.describe"
    case "repopress://workspace/capabilities":
      command = "capabilities"
    default:
      return jsonRPCError(id: id, code: -32602, message: "Unsupported resource uri: \(uri)")
    }
    let payload: Data
    do {
      payload = try encodeJSON(
        .object([
          "version": .number(1),
          "id": .string("mcp-resource-\(UUID().uuidString)"),
          "command": .string(command),
          "arguments": .object([:]),
        ]))
    } catch {
      return jsonRPCError(id: id, code: -32603, message: "Failed to encode resource request.")
    }
    let responseData = headlessService.respond(to: payload)
    let responseText = String(decoding: responseData, as: UTF8.self)
    return jsonRPCResult(
      id: id,
      result: .object([
        "contents": .array([
          .object([
            "uri": .string(uri),
            "mimeType": .string("application/json"),
            "text": .string(responseText),
          ])
        ])
      ])
    )
  }

  private func resourceDefinitions() -> [WorkbenchHeadlessJSON] {
    [
      .object([
        "uri": .string("repopress://workspace/describe"),
        "name": .string("Workspace Overview"),
        "description": .string("Local RepoPress profiles, article count, and workspace revision."),
        "mimeType": .string("application/json"),
      ]),
      .object([
        "uri": .string("repopress://workspace/capabilities"),
        "name": .string("Headless Capabilities"),
        "description": .string("Enabled commands and write-permission status for this server."),
        "mimeType": .string("application/json"),
      ]),
    ]
  }

  private func toolDefinitions() -> [WorkbenchHeadlessJSON] {
    let specs:
      [(
        tool: String, command: String, description: String, write: Bool,
        schema: WorkbenchHeadlessJSON
      )] = [
        (
          "repopress_capabilities", "capabilities",
          "List supported local commands and whether writes are enabled.", false,
          objectSchema(properties: [:], required: [])
        ),
        (
          "repopress_workspace_describe", "workspace.describe",
          "Describe configured site profiles, total draft count, and current workspaceRevision.",
          false,
          objectSchema(properties: [:], required: [])
        ),
        (
          "repopress_articles_list", "articles.list",
          "List or search saved drafts by profileID or keyword without loading full Markdown bodies.",
          false,
          objectSchema(
            properties: [
              "profileID": stringProp("Optional site profile UUID."),
              "search": stringProp("Optional keyword filter across title and body."),
              "limit": intProp("Page size (1-100)."),
              "offset": intProp("Pagination offset."),
            ],
            required: []
          )
        ),
        (
          "repopress_articles_get", "articles.get",
          "Read one saved draft including bodyMarkdown, metadata, and current revision token.",
          false,
          objectSchema(
            properties: ["draftID": stringProp("Draft UUID.")],
            required: ["draftID"]
          )
        ),
        (
          "repopress_publish_preflight", "publish.preflight",
          "Run local content preflight checks on a draft (does not access remote repos or publish).",
          false,
          objectSchema(
            properties: ["draftID": stringProp("Draft UUID.")],
            required: ["draftID"]
          )
        ),
        (
          "repopress_rss_feeds", "rss.feeds",
          "List locally cached RSS subscriptions without triggering network refresh.",
          false,
          objectSchema(properties: [:], required: [])
        ),
        (
          "repopress_rss_articles", "rss.articles",
          "Search or list locally cached RSS articles without marking them read.",
          false,
          objectSchema(
            properties: [
              "feedID": stringProp("Optional feed UUID."),
              "search": stringProp("Optional keyword query."),
              "unreadOnly": boolProp("Only return unread entries."),
              "limit": intProp("Page size (1-100)."),
              "offset": intProp("Pagination offset."),
            ],
            required: []
          )
        ),
        (
          "repopress_rss_get", "rss.get",
          "Read one locally cached RSS article and any previously extracted fullText.",
          false,
          objectSchema(
            properties: ["articleID": stringProp("RSS article identifier.")],
            required: ["articleID"]
          )
        ),
        (
          "repopress_knowledge_search", "knowledge.search",
          "Search local Knowledge Library chunks using read-only lexical index.",
          false,
          objectSchema(
            properties: [
              "query": stringProp("Search query text."),
              "limit": intProp("Maximum results (1-50)."),
              "onlyRemoteAIAllowed": boolProp("Restrict to documents marked remote-AI allowed."),
            ],
            required: ["query"]
          )
        ),
        (
          "repopress_knowledge_get", "knowledge.get",
          "Read a Knowledge Library document's metadata and normalized text.",
          false,
          objectSchema(
            properties: ["documentID": stringProp("Knowledge document UUID.")],
            required: ["documentID"]
          )
        ),
        (
          "repopress_notes_list", "notes.list",
          "List or search local Knowledge Notes.",
          false,
          objectSchema(
            properties: [
              "search": stringProp("Optional keyword across title, tags, and markdown."),
              "includeArchived": boolProp("Include archived notes."),
              "limit": intProp("Page size (1-100)."),
              "offset": intProp("Pagination offset."),
            ],
            required: []
          )
        ),
        (
          "repopress_notes_get", "notes.get",
          "Read one local Knowledge Note including Markdown body and attachment metadata.",
          false,
          objectSchema(
            properties: ["noteID": stringProp("Knowledge note UUID.")],
            required: ["noteID"]
          )
        ),
        (
          "repopress_site_health", "site.health",
          "Compute local content health score, stale/orphan article counts, and top action items.",
          false,
          objectSchema(
            properties: ["profileID": stringProp("Site profile UUID.")],
            required: ["profileID"]
          )
        ),
        (
          "repopress_site_links", "site.links",
          "Inspect local internal backlinks, outgoing links, broken links, and orphan articles.",
          false,
          objectSchema(
            properties: [
              "profileID": stringProp("Site profile UUID."),
              "draftID": stringProp("Optional draft UUID for single-article backlink detail."),
            ],
            required: ["profileID"]
          )
        ),
        (
          "repopress_attachments_list", "attachments.list",
          "List managed attachments referenced by saved drafts.",
          false,
          objectSchema(
            properties: [
              "profileID": stringProp("Optional site profile UUID."),
              "draftID": stringProp("Optional draft UUID."),
              "limit": intProp("Page size (1-100)."),
              "offset": intProp("Pagination offset."),
            ],
            required: []
          )
        ),
        (
          "repopress_drafts_create", "drafts.create",
          "Create a local draft (requires --allow-writes, workspaceRevision, and closed GUI).",
          true,
          objectSchema(
            properties: [
              "draftID": stringProp("Caller-generated UUID."),
              "profileID": stringProp("Target site profile UUID."),
              "expectedWorkspaceRevision": stringProp("Current workspaceRevision token."),
              "title": stringProp("Non-empty draft title."),
              "bodyMarkdown": stringProp("Markdown body."),
              "summary": stringProp("Optional summary."),
              "slug": stringProp("Optional slug."),
              "general": boolProp("Create as general draft."),
            ],
            required: ["draftID", "profileID", "expectedWorkspaceRevision", "title"]
          )
        ),
        (
          "repopress_drafts_update", "drafts.update",
          "Update a local draft (requires --allow-writes, revision tokens, and closed GUI).",
          true,
          objectSchema(
            properties: [
              "draftID": stringProp("Draft UUID."),
              "expectedWorkspaceRevision": stringProp("Current workspaceRevision token."),
              "expectedRevision": stringProp("Current draft revision token."),
              "title": stringProp("Updated title."),
              "bodyMarkdown": stringProp("Updated Markdown body."),
              "summary": stringProp("Updated summary."),
              "slug": stringProp("Updated slug."),
            ],
            required: ["draftID", "expectedWorkspaceRevision", "expectedRevision"]
          )
        ),
        (
          "repopress_inbox_stage", "inbox.stage",
          "Stage a draft, note, or webURL into HeadlessInbox without blocking on GUI workspace lock (requires --allow-writes).",
          true,
          objectSchema(
            properties: [
              "kind": stringProp("One of: draft, note, webURL."),
              "title": stringProp("Item title."),
              "bodyMarkdown": stringProp("Markdown content."),
              "url": stringProp("HTTP(S) URL for webURL or source link."),
              "profileID": stringProp("Optional target site profile UUID."),
              "isPrivate": boolProp("Mark staged item as private."),
              "itemID": stringProp("Optional caller-generated UUID for idempotency."),
            ],
            required: ["kind"]
          )
        ),
      ]

    return
      specs
      .filter { allowsWrites || !$0.write }
      .map { spec in
        .object([
          "name": .string(spec.tool),
          "description": .string(spec.description),
          "inputSchema": spec.schema,
        ])
      }
  }

  private func resolveCommandName(forTool rawName: String) -> String? {
    if WorkbenchHeadlessService.commandNames.contains(rawName) {
      return rawName
    }
    let mapping: [String: String] = [
      "repopress_capabilities": "capabilities",
      "repopress_workspace_describe": "workspace.describe",
      "repopress_articles_list": "articles.list",
      "repopress_articles_get": "articles.get",
      "repopress_drafts_create": "drafts.create",
      "repopress_drafts_update": "drafts.update",
      "repopress_rss_feeds": "rss.feeds",
      "repopress_rss_articles": "rss.articles",
      "repopress_rss_get": "rss.get",
      "repopress_publish_preflight": "publish.preflight",
      "repopress_knowledge_search": "knowledge.search",
      "repopress_knowledge_get": "knowledge.get",
      "repopress_notes_list": "notes.list",
      "repopress_notes_get": "notes.get",
      "repopress_site_health": "site.health",
      "repopress_site_links": "site.links",
      "repopress_attachments_list": "attachments.list",
      "repopress_inbox_stage": "inbox.stage",
    ]
    return mapping[rawName]
  }

  private func objectSchema(
    properties: [String: WorkbenchHeadlessJSON],
    required: [String]
  ) -> WorkbenchHeadlessJSON {
    var schema: [String: WorkbenchHeadlessJSON] = [
      "type": .string("object"),
      "properties": .object(properties),
      "additionalProperties": .bool(false),
    ]
    if !required.isEmpty {
      schema["required"] = .array(required.map(WorkbenchHeadlessJSON.string))
    }
    return .object(schema)
  }

  private func stringProp(_ description: String) -> WorkbenchHeadlessJSON {
    .object(["type": .string("string"), "description": .string(description)])
  }

  private func intProp(_ description: String) -> WorkbenchHeadlessJSON {
    .object(["type": .string("integer"), "description": .string(description)])
  }

  private func boolProp(_ description: String) -> WorkbenchHeadlessJSON {
    .object(["type": .string("boolean"), "description": .string(description)])
  }

  private func isValidJSONRPCID(_ id: WorkbenchHeadlessJSON) -> Bool {
    switch id {
    case .string, .number, .null:
      return true
    case .object, .array, .bool:
      return false
    }
  }

  private func extractID(from json: WorkbenchHeadlessJSON) -> WorkbenchHeadlessJSON? {
    guard case .object(let dict) = json, let id = dict["id"], isValidJSONRPCID(id) else {
      return nil
    }
    return id
  }

  private func jsonRPCResult(id: WorkbenchHeadlessJSON, result: WorkbenchHeadlessJSON) -> Data {
    encodeFallback(
      .object([
        "jsonrpc": .string("2.0"),
        "id": id,
        "result": result,
      ])
    )
  }

  private func jsonRPCError(id: WorkbenchHeadlessJSON, code: Int, message: String) -> Data {
    encodeFallback(
      .object([
        "jsonrpc": .string("2.0"),
        "id": id,
        "error": .object([
          "code": .number(Double(code)),
          "message": .string(message),
        ]),
      ])
    )
  }

  private func encodeJSON(_ value: WorkbenchHeadlessJSON) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(value)
  }

  private func encodeFallback(_ value: WorkbenchHeadlessJSON) -> Data {
    do {
      return try encodeJSON(value)
    } catch {
      return Data(
        #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal serialization error"}}"#
          .utf8
      )
    }
  }
}
