import CryptoKit
import Foundation

enum RemoteFailure: Error {
    case expired, invalid, changed, unavailable, wrongOwner, forbidden
}

struct RemoteProfile: Codable, Equatable {
    let accountId: String
    let username: String
}

struct RemoteAPI {
    static let origin = "https://venus-domain.nat100.top"
    static let base = URL(string: origin)!
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 90
        return URLSession(configuration: config, delegate: RemoteRedirectGuard(), delegateQueue: nil)
    }()

    let cookie: String

    func request(_ path: String) -> URLRequest {
        var request = URLRequest(url: Self.base.appendingPathComponent(path))
        request.httpShouldHandleCookies = false
        request.setValue("__Host-venus=" + cookie, forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func send(_ request: URLRequest, canRetry: Bool = true) async throws -> Data {
        try Task.checkCancellation()
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RemoteFailure.invalid }
        if http.statusCode == 401 { throw RemoteFailure.expired }
        if http.statusCode == 410 && request.url?.path == "/oauth2/account/mcp-access" { throw RemoteFailure.changed }
        if http.statusCode == 403 { throw RemoteFailure.forbidden }
        if http.statusCode == 429 && canRetry {
            try await Task.sleep(for: .seconds(3))
            return try await send(request, canRetry: false)
        }
        guard http.statusCode == 200, http.mimeType == "application/json" else { throw RemoteFailure.unavailable }
        return data
    }

    func profile() async throws -> RemoteProfile {
        let data = try await send(request("oauth2/account"))
        return try JSONDecoder().decode(RemoteProfile.self, from: data)
    }

    func mcpAccess(owner: RemoteProfile, action: String? = nil, id: String? = nil) async throws -> MCPAccessReply {
        struct Identity: Decodable { let accountId: String; let csrf: String }
        let identity = try JSONDecoder().decode(Identity.self, from: await send(request("oauth2/account")))
        guard identity.accountId == owner.accountId else { throw RemoteFailure.wrongOwner }
        var req = request("oauth2/account/mcp-access")
        if let action, let id {
            var form = URLComponents()
            form.queryItems = [
                URLQueryItem(name: "accountId", value: owner.accountId), URLQueryItem(name: "csrf", value: identity.csrf),
                URLQueryItem(name: "action", value: action), URLQueryItem(name: "id", value: id)
            ]
            req.httpMethod = "POST"
            req.setValue(Self.origin, forHTTPHeaderField: "Origin")
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = form.percentEncodedQuery?.data(using: .utf8)
        }
        return try MCPAccessReply.decode(await send(req, canRetry: action == nil || action == "preview"))
    }

    struct ModelSetup: Decodable {
        let models: [String]
        let defaultModel: String
        let gptOptions: [String: ManagedGPT.Options]?
        let aliyun: String
        let domesticModels: [String]
        let transcriptionModels: [String]
    }

    func modelSetup(for owner: RemoteProfile) async throws -> ModelSetup {
        let data = try await keyPayload(for: owner, service: "model-keys")
        return try JSONDecoder().decode(ModelSetup.self, from: data)
    }

    func atlasKey(for owner: RemoteProfile) async throws -> String {
        struct Payload: Decodable { let amap: String }
        let data = try await keyPayload(for: owner, service: "atlas-key")
        return try JSONDecoder().decode(Payload.self, from: data).amap
    }

    func aliyunKey(for owner: RemoteProfile) async throws -> String {
        struct Payload: Decodable { let aliyun: String }
        let data = try await keyPayload(for: owner, service: "aliyun-key")
        return try JSONDecoder().decode(Payload.self, from: data).aliyun
    }

    private func keyPayload(for owner: RemoteProfile, service: String) async throws -> Data {
        struct Identity: Decodable {
            let accountId: String
            let username: String
            let csrf: String
        }
        struct Envelope: Decodable {
            let publicKey: Data
            let box: Data
        }
        let decoder = JSONDecoder()
        let identity = try decoder.decode(Identity.self, from: await send(request("oauth2/account")))
        guard identity.accountId == owner.accountId, identity.username == owner.username else { throw RemoteFailure.wrongOwner }
        let device = P256.KeyAgreement.PrivateKey()
        let publicKey = device.publicKey.x963Representation.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "csrf", value: identity.csrf),
            URLQueryItem(name: "accountId", value: identity.accountId),
            URLQueryItem(name: "device", value: publicKey)
        ]
        if service == "model-keys" { form.queryItems?.append(URLQueryItem(name: "catalog", value: "2")) }
        var req = request("oauth2/account/" + service)
        req.httpMethod = "POST"
        req.setValue(Self.origin, forHTTPHeaderField: "Origin")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form.percentEncodedQuery?.data(using: .utf8)
        let envelope = try decoder.decode(Envelope.self, from: await send(req))
        let server = try P256.KeyAgreement.PublicKey(x963Representation: envelope.publicKey)
        let secret = try device.sharedSecretFromKeyAgreement(with: server)
        let info = Data(("venus-" + service + "-v1/" + owner.accountId).utf8)
        let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(identity.csrf.utf8),
                                                sharedInfo: info, outputByteCount: 32)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.box), using: key, authenticating: info)
    }

    func gptRequest(_ original: URLRequest) throws -> URLRequest {
        guard let path = ["chat/completions", "responses"].first(where: {
            original.url?.absoluteString == GPTModel.baseURL + "/" + $0
        }) else { throw ModelFailure("不支持的 GPT 接口") }
        guard let body = original.httpBody, body.count <= 16 * 1024 * 1024 else {
            throw ModelFailure("GPT 请求超过 16 MB，请减少图片或缩短内容")
        }
        var req = request("oauth2/venus-gpt/v1/" + path)
        req.httpMethod = "POST"
        req.setValue(Self.origin, forHTTPHeaderField: "Origin")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = original.timeoutInterval
        req.httpBody = body
        return req
    }

    func logout() async {
        var req = request("oauth2/sign_out")
        req.httpMethod = "POST"
        req.setValue(Self.origin, forHTTPHeaderField: "Origin")
        _ = try? await Self.session.data(for: req)
    }

    struct Command: Encodable {
        let op: String
        var id: String?
        var base: Int?
        var parts: [[String]]?
        var hashes: [String]?
        var digest: String?
        var bytes: Data?
        var accountId: String?
        var preferences: Bool?
    }

    struct Response: Decodable {
        let preferences: Bool?
        let versions: [String: Int]?
        let version: Int?
        let conflict: Bool?
        let parts: [[String]]?
        let hashes: [String]?
        let bytes: Data?
    }

    func perform(_ command: Command, owner: String) async throws -> Response {
        var req = request("oauth2/venus-sync/v1")
        req.httpMethod = "POST"
        req.setValue(Self.origin, forHTTPHeaderField: "Origin")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = command
        body.accountId = owner
        req.httpBody = try JSONEncoder().encode(body)
        let data = try await send(req)
        return try JSONDecoder().decode(Response.self, from: data)
    }
}

final class RemoteRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension Data {
    var venusDigest: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}

/// Only publish a manifest after its JSON and all immutable files have reached Manager.
struct RemoteTransfer {
    let api: RemoteAPI
    let owner: String
    private let blockSize = 512 * 1024

    init(api: RemoteAPI, owner: String) {
        self.api = api
        self.owner = owner
    }

    func call(_ command: RemoteAPI.Command) async throws -> RemoteAPI.Response {
        try await api.perform(command, owner: owner)
    }

    func publish(_ local: RemoteRecord?, key: String, base: Int) async throws -> Int {
        var parts: [[String]] = []
        if let local {
            parts.append(try await upload(data: local.data, file: nil))
            for file in local.files {
                parts.append(try await upload(data: nil, file: file))
            }
        }
        let result = try await call(.init(op: "put", id: key, base: base, parts: parts))
        guard result.conflict != true else { throw RemoteFailure.changed }
        guard let version = result.version else { throw RemoteFailure.invalid }
        return version
    }

    private func upload(data: Data?, file: URL?) async throws -> [String] {
        let handle = try file.map { try FileHandle(forReadingFrom: $0) }
        defer { try? handle?.close() }
        func read(_ offset: Int) throws -> Data {
            if let data {
                guard offset < data.count else { return Data() }
                return data.subdata(in: offset..<min(offset + blockSize, data.count))
            }
            guard let handle else { throw RemoteFailure.invalid }
            try handle.seek(toOffset: UInt64(offset))
            return try handle.read(upToCount: blockSize) ?? Data()
        }
        var hashes: [String] = []
        while true {
            try Task.checkCancellation()
            let block = try read(hashes.count * blockSize)
            if block.isEmpty { break }
            hashes.append(block.venusDigest)
        }
        guard !hashes.isEmpty,
              let missing = try await call(.init(op: "missing", hashes: hashes)).hashes else { throw RemoteFailure.invalid }
        var pending = Set(missing)
        for (index, hash) in hashes.enumerated() where pending.remove(hash) != nil {
            let block = try read(index * blockSize)
            guard block.venusDigest == hash else { throw RemoteFailure.changed }
            _ = try await call(.init(op: "upload", digest: hash, bytes: block))
        }
        return hashes
    }

    private func block(_ digest: String) async throws -> Data {
        guard let data = try await call(.init(op: "download", digest: digest)).bytes,
              !data.isEmpty, data.count <= blockSize, data.venusDigest == digest else { throw RemoteFailure.invalid }
        return data
    }

    func metadata(_ hashes: [String]) async throws -> Data {
        guard !hashes.isEmpty, hashes.count <= 128 else { throw RemoteFailure.invalid }
        var data = Data()
        for digest in hashes { data.append(try await block(digest)) }
        return data
    }

    // Resume a partial file without trusting any cached bytes. Never expose a partial original.
    func restore(_ hashes: [String], to target: URL) async throws {
        guard !hashes.isEmpty else { throw RemoteFailure.invalid }
        let fm = FileManager.default
        let temp = URL.cachesDirectory.appendingPathComponent("VenusTransfer", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        let name = Data((owner + hashes.joined()).utf8).venusDigest
        let partial = temp.appendingPathComponent(name)
        let existing = fm.fileExists(atPath: target.path)
        let url = existing ? target : partial
        if !fm.fileExists(atPath: url.path) {
            try Data().write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
        }
        let handle: FileHandle
        if existing { handle = try FileHandle(forReadingFrom: url) }
        else { handle = try FileHandle(forUpdating: url) }
        defer { try? handle.close() }
        var offset: UInt64 = 0
        for digest in hashes {
            try Task.checkCancellation()
            let cached = try handle.read(upToCount: blockSize)
            if let cached, cached.venusDigest == digest {
                offset += UInt64(cached.count)
            } else {
                guard !existing else { throw RemoteFailure.invalid }
                let bytes = try await block(digest)
                try handle.seek(toOffset: offset)
                try handle.write(contentsOf: bytes)
                offset += UInt64(bytes.count)
            }
        }
        if existing {
            guard try handle.seekToEnd() == offset else { throw RemoteFailure.invalid }
        } else {
            try handle.truncate(atOffset: offset)
            try handle.close()
            try Task.checkCancellation()
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: partial, to: target)
        }
    }
}
