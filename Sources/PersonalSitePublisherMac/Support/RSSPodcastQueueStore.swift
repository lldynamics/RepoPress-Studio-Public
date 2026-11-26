import Foundation
import PublishingKnowledgeCore

struct RSSPodcastQueuedEpisode: Identifiable, Codable, Equatable, Sendable {
  var id: String { enclosure.url.absoluteString }
  var enclosure: RSSArticleEnclosure
  var articleID: String?
  var articleTitle: String
  var articleLink: URL?
  var feedTitle: String?
  var allowsPrivateNetworkAccess: Bool

  init(
    enclosure: RSSArticleEnclosure,
    articleID: String? = nil,
    articleTitle: String,
    articleLink: URL? = nil,
    feedTitle: String? = nil,
    allowsPrivateNetworkAccess: Bool = false
  ) {
    self.enclosure = enclosure
    self.articleID = articleID
    self.articleTitle = articleTitle
    self.articleLink = articleLink
    self.feedTitle = feedTitle
    self.allowsPrivateNetworkAccess = allowsPrivateNetworkAccess
  }
}

enum RSSPodcastQueueStore {
  private static let queueKey = "rssPodcastUpNextQueueV1"
  static let maximumQueueCount = 64

  static func load(defaults: UserDefaults) -> [RSSPodcastQueuedEpisode] {
    guard let data = defaults.data(forKey: queueKey) else { return [] }
    do {
      return try JSONDecoder().decode([RSSPodcastQueuedEpisode].self, from: data)
    } catch {
      return []
    }
  }

  static func save(_ items: [RSSPodcastQueuedEpisode], defaults: UserDefaults) {
    let bounded = Array(items.prefix(maximumQueueCount))
    do {
      let data = try JSONEncoder().encode(bounded)
      defaults.set(data, forKey: queueKey)
    } catch {}
  }
}

extension RSSAudioEnclosurePlaybackController {
  func enqueueNext(_ episode: RSSPodcastQueuedEpisode) {
    var updated = upNextQueue.filter { $0.id != episode.id }
    updated.insert(episode, at: 0)
    setUpNextQueue(updated)
  }

  func enqueueLast(_ episode: RSSPodcastQueuedEpisode) {
    var updated = upNextQueue.filter { $0.id != episode.id }
    updated.append(episode)
    setUpNextQueue(updated)
  }

  func removeFromUpNext(id: String) {
    setUpNextQueue(upNextQueue.filter { $0.id != id })
  }

  func clearUpNextQueue() {
    setUpNextQueue([])
  }

  func moveUpNext(fromIndex: Int, toIndex: Int) {
    guard upNextQueue.indices.contains(fromIndex),
      toIndex >= 0, toIndex < upNextQueue.count, fromIndex != toIndex
    else { return }
    var updated = upNextQueue
    let item = updated.remove(at: fromIndex)
    updated.insert(item, at: toIndex)
    setUpNextQueue(updated)
  }

  @discardableResult
  func playNextInQueue(
    allowedLocalDirectoryURL: URL? = nil,
    enforcesManagedLocalDirectory: Bool = false
  ) -> Bool {
    guard !upNextQueue.isEmpty else { return false }
    var updated = upNextQueue
    let next = updated.removeFirst()
    setUpNextQueue(updated)
    togglePlay(
      url: next.enclosure.url,
      knownDuration: next.enclosure.durationSeconds,
      enclosure: next.enclosure,
      articleID: next.articleID,
      articleTitle: next.articleTitle,
      articleLink: next.articleLink,
      feedTitle: next.feedTitle,
      allowsPrivateNetworkAccess: next.allowsPrivateNetworkAccess,
      allowedLocalDirectoryURL: allowedLocalDirectoryURL,
      enforcesManagedLocalDirectory: enforcesManagedLocalDirectory
    )
    return true
  }

  func seek(toSeconds seconds: TimeInterval) {
    guard seconds.isFinite, seconds >= 0 else { return }
    if durationSeconds > 0 {
      seek(to: min(1, seconds / durationSeconds))
    } else {
      skip(by: seconds - elapsedSeconds)
    }
  }
}
