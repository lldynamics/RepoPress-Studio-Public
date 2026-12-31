import Foundation
import XCTest

@testable import PublishingCoreSupport

final class CoreSupportBoundaryContractTests: XCTestCase {
  func testBoundedHTTPDiagnosticsHideAuthenticationAndTruncatedPrivateKeys() {
    let text =
      "Proxy-Authorization: Basic fake-value\nAuthorization: Token sample-value\n"
      + "-----BEGIN PRIVATE " + "KEY-----\nprivate-material" + String(repeating: "x", count: 12_000)
    let result = HTTPErrorResponseSanitizer.sanitize(text: text)
    for secret in ["fake-value", "sample-value", "private-material"] {
      XCTAssertFalse(result.contains(secret))
    }
    XCTAssertTrue(result.contains("已截断"))
  }

  func testCredentialRedirectRequiresMatchingSecureOriginIncludingEffectivePort() throws {
    let source = try url("https://EXAMPLE.com/api")
    XCTAssertTrue(
      CredentialedEndpointPolicy.isAllowedCredentialRedirect(
        from: source, to: try url("https://example.com:443/next?cursor=1")))
    for destination in [
      "https://other.example.com/next", "https://example.com:8443/next",
      "http://example.com/next", "https://user:secret@example.com/next",
    ] {
      XCTAssertFalse(
        CredentialedEndpointPolicy.isAllowedCredentialRedirect(
          from: source, to: try url(destination)), destination)
    }
    XCTAssertFalse(
      CredentialedEndpointPolicy.isAllowedCredentialRedirect(
        from: try url("http://example.com/api"), to: source))
  }

  func testSensitiveBodyRedirectAllowsOnlySameOriginSecureOrStrictLocalEndpoints() throws {
    for origin in ["https://example.com", "http://localhost", "http://127.0.0.1:8080"] {
      XCTAssertTrue(
        CredentialedEndpointPolicy.isAllowedSensitiveBodyRedirect(
          from: try url(origin + "/chat"), to: try url(origin + "/next")))
    }
    for pair in [
      ("http://localhost/chat", "http://localhost:8080/next"),
      ("http://127.0.0.1/chat", "http://127.0.0.2/next"),
      ("http://example.com/chat", "http://example.com/next"),
      ("https://example.com/chat", "https://elsewhere.example/next"),
      ("https://user@example.com/chat", "https://example.com/next"),
    ] {
      XCTAssertFalse(
        CredentialedEndpointPolicy.isAllowedSensitiveBodyRedirect(
          from: try url(pair.0), to: try url(pair.1)))
    }
  }

  func testXMLDeclarationDetectionCoversWideEncodingsWithAndWithoutByteOrderMarks() throws {
    let declaration = "<!DOCTYPE root [<!ENTITY item 'forbidden'>]><root>&item;</root>"
    let encodings: [(String.Encoding, [UInt8])] = [
      (.utf16LittleEndian, [0xFF, 0xFE]), (.utf16BigEndian, [0xFE, 0xFF]),
      (.utf32LittleEndian, [0xFF, 0xFE, 0x00, 0x00]),
      (.utf32BigEndian, [0x00, 0x00, 0xFE, 0xFF]),
    ]
    for (encoding, byteOrderMark) in encodings {
      let encoded = try XCTUnwrap(declaration.data(using: encoding))
      let padding = try XCTUnwrap(String(repeating: " ", count: 300).data(using: encoding))
      for data in [encoded, Data(byteOrderMark) + encoded, padding + encoded] {
        XCTAssertThrowsError(try UntrustedXMLParserGuard.validate(data: data, limits: limits)) {
          XCTAssertEqual($0 as? UntrustedXMLParserGuard.Failure, .forbiddenDeclaration)
        }
      }
    }
    XCTAssertNoThrow(try UntrustedXMLParserGuard.validate(data: Data(), limits: limits))
    XCTAssertNoThrow(try UntrustedXMLParserGuard.validate(data: Data("<r/>".utf8), limits: limits))
  }

  func testXMLBudgetsCountCommentsCDATAProcessingInstructionsAndAttributes() throws {
    let payloads = [
      "<r><!--123456--></r>", "<r><![CDATA[123456]]></r>",
      "<?probe 123456?><r/>", "<r value='123456'/>",
      "<r>123456</r>",
    ]
    let small = UntrustedXMLParserGuard.Limits(maximumCharacterCount: 5, maximumElementDepth: 3)
    for payload in payloads {
      XCTAssertThrowsError(
        try UntrustedXMLParserGuard.validate(data: Data(payload.utf8), limits: small)
      ) {
        XCTAssertEqual($0 as? UntrustedXMLParserGuard.Failure, .characterLimitExceeded, payload)
      }
    }
    XCTAssertThrowsError(
      try UntrustedXMLParserGuard.validate(
        data: Data("<a><b><c/></b></a>".utf8),
        limits: .init(maximumCharacterCount: 100, maximumElementDepth: 2)
      )
    ) {
      XCTAssertEqual($0 as? UntrustedXMLParserGuard.Failure, .elementDepthExceeded)
    }
    XCTAssertNoThrow(
      try UntrustedXMLParserGuard.validate(
        data: Data("<r>1</r>".utf8),
        limits: .init(maximumCharacterCount: 0, maximumElementDepth: 0)))
  }

  func testKeychainAvailabilitySerializationKeepsNormalizedFailureWithoutAccessingKeychain() throws
  {
    let updated = Date(timeIntervalSince1970: 1_700_000_000)
    let failed = KeychainTokenAvailability(
      hasToken: true, updatedAt: updated, accessFailureMessage: "  fixture access denied \n")
    let encoded = try JSONEncoder().encode(failed)
    let decoded = try JSONDecoder().decode(KeychainTokenAvailability.self, from: encoded)
    XCTAssertEqual(decoded, failed)
    XCTAssertFalse(decoded.hasToken)
    XCTAssertEqual(decoded.updatedAt, updated)
    XCTAssertEqual(decoded.accessFailureMessage, "fixture access denied")
    XCTAssertEqual(decoded.accessState, .accessFailed)
    let minimal = try JSONDecoder().decode(KeychainTokenAvailability.self, from: Data("{}".utf8))
    XCTAssertEqual(minimal.accessState, .missing)
    XCTAssertEqual(
      KeychainTokenAvailability(hasToken: true, accessFailureMessage: " \n").accessState, .available
    )
  }

  func testResponseLimitErrorsExposeBoundAndActionableDescriptions() throws {
    XCTAssertEqual(HTTPResponseLimitError.invalidLimit.maximumByteCount, 0)
    XCTAssertEqual(
      HTTPResponseLimitError.responseTooLarge(maximumByteCount: 42).maximumByteCount, 42)
    XCTAssertFalse(try XCTUnwrap(HTTPResponseLimitError.invalidLimit.errorDescription).isEmpty)
    XCTAssertTrue(
      try XCTUnwrap(HTTPResponseLimitError.responseTooLarge(maximumByteCount: 42).errorDescription)
        .contains("42"))
    let response = URLResponse(
      url: try url("https://example.com"), mimeType: nil,
      expectedContentLength: 0, textEncodingName: nil)
    XCTAssertThrowsError(
      try BoundedHTTPResponseLoader.validate(Data(), response: response, maximumByteCount: 0)
    ) {
      XCTAssertEqual($0 as? HTTPResponseLimitError, .invalidLimit)
    }
  }

  private var limits: UntrustedXMLParserGuard.Limits {
    .init(maximumCharacterCount: 100, maximumElementDepth: 8)
  }

  private func url(_ value: String) throws -> URL { try XCTUnwrap(URL(string: value)) }
}
