public enum WorkbenchSafeTerminationValidationFailure: Equatable, Sendable {
  case notPrepared
  case savingInProgress
  case contentChanged
  case primaryUnavailable(String)
  case recoveryPackageUnavailable(String)
  case recoveryPackageChanged
}
