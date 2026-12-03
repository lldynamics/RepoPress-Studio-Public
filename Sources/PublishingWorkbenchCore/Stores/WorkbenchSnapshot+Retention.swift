import Foundation

extension WorkbenchSnapshot {
  static func limitedPrivacyProtectionEvents(
    _ events: [PrivacyProtectionEvent]
  ) -> [PrivacyProtectionEvent] {
    Array(events.sorted { $0.createdAt > $1.createdAt }.prefix(50))
  }

  static func latestSEOSocialPreviewSnapshots(
    _ snapshots: [SEOSocialPreviewSnapshot]
  ) -> [SEOSocialPreviewSnapshot] {
    Dictionary(
      snapshots.map { ($0.draftID, $0) },
      uniquingKeysWith: { current, candidate in
        candidate.generatedAt > current.generatedAt ? candidate : current
      }
    )
    .values
    .sorted {
      if $0.generatedAt != $1.generatedAt { return $0.generatedAt > $1.generatedAt }
      return $0.draftID.uuidString < $1.draftID.uuidString
    }
  }

  static func limitedDeploymentStatusSnapshots(
    _ snapshots: [DeploymentStatusSnapshot]
  ) -> [DeploymentStatusSnapshot] {
    var seenReleaseRecordIDs: Set<UUID> = []
    let uniqueSnapshots =
      snapshots
      .sorted { $0.checkedAt > $1.checkedAt }
      .filter { snapshot in
        guard let releaseRecordID = snapshot.releaseRecordID else { return true }
        return seenReleaseRecordIDs.insert(releaseRecordID).inserted
      }
    return Array(uniqueSnapshots.prefix(300))
  }

  static func limitedDeploymentStatusHistory(
    _ history: [UUID: [DeploymentStatusSnapshot]]
  ) -> [UUID: [DeploymentStatusSnapshot]] {
    Dictionary(
      uniqueKeysWithValues: history.map { recordID, snapshots in
        (recordID, Array(snapshots.sorted { $0.checkedAt > $1.checkedAt }.prefix(6)))
      })
  }
}

public struct WorkbenchSnapshotLoadResult: Sendable {
  public var snapshot: WorkbenchSnapshot?
  public var recoveryMessage: String?

  public init(snapshot: WorkbenchSnapshot?, recoveryMessage: String? = nil) {
    self.snapshot = snapshot
    self.recoveryMessage = recoveryMessage
  }
}
