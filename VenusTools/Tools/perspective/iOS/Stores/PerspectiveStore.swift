import Foundation
import SwiftUI

@MainActor
final class PerspectiveStore: ObservableObject {
    @Published private(set) var feed: PerspectiveFeed?
    @Published private(set) var isRefreshing = false
    @Published private(set) var refreshFailed = false
    @Published private(set) var needsLogin = false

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

    private let cache: URL
    private var cacheURL: URL { cache.appendingPathComponent("feed.json") }

    init(api: RemoteAPI?, owner: RemoteProfile?) {
        let configured = (Bundle.main.object(forInfoDictionaryKey: "VenusPerspectiveBaseURL") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = configured.isEmpty ? RemoteAPI.origin : configured
        let scope = Data((baseURL + "|" + (owner?.accountId ?? "guest")).utf8).venusDigest
        cache = URL.cachesDirectory.appendingPathComponent("Perspective/" + scope, isDirectory: true)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        service = PerspectiveService(baseURL: baseURL, api: api)
        isPreview = configured.isEmpty && owner == nil
        needsLogin = api == nil && service?.baseURL.host == RemoteAPI.base.host
        if isPreview {
            feed = PerspectivePreview.feed
        } else if let service,
                  let data = try? Data(contentsOf: cacheURL),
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
        guard let service, !needsLogin else { return }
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
        guard let service, PerspectiveItem.isValidID(item.id) else { throw PerspectiveServiceError.unavailable }
        let url = cache.appendingPathComponent("item-" + item.id + ".json")
        do {
            if needsLogin { throw RemoteFailure.expired }
            let value = try await service.detail(id: item.id)
            try? JSONEncoder().encode(value).write(to: url, options: .atomic)
            return value
        } catch PerspectiveServiceError.unavailable {
            try? FileManager.default.removeItem(at: url)
            throw PerspectiveServiceError.unavailable
        } catch {
            if case RemoteFailure.expired = error { needsLogin = true }
            if let bytes = try? Data(contentsOf: url),
               let value = try? JSONDecoder().decode(PerspectiveDetail.self, from: bytes), value.id == item.id {
                return value
            }
            throw error
        }
    }

    func cover(for item: PerspectiveItem) async -> UIImage? {
        guard let service, let file = item.coverFile else { return nil }
        let url = cache.appendingPathComponent(Data((item.id + "/" + file).utf8).venusDigest)
        if let image = UIImage(contentsOfFile: url.path) { return image }
        guard !needsLogin, let data = try? await service.cover(item), let image = UIImage(data: data) else { return nil }
        try? data.write(to: url, options: .atomic)
        return image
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
                    try? data.write(to: cacheURL, options: .atomic)
                }
            }
            lastRefresh = Date()
            refreshFailed = false
        } catch {
            if case RemoteFailure.expired = error { needsLogin = true }
            refreshFailed = true
        }
    }
}
