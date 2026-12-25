import Foundation
import SwiftUI

@MainActor
final class PerspectiveStore: ObservableObject {
    @Published private(set) var feed: PerspectiveFeed?
    @Published private(set) var isRefreshing = false
    @Published private(set) var refreshFailed = false
    @Published private(set) var needsLogin = false
    @Published private(set) var recent: [PerspectiveItem] = []

    let usesGateway: Bool
    let isPreview: Bool
    var isOfflineLibrary: Bool { usesGateway && !isPreview }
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
    private var recentURL: URL { cache.appendingPathComponent("recent.json") }
    private func detailURL(_ id: String) -> URL { cache.appendingPathComponent("item-" + id + ".json") }

    init(api: RemoteAPI?, owner: RemoteProfile?) {
        let configured = (Bundle.main.object(forInfoDictionaryKey: "VenusPerspectiveBaseURL") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseURL = configured.isEmpty ? RemoteAPI.origin : configured
        let scope = Data((baseURL + "|" + (owner?.accountId ?? "guest")).utf8).venusDigest
        cache = URL.cachesDirectory.appendingPathComponent("Perspective/" + scope, isDirectory: true)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        service = PerspectiveService(baseURL: baseURL, api: api)
        usesGateway = configured.isEmpty || baseURL == RemoteAPI.origin || baseURL == RemoteAPI.origin + "/"
        isPreview = usesGateway && owner == nil
        needsLogin = api == nil && usesGateway
        if isPreview {
            feed = PerspectivePreview.feed
        } else if usesGateway {
            // Older installations kept the index in feed.json. Only list articles with a local copy.
            let saved = (try? JSONDecoder().decode([PerspectiveItem].self, from: Data(contentsOf: recentURL)))
                ?? (try? JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: cacheURL)))?.feed.items ?? []
            recent = saved.filter {
                PerspectiveItem.isValidID($0.id) && FileManager.default.fileExists(atPath: detailURL($0.id).path)
            }
        } else if let service,
                  let data = try? Data(contentsOf: cacheURL),
                  let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
                  snapshot.baseURL == service.baseURL {
            feed = snapshot.feed
            etag = snapshot.etag
        }
    }

    func remember(_ reading: PerspectiveReading) {
        guard isOfflineLibrary, reading.isValid else { return }
        let source = PerspectiveService.httpsURL(reading.link.flatMap { URL(string: $0) })
        let detail = PerspectiveDetail(id: reading.id, body: reading.body, sourceUrl: source)
        var next = recent.filter { $0.id != reading.id }
        next.insert(reading.card, at: 0)
        let expired = next.count > 50 ? next.removeLast() : nil
        do {
            try JSONEncoder().encode(detail).write(to: detailURL(reading.id), options: .atomic)
            try JSONEncoder().encode(next).write(to: recentURL, options: .atomic)
            recent = next
            if let expired { try? FileManager.default.removeItem(at: detailURL(expired.id)) }
        } catch { /* Disk pressure must not interrupt online reading. */ }
    }

    func forget(_ id: String) {
        guard isOfflineLibrary, PerspectiveItem.isValidID(id) else { return }
        recent.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: detailURL(id))
        try? JSONEncoder().encode(recent).write(to: recentURL, options: .atomic)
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
        let url = detailURL(item.id)
        if isOfflineLibrary {
            guard let value = try? JSONDecoder().decode(PerspectiveDetail.self, from: Data(contentsOf: url)),
                  value.id == item.id else { throw PerspectiveServiceError.unavailable }
            return value
        }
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
        guard !isOfflineLibrary, !needsLogin, let data = try? await service.cover(item),
              let image = UIImage(data: data) else { return nil }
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
