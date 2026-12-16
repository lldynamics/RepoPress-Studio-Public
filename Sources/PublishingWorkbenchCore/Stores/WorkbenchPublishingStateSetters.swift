import Foundation

extension WorkbenchStore {
  func setPublishPackage(_ package: PublishPackage?) {
    publishingStore.publishPackage = package
  }

  func setReleaseRecords(_ records: [ReleaseRecord]) {
    publishingStore.releaseRecords = ReleaseRecord.limitedHistory(records)
    invalidateSiteMaintenanceSnapshot()
  }

  public func setImageActionMessage(_ message: String?) {
    publishingStore.imageActionMessage = message
  }

  public func setPublishActionMessage(
    _ message: String?,
    status: PublishActionMessageStatus = .information,
    source: PublishActionFeedbackSource = .general
  ) {
    publishingStore.setPublishActionMessage(message, status: status, source: source)
  }

  func setGitActionFailure(_ error: any Error, status: PublishActionMessageStatus = .failure) {
    publishingStore.setPublishActionMessage(
      error.localizedDescription, status: status, source: .gitOperation, diagnosis: .classify(error)
    )
  }

  func setGitActionMessage(
    _ message: String?,
    status: PublishActionMessageStatus
  ) {
    setPublishActionMessage(message, status: status, source: .gitOperation)
  }

}
