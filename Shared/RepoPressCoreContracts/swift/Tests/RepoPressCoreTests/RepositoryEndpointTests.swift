import Foundation
import RepoPressCore
import XCTest

final class RepositoryEndpointTests: XCTestCase {
  func testEnterpriseBasePathAndEncodedRequestPathArePreserved() throws {
    let endpoint = try RepositoryEndpoint.validated(
      baseURL: "https://github.example.test/api/v3"
    )

    let url = try endpoint.url(
      path: "/repos/owner/repo/contents/docs%2Findex.md",
      queryItems: [URLQueryItem(name: "ref", value: "main")]
    )

    XCTAssertEqual(
      url.absoluteString,
      "https://github.example.test/api/v3/repos/owner/repo/contents/docs%2Findex.md?ref=main"
    )
  }

  func testEndpointRejectsCredentialsAndInsecureTransport() {
    XCTAssertThrowsError(try RepositoryEndpoint.validated(baseURL: "http://example.test/api"))
    XCTAssertThrowsError(try RepositoryEndpoint.validated(baseURL: "https://user@example.test/api"))
  }

  func testMalformedPercentEscapesThrowInvalidURL() {
    for path in ["%", "%0", "%GG", "%2G", "%G0", "%/", "%é", "repos/%2F/end%", "%00%"] {
      XCTAssertThrowsError(try RepositoryEndpoint.github.url(path: path), path) { error in
        XCTAssertEqual(error as? RepositoryEndpointError, .invalidURL, path)
      }
    }
  }

  func testUnencodedPathCharactersThrowInvalidURL() {
    let characters = [
      " ", "\t", "\n", "\r", "\0", "\u{7F}", "?", "#", "\\", "[", "]", "<", ">", "{", "}", "^", "`",
      "|", "文件",
    ]
    for character in characters {
      let path = "repos/\(character)/contents"
      XCTAssertThrowsError(try RepositoryEndpoint.github.url(path: path), path.debugDescription) {
        error in
        XCTAssertEqual(error as? RepositoryEndpointError, .invalidURL, path.debugDescription)
      }
    }
  }

  func testAllLegalLiteralPathCharactersArePreserved() throws {
    let path = "AZaz09-._~!$&'()*+,;=:@/segment"
    XCTAssertEqual(
      try RepositoryEndpoint.github.url(path: path).absoluteString,
      "https://api.github.com/" + path
    )
  }

  func testEveryEncodedByteAndEscapeCaseArePreserved() throws {
    let uppercase = (0...255).map { String(format: "%%%02X", $0) }.joined()
    let lowercase = uppercase.lowercased()
    for path in [uppercase, lowercase, "docs%2Findex%2f.md/%25/%252F/%E4%B8%AD"] {
      XCTAssertEqual(
        try RepositoryEndpoint.github.url(path: path).absoluteString,
        "https://api.github.com/" + path
      )
    }
  }

  func testEncodedBasePathSlashJoiningAndQueryItemsRemainIntact() throws {
    let endpoint = try RepositoryEndpoint.validated(baseURL: "https://example.test/api%2fv3/")
    let query = [
      URLQueryItem(name: "flag", value: nil), URLQueryItem(name: "ref", value: "a/b ?#%"),
    ]
    for path in ["", "/", "///"] {
      XCTAssertEqual(try endpoint.url(path: path).absoluteString, "https://example.test/api%2fv3")
    }
    XCTAssertEqual(
      try endpoint.url(path: "///repos//docs%2Findex.md///", queryItems: query).absoluteString,
      "https://example.test/api%2fv3/repos//docs%2Findex.md?flag&ref=a/b%20?%23%25"
    )
  }

  func testDirectInitializerUsesTheSameEncodedPathValidation() throws {
    let endpoint = RepositoryEndpoint(
      baseURL: try XCTUnwrap(URL(string: "https://example.test/api")))
    XCTAssertThrowsError(try endpoint.url(path: "repos/%")) { error in
      XCTAssertEqual(error as? RepositoryEndpointError, .invalidURL)
    }
    XCTAssertEqual(try endpoint.url(path: "%FF").absoluteString, "https://example.test/api/%FF")
  }

  func testPathTraversalDotAndEncodedSlashSegmentsThrowInvalidURL() {
    let traversalPaths = [
      ".",
      "..",
      "repos/./contents",
      "repos/../secrets",
      "repos/%2e/contents",
      "repos/%2E%2E/secrets",
      "repos/.%2e/secrets",
      "repos/%2e%2e%2fsecrets",
      "repos/a%2f..%2fb",
      "repos/%2f.%2fcontents",
    ]
    for path in traversalPaths {
      XCTAssertThrowsError(try RepositoryEndpoint.github.url(path: path), path) { error in
        XCTAssertEqual(error as? RepositoryEndpointError, .invalidURL, path)
      }
    }

    for baseURL in [
      "https://example.test/api/..",
      "https://example.test/api/%2e",
      "https://example.test/api/%2e%2e%2fother",
    ] {
      XCTAssertThrowsError(try RepositoryEndpoint.validated(baseURL: baseURL), baseURL) { error in
        XCTAssertEqual(error as? RepositoryEndpointError, .invalidURL, baseURL)
      }
    }
  }

  func testAuthenticationAppliesProviderSpecificHeaders() throws {
    var githubRequest = URLRequest(url: URL(string: "https://api.github.com/user")!)
    RepositoryAuthentication.githubBearer("secret").apply(to: &githubRequest)
    XCTAssertEqual(githubRequest.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
    XCTAssertEqual(githubRequest.value(forHTTPHeaderField: "User-Agent"), "RepoPress")

    var gitLabRequest = URLRequest(url: URL(string: "https://gitlab.example.test/api/v4/user")!)
    RepositoryAuthentication.gitLabPrivateToken("secret").apply(to: &gitLabRequest)
    XCTAssertEqual(gitLabRequest.value(forHTTPHeaderField: "PRIVATE-TOKEN"), "secret")
    XCTAssertNil(gitLabRequest.value(forHTTPHeaderField: "Authorization"))
  }
}
