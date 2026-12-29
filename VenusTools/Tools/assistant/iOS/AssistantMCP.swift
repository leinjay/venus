import Foundation

/// Each discovery or approved invocation has its own session. Never forward Venus cookies.
struct AssistantMCP {
    typealias Object = [String: Any]
    let endpoint: URL
    let token: String?
    private let session: URLSession
    private let version = "2025-06-18"
    private var sessionID: String?

    init(endpoint: URL, token: String?) {
        self.endpoint = endpoint
        self.token = token
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        session = URLSession(configuration: config, delegate: RemoteRedirectGuard(), delegateQueue: nil)
    }

    private mutating func send(_ method: String, params: Object = [:], id: Int? = nil) async throws -> Object {
        try Task.checkCancellation()
        var message: Object = ["jsonrpc": "2.0", "method": method, "params": params]
        message["id"] = id
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: message)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 || (id == nil && http.statusCode == 202) else {
            throw ModelFailure("MCP 连接失败，请检查服务器地址和授权")
        }
        if method == "initialize", let value = http.value(forHTTPHeaderField: "Mcp-Session-Id") {
            guard value.utf8.count <= 512, value.utf8.allSatisfy({ (33...126).contains($0) }) else { throw RemoteFailure.invalid }
            sessionID = value
        }
        guard let id else { return [:] }
        var data = Data()
        if http.mimeType == "text/event-stream" {
            var size = 0
            for try await line in bytes.lines {
                size += line.utf8.count
                guard size < 256 * 1024 else { throw ModelFailure("MCP 返回内容过大") }
                if line.hasPrefix("data:") {
                    data.append(contentsOf: line.dropFirst(5).utf8)
                } else if line.isEmpty, !data.isEmpty {
                    if let result = try result(data, id: id) { return result }
                    data.removeAll()
                }
            }
        } else {
            guard http.mimeType == "application/json" else { throw ModelFailure("MCP 响应格式不支持") }
            for try await byte in bytes {
                guard data.count < 256 * 1024 else { throw ModelFailure("MCP 返回内容过大") }
                data.append(byte)
            }
        }
        guard let output = try result(data, id: id) else { throw ModelFailure("MCP 未返回有效结果") }
        return output
    }

    private func result(_ data: Data, id: Int) throws -> Object? {
        guard let reply = try JSONSerialization.jsonObject(with: data) as? Object,
              reply["jsonrpc"] as? String == "2.0", reply["id"] as? Int == id else { return nil }
        guard let result = reply["result"] as? Object else { throw ModelFailure("MCP 请求被拒绝") }
        return result
    }

    private mutating func initialize() async throws {
        let reply = try await send("initialize", params: [
            "protocolVersion": version, "capabilities": [:], "clientInfo": ["name": "Venus", "version": "1.0"]
        ], id: 1)
        guard reply["protocolVersion"] as? String == version else { throw ModelFailure("MCP 协议版本不匹配") }
        _ = try await send("notifications/initialized")
    }

    mutating func discover() async throws -> [String] {
        defer { session.finishTasksAndInvalidate() }
        try await initialize()
        let reply = try await send("tools/list", id: 2)
        let tools = (reply["tools"] as? [Object] ?? []).compactMap { $0["name"] as? String }
        let names = Set(tools.filter { $0.range(of: #"^[a-zA-Z0-9_.-]{1,100}$"#, options: .regularExpression) != nil })
        guard !names.isEmpty else { throw ModelFailure("服务器没有可用的工具") }
        return Array(names.sorted().prefix(50))
    }

    mutating func call(_ request: AssistantRequest) async throws -> AssistantObservation {
        defer { session.finishTasksAndInvalidate() }
        let json = request.arguments["parameters"] ?? "{}"
        guard let parameters = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object else {
            throw ModelFailure("MCP 参数须为 JSON 对象")
        }
        try await initialize()
        let response = try await send("tools/call", params: ["name": request["name"], "arguments": parameters], id: 2)
        guard response["isError"] as? Bool != true else { throw ModelFailure("MCP 工具执行失败") }
        let text = (response["content"] as? [Object] ?? []).compactMap {
            $0["type"] as? String == "text" ? $0["text"] as? String : nil
        }.joined(separator: "\n")
        guard !text.isEmpty else { throw ModelFailure("MCP 工具未返回文本") }
        return .init(summary: "已调用 " + request["name"], evidence: String(text.prefix(8000)))
    }
}
