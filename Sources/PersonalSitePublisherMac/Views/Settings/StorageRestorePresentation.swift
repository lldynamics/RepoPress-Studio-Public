import AppKit
import Foundation
import PublishingBackupCore
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

struct StorageRestorePreview: Identifiable {
  enum Content {
    case library(KnowledgeLibraryBackupPreview)
    case workspace(WorkspaceBackupSelectiveRestorePreview)
  }

  let id = UUID()
  let content: Content
}

struct StorageRestorePresentation: View {
  let preview: StorageRestorePreview
  let dataManagement: WorkbenchDataManagementFeatureFacade
  let onRestorePrepared: @MainActor () -> Void

  var body: some View {
    switch preview.content {
    case .library(let preview):
      KnowledgeLibraryRestorePreviewView(
        knowledge: dataManagement.knowledge,
        preview: preview,
        onRestorePrepared: onRestorePrepared
      )
    case .workspace(let preview):
      SelectiveWorkspaceBackupPreviewSheet(
        preview: preview,
        dataManagement: dataManagement,
        prepareRestore: { categories in
          _ = try await dataManagement.prepareSelectiveWorkspaceBackupRestore(
            preview: preview, categories: categories)
        },
        onRestorePrepared: onRestorePrepared
      )
    }
  }
}

/// An exit request belongs to a particular sheet and is consumed only after it dismisses.
struct RestoreExitAfterSheetDismissal {
  enum Sheet: Equatable {
    case restorePreview
    case dataTask
  }

  private var pendingSheet: Sheet?

  var isPending: Bool { pendingSheet != nil }

  mutating func request(after sheet: Sheet) {
    guard pendingSheet == nil else { return }
    pendingSheet = sheet
  }

  mutating func consumeDismissal(of sheet: Sheet) -> Bool {
    guard pendingSheet == sheet else { return false }
    pendingSheet = nil
    return true
  }

  @MainActor static func terminateApplication() {
    NSApp.terminate(nil)
  }
}
