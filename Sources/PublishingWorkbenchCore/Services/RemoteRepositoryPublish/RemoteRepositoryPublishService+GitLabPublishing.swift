import Foundation

// MARK: - GitLab publishing
extension RemoteRepositoryPublishService {
  static func gitLabMarkdown(_ bytes: Data, path: String) throws -> String {
    guard let text = String(data: bytes, encoding: .utf8) else {
      throw RemoteRepositoryPublishError.invalidSourceFile(
        path: path, reason: CoreL10n.text("文件不是有效的 UTF-8 文本。"))
    }
    return text
  }

  func publishToGitLab(
    package: PublishPackage,
    repository: RemoteRepository,
    mode: RemoteRepositoryPublishMode,
    token: String,
    onProgress: (@Sendable (RemoteRepositoryPublishProgress) -> Void)? = nil
  ) async throws -> RemoteRepositoryPublishResult {
    let targetBranch = repository.branch
    let usesDedicatedBranch = mode.usesDedicatedBranch
    let createsReview = mode.createsReview
    let branchName: String =
      switch mode {
      case .directCommit:
        targetBranch
      case .reviewRequest:
        package.reviewBranchName
      case .previewBranch:
        package.draftPreviewBranchName
      }
    let reviewDraft = RemoteReviewDraftBuilder().build(
      package: package, profile: repository.profile)
    onProgress?(
      .init(
        stage: .validatingTarget,
        progress: 0.12,
        message: CoreL10n.text("检查目标分支"),
        detail: targetBranch
      )
    )
    let reviewBranchExists =
      usesDedicatedBranch
      ? try await {
        onProgress?(
          .init(
            stage: .creatingBranch,
            progress: 0.18,
            message: mode == .previewBranch
              ? CoreL10n.text("处理草稿预览分支")
              : CoreL10n.text("处理 PR/MR 分支"),
            detail: branchName
          )
        )
        return try await gitLabBranchExists(
          repository: repository, branch: branchName, token: token)
      }()
      : false
    let baseBranchForInspection =
      usesDedicatedBranch && reviewBranchExists ? branchName : targetBranch
    let baseCommitSHA = try await gitLabBranchSHA(
      repository: repository,
      branch: baseBranchForInspection,
      token: token
    )
    guard baseCommitSHA.trimmedForPublishing.nilIfEmpty != nil else {
      throw RemoteRepositoryPublishError.invalidResponse
    }
    let previewBaseCommitSHA: String? = mode == .previewBranch ? baseCommitSHA : nil
    let existenceRef = baseCommitSHA

    var actions: [GitLabCommitAction] = []
    var changedPaths: [String] = []
    let totalFiles = max(1, package.files.count)
    let fileByteSizes = uploadByteSizes(for: package)
    let totalSourceByteCount = totalUploadByteCount(for: package)
    var completedUploadByteCount: Int64 = 0
    var remoteVersionsByPath: [String: String] = [:]
    var reviewPendingPaths: [String] = []
    for (index, file) in package.files.enumerated() {
      onProgress?(
        .init(
          stage: .uploadingFiles,
          progress: uploadProgressValue(
            completedByteCount: completedUploadByteCount,
            totalByteCount: totalSourceByteCount,
            stageStart: 0.2,
            stageEnd: 0.85,
            fallback: 0.2 + 0.65 * (Double(index) / Double(totalFiles))
          ),
          message: uploadProgressMessage(for: file, fallback: CoreL10n.text("构建提交")),
          detail: CoreL10n.format("第 %@/%@ 个文件", String(index + 1), String(package.files.count)),
          filePath: file.repositoryPath,
          completedByteCount: completedUploadByteCount,
          totalByteCount: totalSourceByteCount
        )
      )
      let remoteState = try await gitLabFileState(
        repository: repository,
        path: file.repositoryPath,
        ref: existenceRef,
        token: token
      )
      let content = file.operation == .upsert ? try contentData(for: file) : nil
      let isAlreadyPublished =
        file.operation == .upsert
        && remoteState.exists
        && content == remoteState.content
      let isVerifiedLegacyDelete =
        file.operation == .delete
        && gitLabLegacyDeleteContentMatches(file: file, remoteContent: remoteState.content)
      let isIdempotentMissingDelete = file.operation == .delete && !remoteState.exists
      let validatesExpectedVersion = mode == .directCommit
      if validatesExpectedVersion
        && !isAlreadyPublished
        && !isVerifiedLegacyDelete
        && !isIdempotentMissingDelete
      {
        try validateExpectedRemoteVersion(
          path: file.repositoryPath,
          expected: file.expectedRemoteSHA,
          actual: remoteState.lastCommitID
        )
      }

      if file.operation == .delete {
        if createsReview, remoteState.exists {
          reviewPendingPaths.append(file.repositoryPath)
        }
        if remoteState.exists {
          actions.append(
            GitLabCommitAction(
              action: "delete",
              filePath: file.repositoryPath,
              content: nil,
              encoding: nil,
              lastCommitID: remoteState.lastCommitID
            )
          )
          changedPaths.append(file.repositoryPath)
        }
      } else if !isAlreadyPublished {
        let data = try unwrapContentData(content, for: file)
        if remoteState.content != data {
          actions.append(
            GitLabCommitAction(
              action: remoteState.exists ? "update" : "create",
              filePath: file.repositoryPath,
              content: file.kind == .markdown
                ? try Self.gitLabMarkdown(data, path: file.repositoryPath)
                : data.base64EncodedString(),
              encoding: file.kind == .markdown ? nil : "base64",
              lastCommitID: remoteState.lastCommitID
            )
          )
          changedPaths.append(file.repositoryPath)
        }
      } else if let lastCommitID = remoteState.lastCommitID {
        remoteVersionsByPath[file.repositoryPath.normalizedRelativePath()] = lastCommitID
      }

      completedUploadByteCount += fileByteSizes[index]
      onProgress?(
        .init(
          stage: .uploadingFiles,
          progress: uploadProgressValue(
            completedByteCount: completedUploadByteCount,
            totalByteCount: totalSourceByteCount,
            stageStart: 0.2,
            stageEnd: 0.85,
            fallback: 0.2 + 0.65 * (Double(index + 1) / Double(totalFiles))
          ),
          message: uploadProgressMessage(for: file, fallback: CoreL10n.text("构建提交")),
          detail: CoreL10n.format("已处理第 %@/%@ 个文件", String(index + 1), String(package.files.count)),
          filePath: file.repositoryPath,
          completedByteCount: completedUploadByteCount,
          totalByteCount: totalSourceByteCount
        )
      )
    }

    guard !actions.isEmpty else {
      let previewHeadSHA: String?
      if let previewBaseCommitSHA {
        previewHeadSHA = try await confirmGitLabNoOpPreviewBranch(
          repository: repository, branch: branchName, baseCommitSHA: previewBaseCommitSHA,
          alreadyExists: reviewBranchExists, token: token)
      } else {
        previewHeadSHA = nil
      }
      var existingReviewURL: String?
      if createsReview && reviewBranchExists {
        existingReviewURL = try await gitLabExistingMergeRequestURL(
          repository: repository,
          sourceBranch: branchName,
          targetBranch: targetBranch,
          token: token
        )
        if existingReviewURL == nil {
          let mergeRequest: GitLabMergeRequestResponse = try await send(
            gitLabRequest(
              repository: repository,
              method: "POST",
              path: "/projects/\(encodedPathComponent(repository.projectPath))/merge_requests",
              token: token,
              body: GitLabCreateMergeRequestBody(
                sourceBranch: branchName,
                targetBranch: targetBranch,
                title: reviewDraft.title,
                description: reviewDraft.body,
                removeSourceBranch: false
              )
            )
          )
          existingReviewURL = mergeRequest.webURL
        }
      }
      let existingReviewHeadSHA =
        existingReviewURL == nil
        ? nil
        : try await gitLabBranchSHA(
          repository: repository, branch: branchName, token: token
        )
      return RemoteRepositoryPublishResult(
        provider: .gitlab,
        repositoryName: repository.displayName,
        apiBaseURL: normalizedAPIBaseURLString(repository.apiBaseURL),
        mode: mode,
        branchName: branchName,
        targetBranch: targetBranch,
        changedPaths: [],
        commitSHA: previewHeadSHA ?? existingReviewHeadSHA,
        remoteVersionsByPath: remoteVersionsByPath.isEmpty ? nil : remoteVersionsByPath,
        reviewPendingPaths: createsReview ? reviewPendingPaths : nil,
        reviewNumber: existingReviewURL.flatMap {
          reviewNumber(from: $0, provider: .gitlab)
        },
        reviewURL: existingReviewURL,
        reviewTitle: createsReview ? reviewDraft.title : nil
      )
    }

    onProgress?(
      .init(
        stage: .uploadingFiles,
        progress: 0.85,
        message: CoreL10n.text("提交 Commit"),
        detail: CoreL10n.format("推送 %@ 个变更", String(actions.count)),
        completedByteCount: totalSourceByteCount,
        totalByteCount: totalSourceByteCount
      )
    )

    let currentBranchSHA = try await gitLabBranchSHA(
      repository: repository,
      branch: baseBranchForInspection,
      token: token
    )
    guard currentBranchSHA == baseCommitSHA else {
      throw RemoteRepositoryPublishError.remoteVersionConflict(
        path: "refs/heads/\(baseBranchForInspection)",
        expectedSHA: baseCommitSHA,
        actualSHA: currentBranchSHA
      )
    }

    let commitBody = GitLabCreateCommitBody(
      branch: branchName,
      commitMessage: package.commitMessage,
      startBranch: usesDedicatedBranch && !reviewBranchExists ? targetBranch : nil,
      actions: actions
    )
    let commit: GitLabCommitResponse = try await send(
      gitLabRequest(
        repository: repository,
        method: "POST",
        path: "/projects/\(encodedPathComponent(repository.projectPath))/repository/commits",
        token: token,
        body: commitBody
      )
    )

    for file in package.files
    where file.operation == .upsert && changedPaths.contains(file.repositoryPath) {
      remoteVersionsByPath[file.repositoryPath.normalizedRelativePath()] = commit.id
    }
    var reviewURL: String?
    if createsReview {
      onProgress?(
        .init(
          stage: .creatingReview,
          progress: 0.92,
          message: CoreL10n.text("创建/获取 MR"),
          detail: branchName,
          completedByteCount: totalSourceByteCount,
          totalByteCount: totalSourceByteCount
        )
      )
      do {
        if let existingReviewURL = try await gitLabExistingMergeRequestURL(
          repository: repository,
          sourceBranch: branchName,
          targetBranch: targetBranch,
          token: token
        ) {
          reviewURL = existingReviewURL
        } else {
          let mergeRequest: GitLabMergeRequestResponse = try await send(
            gitLabRequest(
              repository: repository,
              method: "POST",
              path: "/projects/\(encodedPathComponent(repository.projectPath))/merge_requests",
              token: token,
              body: GitLabCreateMergeRequestBody(
                sourceBranch: branchName,
                targetBranch: targetBranch,
                title: reviewDraft.title,
                description: reviewDraft.body,
                removeSourceBranch: false
              )
            )
          )
          reviewURL = mergeRequest.webURL
        }
      } catch let error as RemoteRepositoryPublishError {
        onProgress?(
          .init(
            stage: .failed,
            progress: nil,
            message: CoreL10n.text("创建 MR 失败"),
            detail: error.localizedDescription
          )
        )
        throw RemoteRepositoryPublishError.partialPublish(
          provider: .gitlab,
          mode: mode,
          branchName: branchName,
          targetBranch: targetBranch,
          changedPaths: changedPaths,
          commitSHA: commit.id,
          underlyingMessage: reviewCreationFailureDescription(error, provider: .gitlab)
        )
      } catch {
        onProgress?(
          .init(
            stage: .failed,
            progress: nil,
            message: CoreL10n.text("创建 MR 失败"),
            detail: error.localizedDescription
          )
        )
        throw RemoteRepositoryPublishError.partialPublish(
          provider: .gitlab,
          mode: mode,
          branchName: branchName,
          targetBranch: targetBranch,
          changedPaths: changedPaths,
          commitSHA: commit.id,
          underlyingMessage: reviewCreationFailureDescription(error, provider: .gitlab)
        )
      }
    }

    onProgress?(
      .init(
        stage: .completed,
        progress: 1,
        message: mode.completedProgressMessage,
        detail: CoreL10n.format("共提交 %@ 个文件", String(changedPaths.count)),
        completedByteCount: totalSourceByteCount,
        totalByteCount: totalSourceByteCount
      )
    )

    return RemoteRepositoryPublishResult(
      provider: .gitlab,
      repositoryName: repository.displayName,
      apiBaseURL: normalizedAPIBaseURLString(repository.apiBaseURL),
      mode: mode,
      branchName: branchName,
      targetBranch: targetBranch,
      changedPaths: changedPaths,
      commitSHA: commit.id,
      remoteVersionsByPath: remoteVersionsByPath.isEmpty ? nil : remoteVersionsByPath,
      reviewPendingPaths: createsReview ? reviewPendingPaths : nil,
      reviewNumber: reviewURL.flatMap { reviewNumber(from: $0, provider: .gitlab) },
      reviewURL: reviewURL,
      reviewTitle: createsReview ? reviewDraft.title : nil
    )
  }
}
