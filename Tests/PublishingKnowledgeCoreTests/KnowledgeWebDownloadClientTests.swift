import Foundation
import Network
import XCTest
import os

@testable import PublishingKnowledgeCore

final class KnowledgeWebDownloadClientTests: XCTestCase {
  private final class TransportProbe: Sendable {
    private struct State: Sendable {
      var hosts: [String] = []
      var addresses: [[KnowledgeResolvedAddress]] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var transportedHosts: [String] { state.withLock { $0.hosts } }
    var transportedAddresses: [[KnowledgeResolvedAddress]] { state.withLock { $0.addresses } }

    func record(request: URLRequest, addresses: [KnowledgeResolvedAddress]) {
      state.withLock { current in
        current.hosts.append(request.url?.host ?? "")
        current.addresses.append(addresses)
      }
    }

    var callCount: Int {
      state.withLock { $0.hosts.count }
    }

    var lastAddresses: [KnowledgeResolvedAddress]? {
      state.withLock { $0.addresses.last }
    }
  }

  func testPolicyRejectsLoopbackPrivateLinkLocalAndDocumentationAddresses() throws {
    let blockedHosts = [
      "127.0.0.1",
      "10.0.0.8",
      "169.254.1.2",
      "172.20.0.1",
      "192.168.1.10",
      "192.0.2.3",
      "198.51.100.7",
      "203.0.113.9",
      "::1",
      "fe80::1",
      "fd00::1",
      "2001:db8::1",
    ]

    for host in blockedHosts {
      let renderedHost = host.contains(":") ? "[\(host)]" : host
      let url = try XCTUnwrap(URL(string: "https://\(renderedHost)/article"))
      XCTAssertThrowsError(
        try KnowledgeWebDownloadPolicy.validatedURL(url) { _ in
          XCTFail("数字地址不应触发 DNS 解析")
          return []
        },
        "Expected blocked address: \(host)"
      ) { error in
        guard case KnowledgeWebDownloadError.blockedAddress = error else {
          return XCTFail("应报告被阻止的地址，实际为：\(error)")
        }
      }
    }
  }

  func testPolicyRequiresEveryResolvedAddressToBePublic() throws {
    let url = try XCTUnwrap(URL(string: "https://reader.example/article"))
    let publicIPv4 = try XCTUnwrap(KnowledgeResolvedAddress(presentation: "8.8.8.8"))
    let publicIPv6 = try XCTUnwrap(KnowledgeResolvedAddress(presentation: "2606:4700:4700::1111"))
    let privateIPv4 = try XCTUnwrap(KnowledgeResolvedAddress(presentation: "10.0.0.4"))

    XCTAssertEqual(
      try KnowledgeWebDownloadPolicy.validatedURL(url) { _ in [publicIPv4, publicIPv6] },
      url
    )
    XCTAssertThrowsError(
      try KnowledgeWebDownloadPolicy.validatedURL(url) { _ in [publicIPv4, privateIPv4] }
    ) { error in
      guard case KnowledgeWebDownloadError.blockedAddress = error else {
        return XCTFail("公私地址混合解析必须整体拒绝，实际为：\(error)")
      }
    }
  }

  func testEveryRedirectDestinationIsValidatedBeforeTransport() async throws {
    let publicAddress = try XCTUnwrap(KnowledgeResolvedAddress(presentation: "1.1.1.1"))
    let privateAddress = try XCTUnwrap(KnowledgeResolvedAddress(presentation: "192.168.0.5"))
    let probe = TransportProbe()
    let client = KnowledgeWebDownloadClient(
      resolver: { host in
        host == "router.example" ? [privateAddress] : [publicAddress]
      },
      transport: { request, addresses, _ in
        probe.record(request: request, addresses: addresses)
        return KnowledgePinnedHTTPResponse(
          data: Data(),
          statusCode: 302,
          headerFields: ["location": "https://router.example/admin"]
        )
      }
    )

    do {
      _ = try await client.download(
        request: URLRequest(
          url: try XCTUnwrap(URL(string: "https://cdn.example/article"))
        ),
        maximumByteCount: 1_024
      )
      XCTFail("解析到私网的重定向不应进入第二次传输")
    } catch {
      guard case KnowledgeWebDownloadError.blockedAddress(let host) = error else {
        return XCTFail("应拒绝重定向的私网地址，实际为：\(error)")
      }
      XCTAssertEqual(host, "router.example")
    }
    XCTAssertEqual(probe.callCount, 1)
  }

  func testTransportReceivesExactlyThePrevalidatedAddress() async throws {
    let approvedAddress = try XCTUnwrap(
      KnowledgeResolvedAddress(presentation: "93.184.216.34")
    )
    let probe = TransportProbe()
    let client = KnowledgeWebDownloadClient(
      resolver: { _ in [approvedAddress] },
      transport: { request, addresses, _ in
        probe.record(request: request, addresses: addresses)
        return KnowledgePinnedHTTPResponse(
          data: Data("safe".utf8),
          statusCode: 200,
          headerFields: ["content-type": "text/html; charset=utf-8"]
        )
      }
    )

    let response = try await client.download(
      request: URLRequest(
        url: try XCTUnwrap(URL(string: "https://reader.example/article"))
      ),
      maximumByteCount: 1_024
    )
    XCTAssertEqual(String(decoding: response.data, as: UTF8.self), "safe")
    XCTAssertEqual(probe.lastAddresses, [approvedAddress])
  }

  func testPinnedHTTPParserEnforcesFramingAndBodyLimit() throws {
    let fixedResponse = Data(
      "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 4\r\n\r\nsafe".utf8
    )
    let fixed = try XCTUnwrap(
      KnowledgeHTTP1ResponseParser.response(
        from: fixedResponse,
        maximumBodyByteCount: 4,
        connectionIsComplete: false
      ))
    XCTAssertEqual(String(decoding: fixed.data, as: UTF8.self), "safe")

    let chunkedResponse = Data(
      "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nsafe\r\n0\r\n\r\n".utf8
    )
    let chunked = try XCTUnwrap(
      KnowledgeHTTP1ResponseParser.response(
        from: chunkedResponse,
        maximumBodyByteCount: 4,
        connectionIsComplete: false
      ))
    XCTAssertEqual(String(decoding: chunked.data, as: UTF8.self), "safe")

    XCTAssertThrowsError(
      try KnowledgeHTTP1ResponseParser.response(
        from: fixedResponse,
        maximumBodyByteCount: 3,
        connectionIsComplete: false
      )
    ) { error in
      guard case KnowledgeWebDownloadError.byteLimitExceeded(let limit) = error else {
        return XCTFail("应在读取正文前拒绝超限 Content-Length，实际为：\(error)")
      }
      XCTAssertEqual(limit, 3)
    }
  }

  func testStreamingResponseDeliversFragmentedChunksBeforeCompletion() throws {
    let events = OSAllocatedUnfairLock(initialState: [String]())
    var parser = KnowledgeHTTP1IncrementalResponseParser(
      maximumBodyByteCount: 4,
      stream: .init(
        head: { status, _ in events.withLock { $0.append(String(status)) } },
        body: { data in events.withLock { $0.append(String(decoding: data, as: UTF8.self)) } })
    )

    let first = Data(
      "HTTP/1.1 206 Partial Content\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nsa".utf8)
    XCTAssertNil(try parser.append(first, connectionIsComplete: false))
    XCTAssertEqual(events.withLock { $0 }, ["206", "sa"])
    let result = try XCTUnwrap(
      parser.append(Data("fe\r\n0\r\n\r\n".utf8), connectionIsComplete: true))
    XCTAssertEqual(events.withLock { $0 }, ["206", "sa", "fe"])
    XCTAssertTrue(result.data.isEmpty)
  }

  func testAudioStreamsPartialContentOverTheApprovedLoopbackConnection() async throws {
    let queue = DispatchQueue(label: "KnowledgeWebDownloadClientTests.audio")
    let listener = try makeLoopbackListener()
    defer { listener.cancel() }
    let readiness = listenerReadinessStream(for: listener)
    listener.newConnectionHandler = { connection in
      connection.start(queue: queue)
      connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { _, _, _, _ in
        let response =
          "HTTP/1.1 206 Partial Content\r\nContent-Type: audio/mpeg\r\n"
          + "Content-Range: bytes 0-3/4\r\nContent-Length: 4\r\n\r\ndata"
        connection.send(
          content: Data(response.utf8),
          completion: .contentProcessed { _ in
            connection.cancel()
          })
      }
    }
    listener.start(queue: queue)
    for try await _ in readiness { break }
    let port = try XCTUnwrap(listener.port?.rawValue)
    let url = try XCTUnwrap(URL(string: "http://localhost:\(port)/episode.mp3"))
    let loopback = try XCTUnwrap(KnowledgeResolvedAddress(presentation: "127.0.0.1"))
    let body = OSAllocatedUnfairLock(initialState: Data())
    var request = URLRequest(url: url, timeoutInterval: 3)
    request.setValue("bytes=0-3", forHTTPHeaderField: "Range")

    try await RSSNetworkHTTPClient.streamAudio(
      request, allowsPrivateNetworkAccess: true,
      resolver: { _ in [loopback] },
      onResponse: { response in
        XCTAssertEqual(response.statusCode, 206)
        XCTAssertEqual(response.url, url)
      },
      onData: { bytes in body.withLock { $0.append(bytes) } }
    )
    XCTAssertEqual(body.withLock { $0 }, Data("data".utf8))
  }

  func testUnexpectedContentEncodingIsRejected() async throws {
    let publicAddress = try XCTUnwrap(
      KnowledgeResolvedAddress(presentation: "93.184.216.34")
    )
    let client = KnowledgeWebDownloadClient(
      resolver: { _ in [publicAddress] },
      transport: { _, _, _ in
        KnowledgePinnedHTTPResponse(
          data: Data("compressed".utf8),
          statusCode: 200,
          headerFields: [
            "content-type": "text/html",
            "content-encoding": "gzip",
          ]
        )
      }
    )

    do {
      _ = try await client.download(
        request: URLRequest(
          url: try XCTUnwrap(URL(string: "https://reader.example/article"))
        ),
        maximumByteCount: 1_024
      )
      XCTFail("钦定传输不应接受未解码的压缩正文")
    } catch {
      guard case KnowledgeWebDownloadError.unsupportedContentEncoding("gzip") = error else {
        return XCTFail("应报告不支持的内容编码，实际为：\(error)")
      }
    }
  }

  func testCancelledBeforePinnedOperationStartDoesNotSendRequest() async throws {
    let listenerQueue = DispatchQueue(label: "KnowledgeWebDownloadClientTests.listener")
    let listener = try makeLoopbackListener()
    defer { listener.cancel() }
    let readyStream = listenerReadinessStream(for: listener)
    let (requestStream, requestContinuation) = AsyncStream<Void>.makeStream()
    listener.newConnectionHandler = { connection in
      requestContinuation.yield(())
      connection.cancel()
    }
    listener.start(queue: listenerQueue)
    for try await _ in readyStream {
      break
    }
    let port = try XCTUnwrap(listener.port?.rawValue)
    let address = try XCTUnwrap(
      KnowledgeResolvedAddress(presentation: "127.0.0.1")
    )
    let request = URLRequest(
      url: try XCTUnwrap(URL(string: "http://reader.example:\(port)/article"))
    )
    let (operationEntered, operationEnteredContinuation) = AsyncStream<Void>.makeStream()
    let releaseOperation = DispatchSemaphore(value: 0)
    let task = Task {
      defer { operationEnteredContinuation.finish() }
      return try await KnowledgePinnedHTTPSClient.fetch(
        request: request,
        addresses: [address],
        maximumByteCount: 1_024,
        testingBeforeOperationStart: {
          operationEnteredContinuation.yield(())
          releaseOperation.wait()
        }
      )
    }

    var operationEnteredIterator = operationEntered.makeAsyncIterator()
    guard await operationEnteredIterator.next() != nil else {
      _ = try await task.value
      return XCTFail("传输必须进入取消回归的启动钩子")
    }
    task.cancel()
    releaseOperation.signal()

    do {
      _ = try await task.value
      XCTFail("已取消的传输不应返回响应")
    } catch is CancellationError {
      // Expected cancellation path.
    } catch {
      XCTFail("应报告取消，实际为：\(error)")
    }
    listenerQueue.sync {}
    requestContinuation.finish()
    var requestWasAccepted = false
    for await _ in requestStream {
      requestWasAccepted = true
    }
    XCTAssertFalse(requestWasAccepted)
  }

  func testListenerReadinessPropagatesBindingFailure() async throws {
    let listener = try makeLoopbackListener()
    defer { listener.cancel() }
    let readyStream = listenerReadinessStream(for: listener)
    let expectedError = NWError.posix(.EPERM)
    listener.stateUpdateHandler?(.failed(expectedError))

    do {
      for try await _ in readyStream {
        XCTFail("监听失败不应报告就绪")
      }
      XCTFail("监听绑定失败必须传回错误")
    } catch let error as NWError {
      XCTAssertEqual(error, expectedError)
    } catch {
      XCTFail("应报告原始监听错误，实际为：\(error)")
    }
  }

  func testListenerReadinessPropagatesWaitingError() async throws {
    let listener = try makeLoopbackListener()
    defer { listener.cancel() }
    let readyStream = listenerReadinessStream(for: listener)
    let expectedError = NWError.posix(.ENETDOWN)
    listener.stateUpdateHandler?(.waiting(expectedError))

    do {
      for try await _ in readyStream {
        XCTFail("监听等待网络时不应报告就绪")
      }
      XCTFail("监听等待网络必须结束就绪等待并传回错误")
    } catch let error as NWError {
      XCTAssertEqual(error, expectedError)
    } catch {
      XCTFail("应报告原始监听错误，实际为：\(error)")
    }
  }

  func testListenerReadinessPropagatesCancellation() async throws {
    let listener = try makeLoopbackListener()
    defer { listener.cancel() }
    let readyStream = listenerReadinessStream(for: listener)
    listener.stateUpdateHandler?(.cancelled)

    do {
      for try await _ in readyStream {
        XCTFail("已取消的监听不应报告就绪")
      }
      XCTFail("监听取消必须结束就绪等待并传回错误")
    } catch is CancellationError {
      // Expected cancellation path.
    } catch {
      XCTFail("应报告监听取消，实际为：\(error)")
    }
  }

  func testResolvedAddressBlocksIPv6TransitionAndSpecialPurposeRanges() throws {
    let blockedAddresses = [
      "2001::1",
      "2001:0000:4136:e378:8000:63bf:3fff:fdd2",
      "2001:2::1",
      "2001:10::1",
      "2001:1f:ffff::1",
      "2001:20::1",
      "2001:2f:ffff::1",
      "2001:db8::1",
      "2002::1",
      "2002:c000:0204::1",
      "fc00::1",
      "::1",
    ]
    for addressString in blockedAddresses {
      let resolved = try XCTUnwrap(KnowledgeResolvedAddress(presentation: addressString))
      XCTAssertFalse(resolved.isPubliclyRoutable, "\(addressString) must be blocked")
    }

    let allowedAddresses = [
      "2001:4860:4860::8888",
      "2606:4700:4700::1111",
      "2001:3::1",
      "2001:30::1",
    ]
    for addressString in allowedAddresses {
      let resolved = try XCTUnwrap(KnowledgeResolvedAddress(presentation: addressString))
      XCTAssertTrue(resolved.isPubliclyRoutable, "\(addressString) should be publicly routable")
    }
  }

  func testIncrementalHTTPParserSupportsInterim1xxRejects101AndStreamsLinearly() throws {
    // 1. Interim 100 and 103 delivered piecemeal across byte chunks before final 200 chunked response
    var parser = KnowledgeHTTP1IncrementalResponseParser(maximumBodyByteCount: 1024)
    let rawStream =
      "HTTP/1.1 100 Continue\r\n\r\n"
      + "HTTP/1.1 103 Early Hints\r\nLink: </style.css>; rel=preload\r\n\r\n"
      + "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nX-Dup: a\r\nX-Dup: b\r\n\r\n"
      + "5;ext=1\r\nHello\r\n"
      + "6\r\n World\r\n"
      + "0\r\nX-Trailer: done\r\n\r\n"
    let streamBytes = Array(rawStream.utf8)
    var finalResponse: KnowledgePinnedHTTPResponse?
    for index in streamBytes.indices {
      let next = try parser.append(
        Data([streamBytes[index]]),
        connectionIsComplete: index == streamBytes.indices.last!
      )
      if let next {
        finalResponse = next
        break
      }
    }
    let response = try XCTUnwrap(finalResponse)
    XCTAssertEqual(response.statusCode, 200)
    XCTAssertEqual(response.data, Data("Hello World".utf8))
    XCTAssertEqual(response.headerFields["x-dup"], "a, b")
    XCTAssertEqual(parser.receivedWireByteCount, streamBytes.count)

    // 2. Empty-trailer chunked split right after "0\r\n" and incremental Content-Length / Connection-Close
    var emptyTrailerParser = KnowledgeHTTP1IncrementalResponseParser(maximumBodyByteCount: 1024)
    XCTAssertNil(
      try emptyTrailerParser.append(
        Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nhi\r\n0\r\n".utf8),
        connectionIsComplete: false
      )
    )
    let emptyTrailerResponse = try XCTUnwrap(
      try emptyTrailerParser.append(Data("\r\n".utf8), connectionIsComplete: false)
    )
    XCTAssertEqual(emptyTrailerResponse.data, Data("hi".utf8))

    var contentLengthParser = KnowledgeHTTP1IncrementalResponseParser(maximumBodyByteCount: 1024)
    XCTAssertNil(
      try contentLengthParser.append(
        Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nab".utf8),
        connectionIsComplete: false
      )
    )
    let contentLengthResponse = try XCTUnwrap(
      try contentLengthParser.append(Data("cde".utf8), connectionIsComplete: false)
    )
    XCTAssertEqual(contentLengthResponse.data, Data("abcde".utf8))

    var closeParser = KnowledgeHTTP1IncrementalResponseParser(maximumBodyByteCount: 1024)
    XCTAssertNil(
      try closeParser.append(Data("HTTP/1.1 200 OK\r\n\r\npart1".utf8), connectionIsComplete: false)
    )
    let closeResponse = try XCTUnwrap(
      try closeParser.append(Data("part2".utf8), connectionIsComplete: true)
    )
    XCTAssertEqual(closeResponse.data, Data("part1part2".utf8))

    // 3. Reject 101 Switching Protocols and >4 interim 1xx responses
    XCTAssertThrowsError(
      try KnowledgeHTTP1ResponseParser.response(
        from: Data("HTTP/1.1 101 Switching Protocols\r\n\r\n".utf8),
        maximumBodyByteCount: 1024,
        connectionIsComplete: false
      )
    )
    let tooMany1xx =
      String(repeating: "HTTP/1.1 100 Continue\r\n\r\n", count: 5)
      + "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"
    XCTAssertThrowsError(
      try KnowledgeHTTP1ResponseParser.response(
        from: Data(tooMany1xx.utf8),
        maximumBodyByteCount: 1024,
        connectionIsComplete: true
      )
    )

    // 4. Error branches for headers, chunked, content-length, connection-close
    let invalidSamples = [
      Data("HTTP/1.1 200 OK".utf8),
      Data((String(repeating: "X-A: b\r\n", count: 9000) + "\r\n").utf8),
      Data("HTTP/2 200 OK\r\n\r\n".utf8),
      Data("HTTP/1.1 200 OK\r\n folded: 1\r\n\r\n".utf8),
      Data("HTTP/1.1 200 OK\r\nBad Header: 1\r\n\r\n".utf8),
      Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\n\r\n".utf8),
      Data("HTTP/1.1 200 OK\r\nContent-Length: abc\r\n\r\n".utf8),
      Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nab".utf8),
      Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n".utf8),
      Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n".utf8),
      Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhi".utf8),
      Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nhiXY".utf8),
      Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n0\r\nX-Trailer: a".utf8),
    ]
    for sample in invalidSamples {
      XCTAssertThrowsError(
        try KnowledgeHTTP1ResponseParser.response(
          from: sample,
          maximumBodyByteCount: 64,
          connectionIsComplete: true
        )
      )
    }

    let overflowSamples = [
      Data("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n".utf8),
      Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n80\r\n".utf8),
      Data("HTTP/1.1 200 OK\r\n\r\n".utf8 + Data(repeating: 65, count: 65)),
    ]
    for sample in overflowSamples {
      XCTAssertThrowsError(
        try KnowledgeHTTP1ResponseParser.response(
          from: sample,
          maximumBodyByteCount: 64,
          connectionIsComplete: true
        )
      )
    }

    let redirect = try XCTUnwrap(
      try KnowledgeHTTP1ResponseParser.response(
        from: Data("HTTP/1.1 302 Found\r\nLocation: https://example.com\r\n\r\n".utf8),
        maximumBodyByteCount: 64,
        connectionIsComplete: false
      )
    )
    XCTAssertEqual(redirect.statusCode, 302)
  }

}

private func makeLoopbackListener() throws -> NWListener {
  let parameters = NWParameters.tcp
  parameters.requiredLocalEndpoint = .hostPort(
    host: NWEndpoint.Host("127.0.0.1"),
    port: .any
  )
  return try NWListener(using: parameters)
}

private func listenerReadinessStream(
  for listener: NWListener
) -> AsyncThrowingStream<Void, Error> {
  let (stream, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
  listener.stateUpdateHandler = { state in
    switch state {
    case .ready:
      continuation.yield(())
      continuation.finish()
    case .waiting(let error), .failed(let error):
      continuation.finish(throwing: error)
    case .cancelled:
      continuation.finish(throwing: CancellationError())
    default:
      break
    }
  }
  return stream
}

extension KnowledgeWebDownloadClientTests {
  func testTransportReportsTruncatedResponseAfterRequestWasSent() async throws {
    let listener = try makeLoopbackListener()
    defer { listener.cancel() }
    let ready = listenerReadinessStream(for: listener)
    let queue = DispatchQueue(label: "KnowledgeWebDownloadClientTests.shortResponse")
    listener.newConnectionHandler = { connection in
      connection.start(queue: queue)
      connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
        let shortResponse = Data("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc".utf8)
        connection.send(
          content: shortResponse, contentContext: .finalMessage, isComplete: true,
          completion: .contentProcessed { _ in connection.cancel() })
      }
    }
    listener.start(queue: queue)
    for try await _ in ready { break }
    let port = try XCTUnwrap(listener.port?.rawValue)
    let url = try XCTUnwrap(URL(string: "http://localhost:\(port)/article"))
    do {
      _ = try await KnowledgePinnedHTTPSClient.fetch(
        request: URLRequest(url: url, timeoutInterval: 3),
        addresses: [.ipv4([127, 0, 0, 1])], maximumByteCount: 1024)
      XCTFail("Incomplete responses must never be accepted as articles")
    } catch let error as KnowledgeWebDownloadError {
      guard case .invalidResponse = error else { return XCTFail("Unexpected error: \(error)") }
    }
  }
}
