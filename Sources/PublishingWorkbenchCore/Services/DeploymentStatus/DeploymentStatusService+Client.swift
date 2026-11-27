import Foundation

extension DeploymentStatusService {

  func send<Response: Decodable>(_ request: URLRequest) async throws -> Response {
    let data = try await sendData(request)
    return try decoder.decode(Response.self, from: data)
  }

  /// Sends a bounded provider request when the response is a provider-specific
  /// event stream rather than a stable Codable envelope.
  func sendData(_ request: URLRequest) async throws -> Data {
    let (data, response) = try await transport.data(for: request)
    try BoundedHTTPResponseLoader.validate(
      data,
      response: response,
      maximumByteCount: URLSessionRemoteRepositoryHTTPTransport.maximumResponseByteCount
    )
    guard let httpResponse = response as? HTTPURLResponse else {
      throw DeploymentStatusError.invalidResponse
    }
    guard (200..<300).contains(httpResponse.statusCode) else {
      throw DeploymentStatusError.httpStatus(httpResponse.statusCode)
    }
    return data
  }

  func githubRequest(
    profile: SiteProfile,
    path: String,
    token: String,
    queryItems: [URLQueryItem]? = nil
  ) throws -> URLRequest {
    var request = try apiRequest(
      baseURL: githubAPIBaseURL(profile), path: path, queryItems: queryItems)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
    return request
  }

  func gitLabRequest(
    profile: SiteProfile,
    path: String,
    token: String,
    queryItems: [URLQueryItem]? = nil
  ) throws -> URLRequest {
    var request = try apiRequest(
      baseURL: gitLabAPIBaseURL(profile), path: path, queryItems: queryItems)
    request.setValue(token, forHTTPHeaderField: "PRIVATE-TOKEN")
    return request
  }

  func netlifyRequest(
    path: String,
    token: String,
    queryItems: [URLQueryItem]? = nil
  ) throws -> URLRequest {
    guard let baseURL = URL(string: "https://api.netlify.com") else {
      throw DeploymentStatusError.invalidURL("https://api.netlify.com")
    }
    var request = try apiRequest(
      baseURL: baseURL,
      path: path,
      queryItems: queryItems
    )
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return request
  }

  func vercelRequest(
    path: String,
    token: String,
    queryItems: [URLQueryItem]? = nil
  ) throws -> URLRequest {
    guard let baseURL = URL(string: "https://api.vercel.com") else {
      throw DeploymentStatusError.invalidURL("https://api.vercel.com")
    }
    var request = try apiRequest(
      baseURL: baseURL,
      path: path,
      queryItems: queryItems
    )
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return request
  }

  func cloudflareRequest(
    path: String,
    token: String,
    queryItems: [URLQueryItem]? = nil
  ) throws -> URLRequest {
    guard let baseURL = URL(string: "https://api.cloudflare.com") else {
      throw DeploymentStatusError.invalidURL("https://api.cloudflare.com")
    }
    var request = try apiRequest(
      baseURL: baseURL,
      path: path,
      queryItems: queryItems
    )
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return request
  }

  func apiRequest(baseURL: URL, path: String, queryItems: [URLQueryItem]?) throws -> URLRequest {
    let normalizedBase = baseURL.absoluteString.trimmingCharacters(
      in: CharacterSet(charactersIn: "/"))
    guard var components = URLComponents(string: normalizedBase + path) else {
      throw DeploymentStatusError.invalidURL(normalizedBase + path)
    }
    components.queryItems = queryItems
    guard let url = components.url else {
      throw DeploymentStatusError.invalidURL(normalizedBase + path)
    }
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    return request
  }

  func githubAPIBaseURL(_ profile: SiteProfile) throws -> URL {
    let baseURLText =
      profile.repositoryBaseURL.nilIfEmpty ?? RepositoryProvider.github.defaultBaseURL
    guard let url = URL(string: baseURLText), url.scheme != nil, url.host != nil else {
      throw DeploymentStatusError.invalidURL(baseURLText)
    }
    guard CredentialedEndpointPolicy.isSecureAPIBaseURL(url) else {
      throw DeploymentStatusError.insecureCredentialURL
    }
    return url
  }

  func gitLabAPIBaseURL(_ profile: SiteProfile) throws -> URL {
    let baseURLText =
      profile.repositoryBaseURL.nilIfEmpty ?? RepositoryProvider.gitlab.defaultBaseURL
    guard let url = URL(string: baseURLText), url.scheme != nil, url.host != nil else {
      throw DeploymentStatusError.invalidURL(baseURLText)
    }
    guard CredentialedEndpointPolicy.isSecureAPIBaseURL(url) else {
      throw DeploymentStatusError.insecureCredentialURL
    }
    if url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).hasSuffix("api/v4") {
      return url
    }
    return url.appendingPathComponent("api/v4")
  }
  func encodedPathComponent(_ value: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "/")
    if value == "." || value == ".." {
      allowed.remove(charactersIn: ".")
    }
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
  }

  func isValidPathSegment(_ value: String) -> Bool {
    !value.isEmpty && !value.contains("/") && value != "." && value != ".."
  }

  func isValidOwnerSegments(_ value: String) -> Bool {
    let trimmed = value.trimmedForPublishing
    let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    return !trimmed.isEmpty && segments.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  func gitLabPipelineLevel(_ status: String?) -> DeploymentStatusLevel {
    switch status?.lowercased() {
    case "success":
      return .success
    case "created", "waiting_for_resource", "preparing", "pending", "running":
      return .running
    case "failed", "canceled", "skipped":
      return .failed
    default:
      return .unknown
    }
  }

  func netlifyDeployLevel(_ state: String?) -> DeploymentStatusLevel {
    switch state?.lowercased() {
    case "ready", "current", "uploaded":
      return .success
    case "new", "pending_review", "accepted", "enqueued", "building", "uploading", "retrying":
      return .running
    case "error", "failed", "canceled", "cancelled":
      return .failed
    default:
      return .unknown
    }
  }

  func vercelDeploymentLevel(_ state: String?) -> DeploymentStatusLevel {
    switch state?.lowercased() {
    case "ready":
      return .success
    case "queued", "building", "initializing", "analyzing", "deploying", "pending":
      return .running
    case "error", "canceled", "cancelled":
      return .failed
    default:
      return .unknown
    }
  }

  func cloudflarePagesDeploymentLevel(_ status: String?) -> DeploymentStatusLevel {
    switch status?.lowercased() {
    case "success", "succeeded", "complete", "completed":
      return .success
    case "queued", "running", "active", "building", "deploying", "waiting":
      return .running
    case "failure", "failed", "error", "canceled", "cancelled":
      return .failed
    default:
      return .unknown
    }
  }

}
