import SwiftUI

enum SettingsSaveStatusKind: Equatable {
  case idle
  case saving
  case warning
  case error
}

struct SettingsSaveStatusPresentation: Equatable {
  let kind: SettingsSaveStatusKind
  let title: String
  let canRetry: Bool

  init(
    hasUnsavedChanges: Bool,
    lastSaveError: String?,
    isRecoveryWriteProtected: Bool,
    recoveryMessage: String?
  ) {
    if isRecoveryWriteProtected {
      kind = .error
      title =
        recoveryMessage?.nilIfEmpty
        ?? String(localized: "当前工作台处于恢复保护状态，普通设置不会覆盖原始数据。")
      canRetry = false
    } else if let lastSaveError = lastSaveError?.nilIfEmpty {
      if hasUnsavedChanges {
        kind = .error
        title = String(localized: "保存失败：\(lastSaveError)")
        canRetry = true
      } else {
        kind = .warning
        title = String(localized: "设置已保存，但备份副本失败：\(lastSaveError)")
        canRetry = false
      }
    } else if hasUnsavedChanges {
      kind = .saving
      title = String(localized: "正在保存…")
      canRetry = false
    } else {
      kind = .idle
      title = String(localized: "设置会自动保存")
      canRetry = false
    }
  }

  var isVisible: Bool { kind != .idle }

  var systemImage: String {
    switch kind {
    case .idle:
      return "arrow.triangle.2.circlepath"
    case .saving:
      return "arrow.triangle.2.circlepath"
    case .warning, .error:
      return "exclamationmark.triangle"
    }
  }
}

struct SettingsSaveStatusBar: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let hasUnsavedChanges: Bool
  let lastSaveError: String?
  let isRecoveryWriteProtected: Bool
  let recoveryMessage: String?
  let retry: () -> Void

  private var presentation: SettingsSaveStatusPresentation {
    SettingsSaveStatusPresentation(
      hasUnsavedChanges: hasUnsavedChanges,
      lastSaveError: lastSaveError,
      isRecoveryWriteProtected: isRecoveryWriteProtected,
      recoveryMessage: recoveryMessage
    )
  }

  var body: some View {
    let urgent = presentation.kind == .error || presentation.kind == .warning
    let suppressMotion = reduceMotion || urgent
    ZStack {
      if presentation.isVisible {
        HStack(spacing: WorkbenchSpacing.control) {
          if presentation.kind == .error || presentation.kind == .warning {
            AccessibleStatusMessage(
              message: presentation.title,
              severity: presentation.kind == .error ? .error : .warning,
              movesAccessibilityFocusForUrgentStatus: presentation.kind == .error
            )
            .font(.workbenchMetadata)
            .lineLimit(2)
          } else if presentation.kind == .saving {
            if reduceMotion {
              Image(systemName: "clock")
                .foregroundStyle(statusColor)
                .accessibilityHidden(true)
            } else {
              ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
            }
            Text(presentation.title)
              .font(.workbenchBody)
              .foregroundStyle(statusColor)
              .lineLimit(2)
          } else {
            Image(systemName: presentation.systemImage)
              .foregroundStyle(statusColor)
              .accessibilityHidden(true)
            Text(presentation.title)
              .font(.workbenchBody)
              .foregroundStyle(statusColor)
              .lineLimit(2)
          }

          Spacer(minLength: WorkbenchSpacing.control)

          if presentation.canRetry {
            Button("重试") {
              retry()
            }
            .buttonStyle(.borderless)
            .accessibilityHint("重新保存当前工作台设置")
          }
        }
        .padding(.horizontal, WorkbenchSpacing.content)
        .padding(.vertical, WorkbenchSpacing.card)
        .overlay(alignment: .top) {
          Divider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-save-status")
        .transition(WorkbenchMotion.statusTransition(reduceMotion: suppressMotion))
      }
    }
    .animation(
      WorkbenchMotion.animation(for: .statusChange, reduceMotion: suppressMotion),
      value: presentation.isVisible)
  }

  private var statusColor: Color {
    switch presentation.kind {
    case .error:
      return WorkbenchTheme.risk
    case .warning:
      return WorkbenchTheme.warning
    case .idle, .saving:
      return WorkbenchTheme.neutral
    }
  }
}

struct SettingsSaveStatusBarOverlay: View {
  let isPresented: Bool
  let hasUnsavedChanges: Bool
  let lastSaveError: String?
  let isRecoveryWriteProtected: Bool
  let recoveryMessage: String?
  let retry: () -> Void

  var body: some View {
    if isPresented {
      SettingsSaveStatusBar(
        hasUnsavedChanges: hasUnsavedChanges,
        lastSaveError: lastSaveError,
        isRecoveryWriteProtected: isRecoveryWriteProtected,
        recoveryMessage: recoveryMessage,
        retry: retry
      )
    }
  }
}
