import Foundation

struct GitLabProjectMetadata: Decodable {
  var pathWithNamespace: String?
  var defaultBranch: String?
  var permissions: Permissions?

  enum CodingKeys: String, CodingKey {
    case pathWithNamespace = "path_with_namespace"
    case defaultBranch = "default_branch"
    case permissions
  }

  struct Permissions: Decodable {
    var projectAccess: Access?
    var groupAccess: Access?

    enum CodingKeys: String, CodingKey {
      case projectAccess = "project_access"
      case groupAccess = "group_access"
    }
  }

  struct Access: Decodable {
    var accessLevel: Int

    enum CodingKeys: String, CodingKey {
      case accessLevel = "access_level"
    }
  }
}

struct GitLabGroupResponse: Decodable {
  var id: Int
  var fullPath: String?

  enum CodingKeys: String, CodingKey {
    case id
    case fullPath = "full_path"
  }
}

struct GitLabCreateProjectBody: Encodable {
  var name: String
  var path: String
  var description: String?
  var visibility: String
  var namespaceID: Int?
  var initializeWithReadme: Bool

  enum CodingKeys: String, CodingKey {
    case name
    case path
    case description
    case visibility
    case namespaceID = "namespace_id"
    case initializeWithReadme = "initialize_with_readme"
  }
}

struct GitLabCreatedProjectResponse: Decodable {
  var pathWithNamespace: String?
  var defaultBranch: String?
  var sshURL: String?
  var httpURL: String?
  var webURL: String?
  var visibility: String?

  enum CodingKeys: String, CodingKey {
    case pathWithNamespace = "path_with_namespace"
    case defaultBranch = "default_branch"
    case sshURL = "ssh_url_to_repo"
    case httpURL = "http_url_to_repo"
    case webURL = "web_url"
    case visibility
  }
}

struct GitLabCreateCommitBody: Encodable {
  var branch: String
  var commitMessage: String
  var startBranch: String?
  var actions: [GitLabCommitAction]

  enum CodingKeys: String, CodingKey {
    case branch
    case commitMessage = "commit_message"
    case startBranch = "start_branch"
    case actions
  }
}

struct GitLabRevertCommitBody: Encodable {
  var branch: String
}

struct GitLabCommitAction: Encodable {
  var action: String
  var filePath: String
  var content: String?
  var encoding: String?
  var lastCommitID: String?

  enum CodingKeys: String, CodingKey {
    case action
    case filePath = "file_path"
    case content
    case encoding
    case lastCommitID = "last_commit_id"
  }
}

struct GitLabFileRemoteState {
  var exists: Bool
  var lastCommitID: String?
  var content: Data?
}

struct GitLabFileResponse: Decodable {
  var lastCommitID: String?
  var content: String?
  var encoding: String?

  enum CodingKeys: String, CodingKey {
    case lastCommitID = "last_commit_id"
    case content
    case encoding
  }

  var decodedContent: Data? {
    guard let content else { return nil }
    if encoding?.lowercased() == "base64" {
      return Data(base64Encoded: content, options: .ignoreUnknownCharacters)
    }
    return Data(content.utf8)
  }
}

struct GitLabCommitResponse: Decodable {
  var id: String
}

struct GitLabCreateMergeRequestBody: Encodable {
  var sourceBranch: String
  var targetBranch: String
  var title: String
  var description: String
  var removeSourceBranch: Bool

  enum CodingKeys: String, CodingKey {
    case sourceBranch = "source_branch"
    case targetBranch = "target_branch"
    case title
    case description
    case removeSourceBranch = "remove_source_branch"
  }
}

struct GitLabBranchResponse: Decodable {
  struct Commit: Decodable { var id: String }
  var commit: Commit
}

struct GitLabMergeRequestStatusResponse: Decodable {
  var iid: Int
  var state: String
  var webURL: String
  var sourceBranch: String
  var targetBranch: String
  var headCommitSHA: String
  var mergeCommitSHA: String?
  var squashCommitSHA: String?

  enum CodingKeys: String, CodingKey {
    case iid
    case state
    case webURL = "web_url"
    case sourceBranch = "source_branch"
    case targetBranch = "target_branch"
    case headCommitSHA = "sha"
    case mergeCommitSHA = "merge_commit_sha"
    case squashCommitSHA = "squash_commit_sha"
  }
}

struct GitLabCloseMergeRequestBody: Encodable {
  var stateEvent: String

  enum CodingKeys: String, CodingKey {
    case stateEvent = "state_event"
  }
}

struct GitLabMergeRequestStateResponse: Decodable {
  var state: String?
  var webURL: String?

  enum CodingKeys: String, CodingKey {
    case state
    case webURL = "web_url"
  }
}
