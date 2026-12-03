import Foundation
import PublishingWorkbenchCore

enum WorkspaceTaskCenterPresentation {
  enum StatusFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case active
    case attention
    case completed

    var id: String { rawValue }

    var title: String {
      switch self {
      case .all:
        String(localized: "全部")
      case .active:
        String(localized: "进行中")
      case .attention:
        String(localized: "待处理")
      case .completed:
        String(localized: "已结束")
      }
    }

    func matches(_ state: WorkbenchTaskState) -> Bool {
      switch self {
      case .all:
        true
      case .active:
        state == .running || state == .waiting
      case .attention:
        state == .failed || state == .needsAttention
      case .completed:
        state == .completed || state == .cancelled
      }
    }
  }

  static func ordered(_ tasks: [WorkbenchTaskItem]) -> [WorkbenchTaskItem] {
    tasks.sorted { lhs, rhs in
      if lhs.state == .running, rhs.state != .running { return true }
      if lhs.state != .running, rhs.state == .running { return false }
      if lhs.kind.sortRank != rhs.kind.sortRank {
        return lhs.kind.sortRank < rhs.kind.sortRank
      }
      return lhs.id < rhs.id
    }
  }

  static func filtered(
    _ tasks: [WorkbenchTaskItem],
    statusFilter: StatusFilter = .all,
    searchText: String = ""
  ) -> [WorkbenchTaskItem] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    let matching = tasks.filter { task in
      guard statusFilter.matches(task.state) else { return false }
      guard !query.isEmpty else { return true }
      let fields = [
        task.title,
        task.detail,
        task.failureReason ?? "",
        task.state.title,
      ]
      return fields.contains {
        $0.range(
          of: query,
          options: [.caseInsensitive, .diacriticInsensitive],
          range: nil,
          locale: .autoupdatingCurrent
        ) != nil
      }
    }
    return ordered(matching)
  }
}
