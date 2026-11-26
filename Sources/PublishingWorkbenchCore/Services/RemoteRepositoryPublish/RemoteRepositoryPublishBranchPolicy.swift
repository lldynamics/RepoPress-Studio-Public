import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingGitCore

/// API branch names are short branch refs, never revision expressions or aliases.
enum RemoteRepositoryPublishBranchPolicy {
  enum Rejection: LocalizedError {
    case unsafeDestination

    var errorDescription: String? {
      CoreL10n.text("发布分支无效，或预览/审查分支与目标分支相同。请使用独立的有效分支。")
    }
  }

  static func destination(
    package: PublishPackage, targetBranch: String, mode: RemoteRepositoryPublishMode
  ) throws -> String {
    let destination: String =
      switch mode {
      case .directCommit: targetBranch
      case .reviewRequest: package.reviewBranchName
      case .previewBranch: package.draftPreviewBranchName
      }
    guard isShortBranchName(targetBranch), isShortBranchName(destination),
      mode == .directCommit || destination != targetBranch
    else { throw Rejection.unsafeDestination }
    return destination
  }

  private static func isShortBranchName(_ value: String) -> Bool {
    guard !value.isEmpty, value != "HEAD", value != "@",
      !value.hasPrefix("refs/"), !value.hasPrefix("-"),
      !value.contains(".."), !value.contains("@{"),
      !value.unicodeScalars.contains(where: {
        $0.value <= 32 || $0.value == 127 || "~^:?*[\\".unicodeScalars.contains($0)
      })
    else { return false }
    return value.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
      !$0.isEmpty && !$0.hasPrefix(".") && !$0.hasSuffix(".") && !$0.hasSuffix(".lock")
    }
  }
}
