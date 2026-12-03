import Foundation

struct KnowledgeLibraryRollbackError: LocalizedError {
  let operation: String
  let primaryError: Error
  let rollbackError: Error
  let recoveryURL: URL?

  var errorDescription: String? {
    let primary = primaryError.localizedDescription
    let rollback = rollbackError.localizedDescription
    var description = "\(operation)失败：\(primary)；自动回滚失败：\(rollback)。"
    if let recoveryURL {
      description += " 可恢复副本保留为 \(recoveryURL.lastPathComponent)。"
    }
    return description
  }
}
