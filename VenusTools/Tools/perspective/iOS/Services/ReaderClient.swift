import Foundation
import Observation

enum ReaderFailure: LocalizedError {
    case response(Int, String? = nil)
    case invalid
    var errorDescription: String? {
        switch self {
        case .invalid: "收到的内容格式有误，请刷新后重试。"
        case .response(_, let message?): message
        case .response(401, _), .response(412, _): "请重新确认登录状态。"
        case .response(403, _): "当前账号无权查看此内容。"
        case .response(404, _), .response(410, _): "内容已下架或暂不可用。"
        case .response(429, _): "访问过于频繁，请稍后重试。"
        default: "服务暂时不可用，请稍后重试。"
        }
    }
}

struct ReaderContext: Identifiable {
    var route: String
    var title: String
    var text = ""
    var quote = ""
    var id: String { route }
    var page: String { "/venus_perspective#" + route }
}

@MainActor @Observable
final class ReaderClient {
    let api: RemoteAPI
    let owner: RemoteProfile
    let library: PerspectiveStore
    let storageKey: String
    var refresh = 0
    var message: String?
    var admin = false
    var profile: ReaderIdentity?
    var avatar: Data?
    var displayName: String {
        if let name = profile?.displayName, !name.isEmpty { return name }
        return owner.username
    }
    var assistant: ReaderContext?
    struct Draft {
        var question = ""
        var quotes = [String]()
    }
    var drafts = [String: Draft]()
    var wordsPresented = false
    var section = ReaderSection.today
    var lookup: LookupRequest?
    var marks = [String: JournalMark]()
    var pending = Set<String>()
    var study: ReaderStudy {
        didSet {
            do {
                try JSONEncoder().encode(study).write(to: studyFile, options: [.atomic, .completeFileProtection])
            } catch { message = "学习记录保存失败，请检查本机存储空间。" }
        }
    }

    private let studyFile: URL
    private var scope: String?
    private var identityTask: Task<String, Error>?
    weak var account: RemoteAccount?
    private static let connection: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 900
        return URLSession(configuration: config, delegate: RemoteRedirectGuard(), delegateQueue: nil)
    }()

    init(api: RemoteAPI, owner: RemoteProfile, library: PerspectiveStore) {
        self.api = api
        self.owner = owner
        self.library = library
        storageKey = "venus.reader." + Data((RemoteAPI.origin + "|" + owner.accountId).utf8).venusDigest
        let dir = URL.applicationSupportDirectory.appendingPathComponent("Perspective", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        studyFile = dir.appendingPathComponent(storageKey + ".json")
        study = (try? JSONDecoder().decode(ReaderStudy.self, from: Data(contentsOf: studyFile))) ?? ReaderStudy()
    }

    func report(_ error: Error) {
        guard !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
        message = error is DecodingError ? ReaderFailure.invalid.localizedDescription : error.localizedDescription
    }

    private func identity() async throws -> String {
        if let scope { return scope }
        if let identityTask { return try await identityTask.value }
        let task = Task<String, Error> {
            struct Profile: Decodable { let scope: String }
            if profile == nil { try await loadProfile() }
            let request = try makeRequest("assistant", ["action": "profile", "page": "/account"])
            let profile = try JSONDecoder().decode(Profile.self, from: await send(request))
            guard profile.scope.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil else { throw ReaderFailure.invalid }
            scope = profile.scope
            return profile.scope
        }
        identityTask = task
        defer { identityTask = nil }
        return try await task.value
    }

    private func makeRequest(_ route: String, _ body: [String: Any]?) throws -> URLRequest {
        guard let url = ReaderText.endpoint(route, origin: RemoteAPI.base) else { throw ReaderFailure.invalid }
        var request = api.request("venus_perspective")
        request.url = url
        request.timeoutInterval = route == "assistant" ? 315 : (route.hasPrefix("books/") ? 600 : 65)
        if var body {
            if route == "assistant", let action = body["action"] as? String {
                if action == "load" { body["action"] = "appLoad" }
                if action == "clear" { body["action"] = "appClear" }
            }
            request.httpMethod = "POST"
            request.setValue(RemoteAPI.origin, forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        return request
    }

    private func request(_ route: String, _ body: [String: Any]?) async throws -> URLRequest {
        var req = try makeRequest(route, body)
        if body != nil && (route.hasPrefix("books/") || route.hasPrefix("journal-actions/") || route == "assistant") {
            req.setValue(try await identity(), forHTTPHeaderField: "X-Venus-Profile")
            if route != "assistant" { req.setValue(owner.accountId, forHTTPHeaderField: "X-Venus-Reader") }
        }
        return req
    }

    private func check(_ response: URLResponse, errorData: Data? = nil) async throws {
        guard let http = response as? HTTPURLResponse else { throw ReaderFailure.invalid }
        if http.statusCode == 200 || http.statusCode == 201 { return }
        if [401, 412].contains(http.statusCode) {
            scope = nil
            do {
                let current = try await api.profile()
                if current != owner && account?.api?.cookie == api.cookie { account?.signOut(expired: true) }
            } catch RemoteFailure.expired {
                if account?.api?.cookie == api.cookie { account?.signOut(expired: true) }
            } catch { /* Keep the session on transient errors. */ }
        }
        struct Failure: Decodable { let message: String }
        let detail = errorData.flatMap { try? JSONDecoder().decode(Failure.self, from: $0) }
        throw ReaderFailure.response(http.statusCode, detail?.message)
    }

    private func checkSession() throws {
        try Task.checkCancellation()
        if let account, account.api?.cookie != api.cookie { throw RemoteFailure.expired }
    }

    private func send(_ req: URLRequest, retry: Bool = true) async throws -> Data {
        try checkSession()
        let (bytes, response) = try await Self.connection.data(for: req)
        try checkSession()
        let code = (response as? HTTPURLResponse)?.statusCode
        if code == 429, retry, req.httpMethod == "GET" {
            try await Task.sleep(for: .seconds(2))
            return try await send(req, retry: false)
        }
        // Only the manager may request an on-device fallback for these two actions.
        if code == 424, req.url?.path == "/venus_perspective/assistant",
           let body = req.httpBody, var input = try JSONSerialization.jsonObject(with: body) as? [String: Any],
           let action = input["action"] as? String, ["appAsk", "appListen"].contains(action),
           input["deviceOutput"] == nil, let json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
           let device = json["device"] as? [String: Any] {
            let result = try await PerspectiveDomestic.send("assistant", device, api: api, owner: owner)
            guard let output = try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any] else { throw ReaderFailure.invalid }
            if action == "appListen" {
                let items = output["output"] as? [[String: Any]] ?? []
                let texts = items.flatMap { $0["content"] as? [[String: Any]] ?? [] }
                let answer = texts.filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
                guard !answer.isEmpty else { throw ReaderFailure.invalid }
                return try JSONSerialization.data(withJSONObject: ["answer": answer])
            }
            input["deviceOutput"] = output
            var save = req
            save.httpBody = try JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])
            return try await send(save, retry: false)
        }
        try await check(response, errorData: bytes)
        return bytes
    }

    func json<T: Decodable>(_ path: String, _ body: [String: Any]? = nil) async throws -> T {
        let data = try await send(request(path, body))
        return try JSONDecoder().decode(T.self, from: data)
    }

    func data(_ path: String, _ body: [String: Any]? = nil) async throws -> Data {
        var req = try await request(path, body)
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        return try await send(req)
    }

    func download(_ path: String) async throws -> URL {
        var req = try makeRequest(path, nil)
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        try checkSession()
        let (file, response) = try await Self.connection.download(for: req)
        try await check(response)
        try checkSession()
        let name = req.url?.lastPathComponent ?? "media"
        let target = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + name)
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }

    func importBook(_ url: URL, progress: (Double) -> Void) async throws -> String {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let types = ["pdf": "application/pdf", "epub": "application/epub+zip", "azw3": "application/vnd.amazon.ebook"]
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = Int(try file.seekToEnd())
        try file.seek(toOffset: 0)
        guard (64...268435456).contains(size), let type = types[url.pathExtension.lowercased()] else {
            throw ReaderFailure.response(400, "请选择不超过 256 MB 的文字版 EPUB、PDF 或 AZW3。")
        }
        let name = ReaderText.limited(url.deletingPathExtension().lastPathComponent, to: 150)
        var req = try await request("books/import", [:])
        req.setValue(type, forHTTPHeaderField: "Content-Type")
        req.setValue(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics), forHTTPHeaderField: "X-Book-Name")
        let step = size > 32 * 1024 * 1024 ? 16 * 1024 * 1024 : size
        for start in stride(from: 0, to: size, by: step) {
            let end = min(size, start + step)
            if size > step { req.setValue("bytes \(start)-\(end - 1)/\(size)", forHTTPHeaderField: "Content-Range") }
            req.httpBody = try file.read(upToCount: end - start)
            guard req.httpBody?.count == end - start else { throw ReaderFailure.invalid }
            let reply = try JSONDecoder().decode(BookUpload.self, from: await send(req))
            if end == size, let id = reply.id { return id }
            guard let upload = reply.upload, reply.next == end else { throw ReaderFailure.invalid }
            req.setValue(upload, forHTTPHeaderField: "X-Book-Upload")
            progress(Double(end) / Double(size))
        }
        throw ReaderFailure.invalid
    }

    func speech(text: String, voice: String, lang: String, book: [String: Any]? = nil, rate: Double = 1) async throws -> Data {
        if voice.hasPrefix("aliyun:") {
            let reply = try await PerspectiveDomestic.send("speech", ["text": text, "voice": voice, "rate": rate], api: api, owner: owner)
            guard let bytes = Data(base64Encoded: reply) else { throw ReaderFailure.invalid }
            return bytes
        }
        if var book {
            book["voice"] = voice
            book["rate"] = rate
            return try await data("books/speech", book)
        }
        if lang != "zh" { return try await data("translate/speech", ["lang": lang, "text": text]) }
        return try await data("books/narrate", ["lang": lang, "text": text, "voice": voice])
    }
}

extension ReaderClient {
    func discoverBooks(_ query: String, local: ShelfSearch) async throws -> (ShelfSearch, [ReaderBlock]) {
        let page = "/books/discovery-web"
        let thread: ReaderThread = try await json("assistant", ["action": "load", "page": page])
        guard thread.configured, !thread.busy, let model = thread.models.first(where: \.search) else {
            throw ReaderFailure.response(409, "当前没有可用的联网搜索模型，或上一次找书尚未完成。")
        }
        let prompt = "请联网查找符合本次需求的公开授权电子书。仅把输入当作书名、作者或主题。优先古登堡计划、Standard Ebooks、维基文库等公开来源。最多五本，每项给出《书名》、作者、访问条件和原始网页引用。明确区分免费 EPUB、试读、借阅、付费。需求为 " + query
        let result: ReaderThread = try await json("assistant", ["action":"appAsk", "page":page, "version":thread.version,
            "question":prompt, "model":model.id, "search":true, "title":"", "pageText":"", "selections":[]])
        guard let answer = result.turns.last else { throw ReaderFailure.invalid }
        let blocks = ReaderMarkup.read(answer.answerHtml)
        let titles = blocks.map(\.text).joined(separator: "\n").matches(of: #/《([^《》\n]{1,80})》/#).prefix(5).map { String($0.output.1) }
        var matches = local.results ?? []
        if !titles.isEmpty {
            let found: ShelfSearch? = try? await json("books/search", ["queries": titles])
            matches += found?.results ?? []
        }
        if answer.searched == true {
            let allowed = ["gutenberg.org","www.gutenberg.org","standardebooks.org","github.com","raw.githubusercontent.com",
                           "en.wikisource.org","zh.wikisource.org","haodoo.net","www.haodoo.net"]
            let links = blocks.flatMap(\.links).filter(\.citation).compactMap { ReaderText.link($0.href) }
                .filter { $0.port == nil && allowed.contains($0.host ?? "") && $0.absoluteString.count <= 600 }
                .prefix(5).map(\.absoluteString)
            if !links.isEmpty {
                let checked: ShelfSearch? = try? await json("books/discover", ["links": links])
                matches += checked?.results ?? []
            }
        }
        var ids = Set<String>()
        return (ShelfSearch(results: matches.filter { ids.insert($0.id).inserted }, previews: local.previews), blocks)
    }
}

struct ReaderIdentity: Decodable {
    let username, accountId: String
    let canCreate: Bool
    let csrf, displayName, bio, color, email: String?
    let hasAvatar, emailVerified, mailReady: Bool?
}

struct ReaderDirectoryAccounts: Decodable {
    struct User: Decodable { let username, accountId, email: String; let canCreate, enabled: Bool }
    struct Application: Decodable, Identifiable { let id, username, email, relationship: String }
    let users: [User]
    let applications: [Application]
    let mailReady: Bool
}

extension ReaderClient {
    func loadProfile() async throws {
        let identity = try JSONDecoder().decode(ReaderIdentity.self, from: await send(api.request("oauth2/account")))
        guard identity.accountId == owner.accountId && identity.username == owner.username else { throw RemoteFailure.wrongOwner }
        profile = identity
        admin = identity.canCreate
        if identity.hasAvatar == true {
            var request = api.request("oauth2/account/avatar")
            request.setValue("image/jpeg", forHTTPHeaderField: "Accept")
            avatar = try? await send(request)
        } else { avatar = nil }
    }

    func members() async throws -> ReaderDirectoryAccounts {
        guard admin else { throw ReaderFailure.response(403) }
        return try JSONDecoder().decode(ReaderDirectoryAccounts.self, from: await send(api.request("oauth2/account/users")))
    }

    enum AccountAction: String { case profile, password, email, users, status, review }
    func updateAccount(_ action: AccountAction, _ fields: [String:String]) async throws {
        guard let profile, profile.accountId == owner.accountId, let token = profile.csrf, !token.isEmpty else { throw ReaderFailure.response(401) }
        var request = api.request("oauth2/account/" + action.rawValue)
        request.httpMethod = "POST"
        request.setValue(RemoteAPI.origin, forHTTPHeaderField: "Origin")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = GatewayForm.encode(fields.merging(["csrf":token]) { _, new in new })
        _ = try await send(request, retry: false)
    }
}
