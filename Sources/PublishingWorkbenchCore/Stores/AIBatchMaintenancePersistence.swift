import Foundation

/// Every write, including synchronous user commands, shares one FIFO lane.
/// The queue is immutable and all mutable file state is accessed only on that lane.
final class AIBatchMaintenancePersistence: Sendable {
  private let lane = DispatchQueue(label: "repopress.ai-maintenance.persistence", qos: .utility)

  func save(_ queues: [AIBatchMaintenanceQueue], to fileURL: URL) throws {
    try lane.sync { try Self.write(queues, to: fileURL) }
  }

  /// Submit synchronously, before the caller yields its actor. The receipt waits
  /// for durability; cancellation of that wait never reorders or cancels the write.
  func enqueueSave(
    _ queues: [AIBatchMaintenanceQueue], to fileURL: URL
  ) -> AsyncThrowingStream<Void, Error> {
    AsyncThrowingStream { continuation in
      lane.async {
        do {
          try Self.write(queues, to: fileURL)
          continuation.yield(())
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
    }
  }

  @MainActor
  func saveInBackground(_ queues: [AIBatchMaintenanceQueue], to fileURL: URL) async throws {
    let receipt = enqueueSave(queues, to: fileURL)
    for try await _ in receipt {}
    try Task.checkCancellation()
  }

  private static func write(_ queues: [AIBatchMaintenanceQueue], to fileURL: URL) throws {
    let data = try JSONEncoder().encode(queues)
    guard data.count <= 32 * 1_024 * 1_024 else { throw AIBatchMaintenanceError.invalidResult }
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: fileURL, options: [.atomic])
  }
}
