import Foundation
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
class WorkbenchStoreRemotePublishingTestCase: XCTestCase, WorkbenchStoreRepositoryFixture {}

actor CountingRemoteRepositoryTransport: RemoteRepositoryHTTPTransport {
  private var requests: [URLRequest] = []
  private let failureCode: URLError.Code

  init(failureCode: URLError.Code = .badServerResponse) {
    self.failureCode = failureCode
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    requests.append(request)
    throw URLError(failureCode)
  }

  func requestCount() -> Int {
    requests.count
  }
}

actor SequencedWorkbenchRemoteRepositoryTransport: RemoteRepositoryHTTPTransport {
  private var responses: [WorkbenchRemoteRepositoryTransportResponse]
  private var requests: [URLRequest] = []
  private let inspectedLocalFileURL: URL?
  private var inspectedLocalFileContents: String?

  init(
    responses: [WorkbenchRemoteRepositoryTransportResponse],
    inspectedLocalFileURL: URL? = nil
  ) {
    self.responses = responses
    self.inspectedLocalFileURL = inspectedLocalFileURL
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    if requests.isEmpty, let inspectedLocalFileURL {
      inspectedLocalFileContents = try? String(
        contentsOf: inspectedLocalFileURL,
        encoding: .utf8
      )
    }
    requests.append(request)
    guard !responses.isEmpty else {
      XCTFail("Unexpected remote repository request: \(request.url?.absoluteString ?? "")")
      return (
        Data(),
        HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
      )
    }

    let response = responses.removeFirst()
    return (
      response.data,
      HTTPURLResponse(
        url: request.url!, statusCode: response.statusCode, httpVersion: nil,
        headerFields: response.headerFields)!
    )
  }

  func capturedRequests() -> [URLRequest] {
    requests
  }

  func replaceResponses(_ responses: [WorkbenchRemoteRepositoryTransportResponse]) {
    self.responses = responses
  }

  func inspectedLocalFileContentsAtFirstRequest() -> String? {
    inspectedLocalFileContents
  }
}

actor SuspendedWorkbenchRemoteRepositoryTransport: RemoteRepositoryHTTPTransport {
  private let response: WorkbenchRemoteRepositoryTransportResponse
  private var responseContinuation: CheckedContinuation<Void, Never>?
  private var requestWaiters: [CheckedContinuation<Void, Never>] = []
  private var requestArrived = false
  private var requests = 0
  private var shouldSuspendNextRequest = true

  init(response: WorkbenchRemoteRepositoryTransportResponse) {
    self.response = response
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    requests += 1
    requestArrived = true
    for waiter in requestWaiters {
      waiter.resume()
    }
    requestWaiters.removeAll()
    if shouldSuspendNextRequest {
      shouldSuspendNextRequest = false
      await withCheckedContinuation { continuation in
        responseContinuation = continuation
      }
    }
    return (
      response.data,
      HTTPURLResponse(
        url: request.url!, statusCode: response.statusCode, httpVersion: nil, headerFields: nil)!
    )
  }

  func waitUntilRequestArrives() async {
    guard !requestArrived else { return }
    await withCheckedContinuation { continuation in
      requestWaiters.append(continuation)
    }
  }

  func resume() {
    responseContinuation?.resume()
    responseContinuation = nil
  }

  func requestCount() -> Int {
    requests
  }
}

struct WorkbenchRemoteRepositoryTransportResponse {
  var statusCode: Int
  var data: Data
  var headerFields: [String: String]?
}

func workbenchRemoteResponse(
  statusCode: Int = 200,
  json: String,
  headerFields: [String: String]? = nil
) -> WorkbenchRemoteRepositoryTransportResponse {
  WorkbenchRemoteRepositoryTransportResponse(
    statusCode: statusCode,
    data: Data(json.utf8),
    headerFields: headerFields
  )
}

#if DEBUG
  actor RemoteImportTestGate {
    private var entered = false
    private var continuation: CheckedContinuation<Void, Never>?

    func waitUntilEntered() async {
      entered = true
      await withCheckedContinuation { continuation = $0 }
    }

    func hasEntered() -> Bool {
      entered
    }

    func release() {
      continuation?.resume()
      continuation = nil
    }
  }
#endif
