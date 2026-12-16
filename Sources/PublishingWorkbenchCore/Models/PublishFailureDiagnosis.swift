import Foundation
import PublishingGitCore

/// A language-independent recovery hint. Never classify by parsing Git output,
/// localized messages or HTTP response bodies, and never store them in the hint.
public enum PublishFailureDiagnosis: String, Codable, Hashable, Sendable {
  case checkRepository
  case checkBranch
  case checkIndex
  case resolveConflicts
  case compareVersions
  case reviewFiles
  case refreshReview
  case fixPreflight
  case verifyPush
  case verifyRemoteChanges
  case checkAccess
  case waitForService
  case checkConnection
  case checkSigning
  case reviewHooks
  case fixHook
  case checkFileAccess
  case checkDiskSpace
  case checkRemoteTarget
  case reduceUpload
  case reviewRequest

  static func classify(_ error: any Error) -> Self? {
    if let worktree = error as? RepositoryWorktreePublishError {
      return classifyWorktree(worktree)
    }
    if let remote = error as? RemoteRepositoryPublishError {
      return classifyRemote(remote)
    }
    if let policy = error as? RepositoryGitExecutionPolicyError {
      switch policy {
      case .invalidSigningKey: return .checkSigning
      case .trustNoLongerMatches, .unsafeHooksDirectory, .unsafeHook: return .reviewHooks
      case .hookFailed: return .fixHook
      case .reviewedContentChanged: return .refreshReview
      case .unsupportedRebase, .gitFailed: return nil
      }
    }
    if let file = error as? CocoaError {
      switch file.code {
      case .fileWriteOutOfSpace: return .checkDiskSpace
      case .fileReadNoPermission, .fileWriteNoPermission, .fileWriteVolumeReadOnly:
        return .checkFileAccess
      default: return nil
      }
    }
    if let file = error as? POSIXError {
      switch file.code {
      case .ENOSPC, .EDQUOT: return .checkDiskSpace
      case .EACCES, .EPERM, .EROFS: return .checkFileAccess
      default: return nil
      }
    }
    if let transport = error as? URLError {
      switch transport.code {
      case .notConnectedToInternet, .networkConnectionLost, .timedOut,
        .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
        return .checkConnection
      default:
        break
      }
    }
    return nil
  }

  private static func classifyWorktree(_ error: RepositoryWorktreePublishError) -> Self? {
    switch error {
    case .missingRepositoryRoot, .invalidRepository, .missingOrigin, .originMismatch:
      .checkRepository
    case .detachedHead, .branchMismatch, .remoteBranchMissing:
      .checkBranch
    case .dirtyIndex:
      .checkIndex
    case .unmergedPaths:
      .resolveConflicts
    case .remoteOutOfDate:
      .compareVersions
    case .unsupportedPaths, .oversizedPaths, .sensitivePaths:
      .reviewFiles
    case .snapshotDrift, .incompleteReview, .stagedVerificationFailed:
      .refreshReview
    case .sitePreflightFailed:
      .fixPreflight
    case .commitSucceededButPushFailed:
      .verifyPush
    case .noChanges, .invalidCommitMessage, .gitFailed:
      nil
    }
  }

  private static func classifyRemote(_ error: RemoteRepositoryPublishError) -> Self? {
    switch error {
    case .missingRepositoryConfiguration, .missingRepositoryName, .invalidBaseURL, .insecureBaseURL:
      .checkRepository
    case .untrackedRemoteFile, .remoteVersionConflict:
      .compareVersions
    case .missingSourceFile, .sourceFileTooLarge, .invalidSourceFile, .invalidRepositoryPath:
      .reviewFiles
    case .partialPublish, .reviewBranchCleanupFailed, .missingReviewURL, .invalidReviewURL,
      .reviewRecoveryUnavailable:
      .verifyRemoteChanges
    case .missingToken, .reviewCreationPermissionDenied, .httpStatus(401, _), .httpStatus(403, _):
      .checkAccess
    case .httpStatus(404, _):
      .checkRemoteTarget
    case .httpStatus(408, _):
      .checkConnection
    case .httpStatus(409, _), .httpStatus(412, _):
      .compareVersions
    case .httpStatus(413, _):
      .reduceUpload
    case .httpStatus(422, _):
      .reviewRequest
    case .httpStatus(429, _), .httpStatus(500...599, _):
      .waitForService
    case .missingRollbackCommit, .rollbackCommitHasNoParent, .unsupportedRepositoryCreationProvider,
      .invalidResponse, .httpStatus:
      nil
    }
  }
}
