import Foundation

enum PerspectiveServiceError: Error {
    case invalidResponse
    case unavailable
    case requestFailed
}

struct PerspectiveService {
    enum FeedResponse {
        case updated(PerspectiveFeed, etag: String?)
        case notModified
    }

    let baseURL: URL
    private let session: URLSession
    private let api: RemoteAPI?

    init?(baseURL: String, api: RemoteAPI? = nil, session: URLSession = PerspectiveService.session) {
        guard let url = Self.httpsURL(URL(string: baseURL)), url.query == nil, url.fragment == nil else {
            return nil
        }
        self.baseURL = url
        self.api = url.host == RemoteAPI.base.host && (url.port ?? 443) == 443 ? api : nil
        self.session = session
    }

    func feed(etag: String?) async throws -> FeedResponse {
        var request = request(for: baseURL.appendingPathComponent("v1/perspective/feed"))
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        let (data, response) = try await send(request)
        if response.statusCode == 304, etag != nil { return .notModified }

        let feed: PerspectiveFeed = try decode(data, response: response, maximumSize: 256 * 1024)
        let ids = Set(feed.items.map(\.id))
        guard PerspectiveDate.isValidEdition(feed.editionDate), feed.items.count <= 50,
              ids.count == feed.items.count, ids.allSatisfy(PerspectiveItem.isValidID),
              feed.featuredId.map(ids.contains) ?? true else {
            throw PerspectiveServiceError.invalidResponse
        }
        return .updated(feed, etag: response.value(forHTTPHeaderField: "ETag"))
    }

    func detail(id: String) async throws -> PerspectiveDetail {
        guard PerspectiveItem.isValidID(id) else { throw PerspectiveServiceError.invalidResponse }
        let url = baseURL.appendingPathComponent("v1/perspective/items").appendingPathComponent(id)
        let (data, response) = try await send(request(for: url))
        if response.statusCode == 404 || response.statusCode == 410 { throw PerspectiveServiceError.unavailable }

        let detail: PerspectiveDetail = try decode(data, response: response, maximumSize: 512 * 1024)
        let body = detail.body.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let sourceUrl = Self.httpsURL(detail.sourceUrl)
        guard detail.id == id, body != nil || sourceUrl != nil else {
            throw PerspectiveServiceError.invalidResponse
        }
        return PerspectiveDetail(id: id, body: body, sourceUrl: sourceUrl)
    }

    static func httpsURL(_ url: URL?) -> URL? {
        guard let url, url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    func cover(_ item: PerspectiveItem) async throws -> Data {
        guard let name = item.coverFile, PerspectiveItem.isValidID(item.id),
              name.range(of: #"\A[a-f0-9]{24}\.(?:jpg|png|webp|gif|avif)\z"#, options: .regularExpression) != nil
        else { throw PerspectiveServiceError.unavailable }
        var req = request(for: baseURL.appendingPathComponent("venus_perspective/data/covers/\(item.id)/\(name)"))
        req.setValue("image/*", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await send(req)
        guard response.statusCode == 200, response.mimeType?.hasPrefix("image/") == true,
              bytes.count <= 8 * 1024 * 1024 else { throw PerspectiveServiceError.invalidResponse }
        return bytes
    }

    private func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        if let api { request.setValue("__Host-venus=" + api.cookie, forHTTPHeaderField: "Cookie") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw PerspectiveServiceError.invalidResponse }
        if response.statusCode == 401, api != nil { throw RemoteFailure.expired }
        return (data, response)
    }

    private func decode<Value: Decodable>(_ data: Data, response: HTTPURLResponse, maximumSize: Int) throws -> Value {
        guard response.statusCode == 200 else { throw PerspectiveServiceError.requestFailed }
        guard response.mimeType?.lowercased() == "application/json", data.count <= maximumSize else {
            throw PerspectiveServiceError.invalidResponse
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions.insert(.withFractionalSeconds)
            guard let date = formatter.date(from: value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected an RFC 3339 timestamp.")
            }
            return date
        }
        return try decoder.decode(Value.self, from: data)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: PerspectiveNoRedirect(), delegateQueue: nil)
    }()
}

private final class PerspectiveNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
