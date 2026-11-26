import Foundation

/// Allows a test runner to keep fixtures inside an explicitly isolated root.
public enum TestTemporaryDirectory {
  public static var rootURL: URL {
    guard let overridePath = ProcessInfo.processInfo.environment["REPOPRESS_TEST_TEMP_ROOT"] else {
      return FileManager.default.temporaryDirectory
    }
    precondition((overridePath as NSString).isAbsolutePath, "Test temporary root must be absolute")
    return URL(fileURLWithPath: overridePath, isDirectory: true)
  }
}
