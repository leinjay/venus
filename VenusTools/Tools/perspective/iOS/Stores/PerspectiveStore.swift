import Foundation
import SwiftUI

@MainActor
final class PerspectiveStore: ObservableObject {
    @Published private(set) var feed: PerspectiveFeed?
    @Published private(set) var isRefreshing = false
    @Published private(set) var refreshFailed = false

    let isPreview: Bool
    var isConfigured: Bool { service != nil }

    private let service: PerspectiveService?
    private var etag: String?
    private var lastRefresh: Date?
    private var refreshTask: Task<Void, Never>?

    private struct Snapshot: Codable {
        let baseURL: URL
        let etag: String?
        let feed: PerspectiveFeed
    }

    private static let cacheURL = URL.cachesDirectory.appendingPathComponent("VenusPerspectiveFeed.json")

    init() {
        let baseURL = (Bundle.main.object(forInfoDictionaryKey: "VenusPerspectiveBaseURL") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        service = PerspectiveService(baseURL: baseURL)
        isPreview = baseURL.isEmpty
        if isPreview {
            feed = PerspectivePreview.feed
        } else if let service,
                  let data = try? Data(contentsOf: Self.cacheURL),
                  let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
                  snapshot.baseURL == service.baseURL {
            feed = snapshot.feed
            etag = snapshot.etag
        }
    }

    func refreshIfNeeded() async {
        if let lastRefresh, feed?.isToday == true, (0..<300).contains(Date().timeIntervalSince(lastRefresh)) { return }
        await refresh()
    }

    func refresh() async {
        guard let service else { return }
        if let refreshTask {
            await refreshTask.value
            return
        }
        isRefreshing = true
        let task = Task { await loadFeed(using: service) }
        refreshTask = task
        await task.value
    }

    func detail(for item: PerspectiveItem) async throws -> PerspectiveDetail {
        if isPreview, let detail = PerspectivePreview.detail(for: item.id) { return detail }
        guard let service else { throw PerspectiveServiceError.unavailable }
        return try await service.detail(id: item.id)
    }

    func previewCover(for item: PerspectiveItem) -> String? {
        isPreview ? PerspectivePreview.covers[item.id] : nil
    }

    private func loadFeed(using service: PerspectiveService) async {
        defer {
            isRefreshing = false
            refreshTask = nil
        }
        do {
            let response = try await service.feed(etag: etag)
            if case .updated(let newFeed, let newETag) = response {
                feed = newFeed
                etag = newETag
                let snapshot = Snapshot(baseURL: service.baseURL, etag: newETag, feed: newFeed)
                if let data = try? JSONEncoder().encode(snapshot) {
                    try? data.write(to: Self.cacheURL, options: .atomic)
                }
            }
            lastRefresh = Date()
            refreshFailed = false
        } catch {
            refreshFailed = true
        }
    }
}
