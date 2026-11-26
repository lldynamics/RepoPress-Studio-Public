import Foundation

extension WorkbenchAIStore {
  func rssChatContextReferences() -> [AIContextReference] {
    guard let rssURL = store.rssReaderFileURL else { return [] }
    let stamp = RSSAIContextBridgeService.fileStamp(for: rssURL)
    let candidates: [RSSExplicitArticleCandidate]
    if let cached = cachedRSSContextCandidates,
      cached.fileURL == rssURL,
      cached.stamp == stamp
    {
      candidates = cached.items
    } else {
      let loaded = RSSAIContextBridgeService.candidateItems(from: rssURL, limit: 20)
      cachedRSSContextCandidates = (stamp: stamp, fileURL: rssURL, items: loaded)
      candidates = loaded
    }
    return candidates.map { candidate in
      AIContextReference.rssArticle(
        articleID: candidate.articleID,
        title: candidate.displayTitle,
        characterCount: candidate.characterCount
      )
    }
  }

  func isApprovedRSSContextReference(_ reference: AIContextReference) -> Bool {
    guard let rssURL = store.rssReaderFileURL,
      let articleID = reference.resourceID
    else { return false }
    return RSSAIContextBridgeService.articleExists(in: rssURL, articleID: articleID)
  }

  func explicitRSSArticleSection(for reference: AIContextReference) async -> String? {
    guard let rssURL = store.rssReaderFileURL,
      let articleID = reference.resourceID
    else { return nil }
    return await RSSAIContextBridgeService.loadExplicitArticleSnapshot(
      fileURL: rssURL,
      articleID: articleID
    )
  }
}
