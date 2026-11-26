extension WorkbenchSnapshot {
  /// Permission checks are transient remote evidence, not portable workspace data.
  /// Clear both encodings so legacy decode fallback cannot resurrect the cache.
  mutating func clearTransientRepositoryAccessChecks() {
    remoteRepositoryAccessCheck = nil
    remoteRepositoryAccessCheckByProfileID = [:]
  }
}
