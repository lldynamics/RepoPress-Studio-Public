import Foundation

/// Bundle metadata shared by the window title, About panel, and diagnostics.
struct AppBuildIdentity: Equatable {
  let marketingVersion: String
  let buildNumber: String
  let sourceIdentity: String
  let isTestBuild: Bool

  static var current: AppBuildIdentity {
    AppBuildIdentity(bundle: .main)
  }

  init(infoDictionary: [String: Any], isCandidate: Bool = false) {
    func value(_ key: String, fallback: String) -> String {
      let text =
        (infoDictionary[key] as? String)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return text.isEmpty ? fallback : text
    }
    marketingVersion = value("CFBundleShortVersionString", fallback: "development")
    buildNumber = value("CFBundleVersion", fallback: "unknown")
    let configuration = value("PersonalSitePublisherBuildConfiguration", fallback: "")
    isTestBuild =
      isCandidate || configuration.lowercased() == "debug"
      || infoDictionary["PersonalSitePublisherScreenshotCaptureBuild"] as? Bool == true

    let revision = value("PersonalSitePublisherSourceRevision", fallback: "unknown").lowercased()
    let state = value("PersonalSitePublisherSourceState", fallback: "unknown")
    let isRevision =
      (7...64).contains(revision.count)
      && revision.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    if isRevision {
      let shortRevision = String(revision.prefix(12))
      switch state {
      case "clean": sourceIdentity = shortRevision
      case "dirty": sourceIdentity = shortRevision + "-dirty"
      default: sourceIdentity = shortRevision + "-unverified"
      }
    } else {
      sourceIdentity = "unknown"
    }
  }

  init(bundle: Bundle) {
    self.init(
      infoDictionary: bundle.infoDictionary ?? [:],
      isCandidate: bundle.bundleIdentifier?.hasPrefix(CandidateWorkspaceIsolation.identityPrefix)
        == true
        || bundle.object(forInfoDictionaryKey: CandidateWorkspaceIsolation.rootKey) != nil
    )
  }

  var applicationTitle: String {
    isTestBuild ? "RepoPress Studio [TEST]" : "RepoPress Studio"
  }

  var diagnosticDetails: String {
    String(
      format: String(localized: "构建 %1$@ · 来源 %2$@"),
      buildNumber,
      sourceIdentity
    )
  }
}
