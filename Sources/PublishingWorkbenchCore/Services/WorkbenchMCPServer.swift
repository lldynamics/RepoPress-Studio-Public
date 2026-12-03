import Foundation

/// Standard Model Context Protocol (MCP) JSON-RPC 2.0 stdio adapter layered
/// directly over `WorkbenchHeadlessService`. Preserves every local-only,
/// credential-free, revision-checked, `--allow-writes`, and `--allow-local-build` boundary.
public struct WorkbenchMCPServer: Sendable {
  public static let supportedProtocolVersions = ["2025-03-26", "2024-11-05"]
  public static let defaultProtocolVersion = "2025-03-26"
  public static let serverName = "repopress-studio"
  public static let serverVersion = "1.0.0"

  let headlessService: WorkbenchHeadlessService
  let allowsWrites: Bool
  let allowsLocalBuild: Bool

  public init(
    dataRootURL: URL,
    allowsWrites: Bool = false,
    allowsLocalBuild: Bool = false
  ) {
    self.init(
      headlessService: WorkbenchHeadlessService(
        dataRootURL: dataRootURL,
        allowsWrites: allowsWrites,
        allowsLocalBuild: allowsLocalBuild,
        excludesPrivateDrafts: true
      ),
      allowsWrites: allowsWrites,
      allowsLocalBuild: allowsLocalBuild
    )
  }

  init(
    headlessService: WorkbenchHeadlessService,
    allowsWrites: Bool,
    allowsLocalBuild: Bool = false
  ) {
    self.headlessService = headlessService
    self.allowsWrites = allowsWrites
    self.allowsLocalBuild = allowsLocalBuild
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
    guard let resolved = resolveResourceRequest(uri: uri) else {
      return jsonRPCError(id: id, code: -32602, message: "Unsupported resource uri: \(uri)")
    }
    let payload: Data
    do {
      payload = try encodeJSON(
        .object([
          "version": .number(1),
          "id": .string("mcp-resource-\(UUID().uuidString)"),
          "command": .string(resolved.command),
          "arguments": .object(resolved.arguments),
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

  func encodeJSON(_ value: WorkbenchHeadlessJSON) throws -> Data {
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
