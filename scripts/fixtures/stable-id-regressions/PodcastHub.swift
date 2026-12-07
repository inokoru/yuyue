// apple/Yuyue/App/PodcastHub.swift before 14eb4bd. collectionId was the stable id.
return PodcastSearchHit(
    id: "\(item.collectionId ?? feed.hashValue)",
    title: title,
    feedURL: feed
)
