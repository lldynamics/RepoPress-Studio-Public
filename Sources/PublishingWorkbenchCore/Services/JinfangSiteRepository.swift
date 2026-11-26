import Foundation

/// Recognizes the custom Node engine without executing repository commands or
/// reading article content. Legacy `config.toml` alone remains a Zola marker.
public enum JinfangSiteRepository {
  public static func matches(rootURL: URL) -> Bool {
    let root = rootURL.standardizedFileURL.resolvingSymlinksInPath()
    guard let manifestURL = safeRegularFile("package.json", below: root) else { return false }
    let data: Data
    do {
      let handle = try FileHandle(forReadingFrom: manifestURL)
      defer {
        do {
          try handle.close()
        } catch {
          // Read-only probe; closing failure does not alter the already-read manifest bytes.
        }
      }
      guard let readData = try handle.read(upToCount: 64 * 1024 + 1) else { return false }
      data = readData
    } catch {
      return false
    }
    guard data.count <= 64 * 1024 else { return false }
    let jsonObject: Any
    do {
      jsonObject = try JSONSerialization.jsonObject(with: data)
    } catch {
      return false
    }
    guard let manifest = jsonObject as? [String: Any],
      manifest["name"] as? String == "jinfang-site",
      let scripts = manifest["scripts"] as? [String: String],
      scripts["build"] == "bash ./build.sh",
      scripts["dev"] == "node ./engine/dev.mjs",
      scripts["check"] == "bash ./scripts/check.sh",
      scripts["verify"] == "node ./scripts/verify-site.mjs public"
    else { return false }
    return ["build.sh", "engine/build.mjs", "engine/dev.mjs"].allSatisfy {
      safeRegularFile($0, below: root) != nil
    }
  }

  private static func safeRegularFile(_ path: String, below root: URL) -> URL? {
    let components = path.split(separator: "/")
    var url = root
    for (index, component) in components.enumerated() {
      url.appendPathComponent(String(component))
      guard
        let values = try? url.resourceValues(
          forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey]),
        values.isSymbolicLink != true
      else { return nil }
      if index == components.count - 1 {
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else {
          return nil
        }
      } else if values.isDirectory != true {
        return nil
      }
    }
    return url
  }
}
