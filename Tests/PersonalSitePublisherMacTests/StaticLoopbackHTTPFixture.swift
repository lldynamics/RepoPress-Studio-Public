import Foundation
import Network
import XCTest

func startStaticLoopbackHTTPServer(
  responseData: Data
) async throws -> (listener: NWListener, port: UInt16) {
  let parameters = NWParameters.tcp
  parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
  let listener = try NWListener(using: parameters)
  let queue = DispatchQueue(label: "RepoPress.Tests.StaticLoopbackHTTP")
  let readyStream = AsyncThrowingStream<Void, Error> { continuation in
    listener.stateUpdateHandler = { state in
      switch state {
      case .ready:
        continuation.yield(())
        continuation.finish()
      case .failed(let error):
        continuation.finish(throwing: error)
      case .cancelled:
        continuation.finish()
      default:
        break
      }
    }
  }
  listener.newConnectionHandler = { connection in
    connection.start(queue: queue)
    connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { _, _, _, _ in
      connection.send(
        content: responseData,
        completion: .contentProcessed { _ in
          connection.cancel()
        }
      )
    }
  }
  listener.start(queue: queue)
  for try await _ in readyStream {
    break
  }
  let port = try XCTUnwrap(listener.port?.rawValue)
  return (listener, port)
}
