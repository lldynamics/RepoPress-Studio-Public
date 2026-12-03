import Foundation

extension RemoteRepositoryPublishService {
  func gitLabFileState(
    repository: RemoteRepository,
    path: String,
    ref: String,
    token: String
  ) async throws -> GitLabFileRemoteState {
    let request = gitLabRequest(
      repository: repository,
      method: "GET",
      path:
        "/projects/\(encodedPathComponent(repository.projectPath))/repository/files/\(encodedGitLabFilePath(path))",
      token: token,
      queryItems: [URLQueryItem(name: "ref", value: ref)]
    )
    let response = try await data(for: request)
    if response.statusCode == 404 {
      return GitLabFileRemoteState(exists: false, lastCommitID: nil, content: nil)
    }
    try validate(response)
    let file = try decoder.decode(GitLabFileResponse.self, from: response.data)
    return GitLabFileRemoteState(
      exists: true,
      lastCommitID: file.lastCommitID,
      content: file.decodedContent
    )
  }

  func gitLabBranchExists(
    repository: RemoteRepository,
    branch: String,
    token: String
  ) async throws -> Bool {
    let request = gitLabRequest(
      repository: repository,
      method: "GET",
      path:
        "/projects/\(encodedPathComponent(repository.projectPath))/repository/branches/\(encodedPathComponent(branch))",
      token: token
    )
    let response = try await data(for: request)
    if response.statusCode == 404 {
      return false
    }
    try validate(response)
    return true
  }

  func gitLabBranchSHA(
    repository: RemoteRepository,
    branch: String,
    token: String
  ) async throws -> String {
    let request = gitLabRequest(
      repository: repository,
      method: "GET",
      path:
        "/projects/\(encodedPathComponent(repository.projectPath))/repository/branches/\(encodedPathComponent(branch))",
      token: token
    )
    let response = try await data(for: request)
    try validate(response)
    return try decoder.decode(GitLabBranchResponse.self, from: response.data).commit.id
  }

  func gitLabExistingMergeRequestURL(
    repository: RemoteRepository,
    sourceBranch: String,
    targetBranch: String,
    token: String,
    includeClosed: Bool = false
  ) async throws -> String? {
    try await gitLabMergeRequests(
      repository: repository, sourceBranch: sourceBranch, targetBranch: targetBranch,
      token: token, includeClosed: includeClosed
    ).first?.webURL
  }

  func gitLabMergeRequests(
    repository: RemoteRepository,
    sourceBranch: String,
    targetBranch: String,
    token: String,
    includeClosed: Bool = false
  ) async throws -> [GitLabMergeRequestResponse] {
    let request = gitLabRequest(
      repository: repository,
      method: "GET",
      path: "/projects/\(encodedPathComponent(repository.projectPath))/merge_requests",
      token: token,
      queryItems: [
        URLQueryItem(name: "state", value: includeClosed ? "all" : "opened"),
        URLQueryItem(name: "source_branch", value: sourceBranch),
        URLQueryItem(name: "target_branch", value: targetBranch),
      ]
    )
    let response = try await data(for: request)
    try validate(response)
    return try decoder.decode([GitLabMergeRequestResponse].self, from: response.data)
  }

  private func encodedGitLabFilePath(_ path: String) -> String {
    encodedPathComponent(path).replacingOccurrences(of: ".", with: "%2E")
  }
}

struct GitLabMergeRequestResponse: Decodable {
  var iid: Int?
  var state: String?
  var webURL: String?
  var sha: String?

  enum CodingKeys: String, CodingKey {
    case iid
    case state
    case webURL = "web_url"
    case sha
  }
}
