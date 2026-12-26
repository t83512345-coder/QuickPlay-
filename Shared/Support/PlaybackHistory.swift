import Foundation
import Combine

struct RecentVideo: Codable, Identifiable, Equatable {
    var id: String { pageURL }
    var pageURL: String
    var streamURL: String?
    var title: String
    var lastPosition: Double
    var duration: Double
    var updatedAt: Date

    var pageLink: URL? { URL(string: pageURL) }
}

enum ResumeStore {
    private static func key(for url: URL) -> String {
        "resume." + url.absoluteString
    }

    static func position(for url: URL) -> Double? {
        let value = SharedStore.double(forKey: key(for: url), default: -1)
        return value >= 0 ? value : nil
    }

    static func save(url: URL, position: Double, duration: Double) {
        guard position.isFinite, position >= 3 else {
            SharedStore.remove(forKey: key(for: url))
            return
        }
        if duration.isFinite, duration > 0, position >= duration - 5 {
            SharedStore.remove(forKey: key(for: url))
            return
        }
        SharedStore.set(position, forKey: key(for: url))
    }

    static func clear(url: URL) {
        SharedStore.remove(forKey: key(for: url))
    }
}

final class PlaybackHistory: ObservableObject {
    static let shared = PlaybackHistory()

    private static let storageKey = "history.recentVideos"
    private static let maxItems = 50

    @Published private(set) var items: [RecentVideo] = []

    private init() {
        items = Self.load()
    }

    func reload() {
        items = Self.load()
    }

    func upsert(pageURL: URL, streamURL: URL?, title: String, position: Double, duration: Double) {
        var next = items.filter { $0.pageURL != pageURL.absoluteString }
        let record = RecentVideo(
            pageURL: pageURL.absoluteString,
            streamURL: streamURL?.absoluteString,
            title: title.isEmpty ? pageURL.host ?? pageURL.absoluteString : title,
            lastPosition: position,
            duration: duration,
            updatedAt: Date()
        )
        next.insert(record, at: 0)
        if next.count > Self.maxItems {
            next = Array(next.prefix(Self.maxItems))
        }
        items = next
        persist()
        ResumeStore.save(url: pageURL, position: position, duration: duration)
        if let streamURL {
            ResumeStore.save(url: streamURL, position: position, duration: duration)
        }
    }

    func delete(_ item: RecentVideo) {
        items.removeAll { $0.id == item.id }
        persist()
        if let url = item.pageLink {
            ResumeStore.clear(url: url)
        }
        if let stream = item.streamURL, let url = URL(string: stream) {
            ResumeStore.clear(url: url)
        }
    }

    func delete(at offsets: IndexSet) {
        let toDelete = offsets.map { items[$0] }
        toDelete.forEach(delete)
    }

    func clearAll() {
        items.forEach { item in
            if let url = item.pageLink {
                ResumeStore.clear(url: url)
            }
        }
        items = []
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            SharedStore.set(data, forKey: Self.storageKey)
        }
    }

    private static func load() -> [RecentVideo] {
        guard let data = SharedStore.data(forKey: storageKey) else { return [] }
        return (try? JSONDecoder().decode([RecentVideo].self, from: data)) ?? []
    }
}
