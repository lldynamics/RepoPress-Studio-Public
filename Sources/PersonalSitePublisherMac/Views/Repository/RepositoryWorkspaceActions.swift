import AppKit
import PublishingWorkbenchCore
import SwiftUI

extension RepositoryWorkspaceView {
  func copy(_ value: String, message: String) {
    ClipboardWriter.copy(value, successMessage: message) { message, status in
      store.setPublishActionMessage(message, status: status)
    }
  }

  func ledgerStatusForeground(_ status: ReleaseLedgerStatus) -> AnyShapeStyle {
    switch status {
    case .succeeded:
      return AnyShapeStyle(WorkbenchTheme.success)
    case .deploying, .pendingDeployment, .pendingRemoteRecovery, .pendingRetry, .pendingReview:
      return AnyShapeStyle(WorkbenchTheme.warning)
    case .failed:
      return AnyShapeStyle(WorkbenchTheme.risk)
    case .localOnly, .previewOnly, .reviewWithdrawn, .unknown:
      return AnyShapeStyle(WorkbenchTheme.secondaryText)
    }
  }

  func revealActiveRepositoryInFinder() {
    let trimmed = store.activeProfile.localRepositoryRootPath
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: trimmed)])
  }

  func focusBlockingChecks(for draftID: UUID) {
    if let showPublishChecks {
      _ = store.focusDraft(draftID, section: .writing)
      showPublishChecks()
    } else {
      _ = store.focusDraft(draftID, section: .contentHealth)
    }
  }

  func matchingDraftID(forChangedPath path: String) -> UUID? {
    let normalized = path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalized.isEmpty else { return nil }
    let profile = store.activeProfile
    return store.visibleDrafts.first(where: { draft in
      guard !draft.isGeneralDraft else { return false }
      let repoPath = draft.repositoryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
      return repoPath == normalized || profile.markdownPath(for: draft) == normalized
    })?.id
  }

  func changedFileRepositoryURL(_ file: RepositoryChangedFile) -> URL? {
    let root = store.activeProfile.localRepositoryRootPath
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let rel = file.path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !root.isEmpty, !rel.isEmpty else { return nil }
    let url = URL(fileURLWithPath: root).appendingPathComponent(rel)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  func revealChangedFileInFinder(_ file: RepositoryChangedFile) {
    guard let url = changedFileRepositoryURL(file) else { return }
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }
}
