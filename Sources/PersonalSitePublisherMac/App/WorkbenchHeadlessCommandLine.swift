import Darwin
import Foundation
import PublishingWorkbenchCore
import SwiftUI

@main
enum RepoPressEntryPoint {
  @MainActor
  static func main() {
    if CommandLine.arguments.contains("--headless") || CommandLine.arguments.contains("--mcp") {
      _ = Darwin.signal(SIGPIPE, SIG_IGN)
      Darwin.exit(
        WorkbenchHeadlessCommandLine.run(arguments: Array(CommandLine.arguments.dropFirst())))
    }
    PersonalSitePublisherMacApp.main()
  }
}

/// JSON Lines (`--headless`) or MCP JSON-RPC 2.0 (`--mcp`) on stdin/stdout.
/// Diagnostics and usage go to stderr; no GUI or user-default persistence is
/// initialized along this entry path.
enum WorkbenchHeadlessCommandLine {
  static let usage = """
    Usage:
      PersonalSitePublisherMac --headless --data-root /absolute/RepoPressData [--allow-writes] [--allow-local-build] [--exclude-private]
      PersonalSitePublisherMac --mcp --data-root /absolute/RepoPressData [--allow-writes] [--allow-local-build] [--exclude-private]
    --headless: One JSON request per line on stdin; one JSON response per line on stdout.
      Request: {"version":1,"id":"1","command":"capabilities","arguments":{}}
      Exit: 0 = every request succeeded; 1 = a request failed; 2 = usage or I/O error.
    --mcp: Standard MCP JSON-RPC 2.0 server over stdio (newline-delimited JSON); private drafts are always excluded.
    Writes require --allow-writes; exclusive writes require current revision tokens and a closed GUI workspace, while inbox.stage is non-blocking.
    Local SSG build checks require --allow-local-build and run inside an isolated temporary snapshot.
    """

  enum Mode: Equatable {
    case headless
    case mcp
  }

  static func run(
    arguments: [String], input: FileHandle = .standardInput,
    output: FileHandle = .standardOutput, diagnostics: FileHandle = .standardError
  ) -> Int32 {
    do {
      let options = try parse(arguments)
      if options.help {
        try diagnostics.write(contentsOf: Data((usage + "\n").utf8))
        return 0
      }
      guard let root = options.root else { throw CommandLineError.usage }
      if options.mode == .mcp {
        return try runMCP(
          root: root,
          writes: options.writes,
          localBuild: options.localBuild,
          input: input,
          output: output
        )
      }
      let service = WorkbenchHeadlessService(
        dataRootURL: root,
        allowsWrites: options.writes,
        allowsLocalBuild: options.localBuild,
        excludesPrivateDrafts: options.excludePrivate
      )
      var line = Data()
      var oversized = false
      var failed = false
      func respond() throws {
        let response: Data
        if oversized {
          response = Data(
            #"{"version":1,"id":null,"ok":false,"error":{"code":"request_too_large","message":"Request exceeds 2 MiB."}}"#
              .utf8)
        } else {
          response = service.respond(to: line)
        }
        // Read only the envelope boolean; product data may itself contain "ok".
        let envelope = try JSONDecoder().decode(ResponseStatus.self, from: response)
        failed = failed || !envelope.ok
        try output.write(contentsOf: response + Data([0x0A]))
        line.removeAll(keepingCapacity: true)
        oversized = false
      }
      while let chunk = try readAvailableChunk(from: input) {
        for byte in chunk {
          if byte == 0x0A {
            try respond()
          } else if !oversized {
            if line.count < WorkbenchHeadlessService.maximumRequestBytes {
              line.append(byte)
            } else {
              line.removeAll(keepingCapacity: true)
              oversized = true
            }
          }
        }
      }
      if !line.isEmpty || oversized { try respond() }
      return failed ? 1 : 0
    } catch {
      do {
        try diagnostics.write(contentsOf: Data((usage + "\n").utf8))
      } catch {
        // The diagnostic pipe may already be closed.
      }
      return 2
    }
  }

  private static func runMCP(
    root: URL,
    writes: Bool,
    localBuild: Bool,
    input: FileHandle,
    output: FileHandle
  ) throws -> Int32 {
    let server = WorkbenchMCPServer(
      dataRootURL: root,
      allowsWrites: writes,
      allowsLocalBuild: localBuild
    )
    var line = Data()
    var oversized = false
    func respond() throws {
      let trimmed = line.drop { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
      if !oversized && trimmed.isEmpty {
        line.removeAll(keepingCapacity: true)
        return
      }
      let response: Data?
      if oversized {
        response = Data(
          #"{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"Request exceeds 2 MiB."}}"#
            .utf8)
      } else {
        response = server.handleMessage(Data(trimmed))
      }
      if let response {
        try output.write(contentsOf: response + Data([0x0A]))
      }
      line.removeAll(keepingCapacity: true)
      oversized = false
    }
    while let chunk = try readAvailableChunk(from: input) {
      for byte in chunk {
        if byte == 0x0A {
          try respond()
        } else if !oversized {
          if line.count < WorkbenchHeadlessService.maximumRequestBytes {
            line.append(byte)
          } else {
            line.removeAll(keepingCapacity: true)
            oversized = true
          }
        }
      }
    }
    if !line.isEmpty || oversized { try respond() }
    return 0
  }

  private static func readAvailableChunk(from input: FileHandle) throws -> Data? {
    // FileHandle.read(upToCount:) can wait for the entire count or EOF on a
    // pipe. A protocol client keeps stdin open while awaiting each response.
    var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
    while true {
      let count = buffer.withUnsafeMutableBytes {
        Darwin.read(input.fileDescriptor, $0.baseAddress, $0.count)
      }
      if count > 0 { return Data(buffer.prefix(count)) }
      if count == 0 { return nil }
      if errno != EINTR { throw CommandLineError.inputOutput }
    }
  }

  struct Options: Equatable {
    var mode: Mode = .headless
    var root: URL?
    var writes = false
    var localBuild = false
    var excludePrivate = false
    var help = false
  }

  static func parse(_ arguments: [String]) throws -> Options {
    var options = Options()
    var index = 0
    var sawMode = false
    while index < arguments.count {
      switch arguments[index] {
      case "--headless" where !sawMode:
        sawMode = true
        options.mode = .headless
      case "--mcp" where !sawMode:
        sawMode = true
        options.mode = .mcp
      case "--allow-writes" where !options.writes: options.writes = true
      case "--allow-local-build" where !options.localBuild: options.localBuild = true
      case "--exclude-private" where !options.excludePrivate: options.excludePrivate = true
      case "--help" where !options.help: options.help = true
      case "--data-root" where options.root == nil:
        index += 1
        guard index < arguments.count, arguments[index].hasPrefix("/") else {
          throw CommandLineError.usage
        }
        options.root = URL(fileURLWithPath: arguments[index], isDirectory: true)
      default: throw CommandLineError.usage
      }
      index += 1
    }
    guard sawMode, options.help || options.root != nil else { throw CommandLineError.usage }
    return options
  }

  private struct ResponseStatus: Decodable { let ok: Bool }
  private enum CommandLineError: Error { case usage, inputOutput }
}
