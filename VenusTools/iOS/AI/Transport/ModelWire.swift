import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum ModelResponsePhase: String {
    case waiting, thinking, responding, validating
}

struct ModelWebReply {
    struct Citation {
        let title: String
        let url: URL
        let endIndex: Int
    }

    let text: String
    let citations: [Citation]

    static func managerReply(_ data: Data) throws -> Self {
        struct Payload: Decodable {
            struct Source: Decodable { let title: String; let url: String }
            let text: String
            let sources: [Source]
        }
        guard data.count <= 96_000, let result = try? JSONDecoder().decode(Payload.self, from: data),
              !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              result.text.count <= 5000, (1...6).contains(result.sources.count) else {
            throw ModelFailure("联网搜索未取得可核实的资料。")
        }
        var seen = Set<URL>()
        let citations = try result.sources.map { source in
            guard let url = ModelWire.webURL(source.url), seen.insert(url).inserted else {
                throw ModelFailure("联网搜索返回的来源无效，无法核实最新信息。")
            }
            let title = source.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return Citation(title: title.isEmpty ? (url.host ?? "网页") : String(title.prefix(120)),
                            url: url, endIndex: result.text.unicodeScalars.count)
        }
        return Self(text: result.text, citations: citations)
    }

    var promptContext: String {
        let references = citations.enumerated().map { index, citation in
            ["id": String(index + 1), "title": citation.title, "url": citation.url.absoluteString]
        }
        let evidence: [String: Any] = ["excerpts": String(text.prefix(5000)), "sources": references]
        guard let encoded = try? JSONSerialization.data(withJSONObject: evidence) else { return "" }
        return String(decoding: encoded, as: UTF8.self)
    }

    func appendingSources(to text: String) -> String {
        var used = Set<URL>()
        let unique = citations.filter { used.insert($0.url).inserted }.prefix(6)
        guard !unique.isEmpty else { return text + "\n\n本轮网页检索没有返回可引用来源。" }
        let links = unique.enumerated().map { index, citation in
            let title = citation.title.components(separatedBy: CharacterSet(charactersIn: "\\[]\n\r")).joined(separator: " ")
            let url = citation.url.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            return "\(index + 1). [\(title)](\(url))"
        }
        return text + "\n\n**网页来源**\n\n" + links.joined(separator: "\n")
    }
}

enum TavilySearchWire {
    private struct Response: Decodable {
        struct Result: Decodable {
            let title: String
            let url: String
            let content: String
        }
        let results: [Result]
    }

    static func request(query: String, key: String) throws -> URLRequest {
        let normalized = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !normalized.isEmpty else { throw ModelFailure("请先输入本轮联网查询的文字") }
        try ModelValidation.validateKey(key)
        let endpoint = URL(string: "https://api.tavily.com/search")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "query": String(normalized.prefix(400)), "search_depth": "basic", "max_results": 5,
            "include_answer": false, "include_raw_content": false
        ])
        return request
    }

    static func response(_ data: Data, status: Int) throws -> ModelWebReply {
        switch status {
        case 200: break
        case 401, 403: throw ModelFailure("联网检索鉴权失败，请检查 Tavily API Key")
        case 429: throw ModelFailure("网页检索请求过多，请稍后再试")
        case 432, 433: throw ModelFailure("网页检索额度已达上限，请检查 Tavily 用量")
        default: throw ModelFailure("网页检索暂不可用（HTTP \(status)），可重试或关闭联网")
        }
        guard data.count <= 512_000, let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw ModelFailure("网页检索返回了无法读取的数据")
        }
        var used = Set<URL>()
        var text = ""
        var citations: [ModelWebReply.Citation] = []
        for result in response.results where citations.count < 5 {
            guard let url = ModelWire.webURL(result.url), used.insert(url).inserted else { continue }
            let title = result.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let label = title.isEmpty ? (url.host ?? "网页") : String(title.prefix(120))
            let excerpt = result.content.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !text.isEmpty { text += "\n\n" }
            text += label + "\n" + String(excerpt.prefix(700))
            citations.append(.init(title: label, url: url, endIndex: text.unicodeScalars.count))
        }
        return ModelWebReply(text: text, citations: citations)
    }
}

enum ModelWire {
    #if canImport(Darwin)
    @MainActor
    static func readResponse(for request: URLRequest, configuration: URLSessionConfiguration, delegate: URLSessionTaskDelegate?,
                             consume: @MainActor (URLSession.AsyncBytes, URLResponse) async throws -> String) async throws -> String {
        try Task.checkCancellation()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        // bytes(for:) handles cancellation while waiting for headers. After that,
        // cancel the data task to wake a suspended reader without invalidating its session.
        let (bytes, response) = try await session.bytes(for: request)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await consume(bytes, response)
        } onCancel: {
            bytes.task.cancel()
        }
    }
    #endif

    static func request(_ config: ModelConfiguration, key: String?, system: String, prompt: String,
                        imageJPEGs: [Data] = [], deadline: TimeInterval = 60, webSearch: Bool = false,
                        managerGPT: Bool = false, managerDomestic: Bool = false) throws -> URLRequest {
        try ModelValidation.validate(config, among: [])
        let aliyunWebSearch = webSearch && supportsAliyunWebSearch(config)
        if webSearch, !aliyunWebSearch, !supportsWebSearch(config) { throw ModelFailure("请选择支持联网搜索的模型") }
        guard config.execution != .onDevice else { throw ModelFailure("本机模型不使用网络请求") }
        guard imageJPEGs.isEmpty || config.adapter == .openAI else { throw ModelFailure("此接口不支持图片消息") }
        try ModelValidation.validateKey(key ?? "")
        guard !managerGPT || (config.id == GPTModel.id && key == nil) else { throw ModelFailure("Manager 仅代调内置 GPT") }
        guard !managerDomestic || (!managerGPT && key == nil && config.adapter == .openAI &&
            (AliyunModels.compatibleURL(config.baseURL) != nil || config.baseURL == AliyunModels.tencentBaseURL))
        else { throw ModelFailure("Manager 仅代调已配置的国内文字模型") }
        if config.requiresKey, !managerGPT, !managerDomestic, key?.isEmpty != false {
            throw ModelFailure(config.id == GPTModel.id ? "请在设置 → GPT 中填写 OpenAI API Key" : "此配置缺少密钥，请在设置中填写")
        }
        let root = config.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let g = config.generation
        var body: [String: Any]
        var address: String
        switch config.adapter {
        case .openAI where usesResponses(config, webSearch: webSearch):
            address = root + "/responses"
            var content: [[String: Any]] = [["type": "input_text", "text": prompt]]
            content += imageJPEGs.map { jpeg in
                var part = ["type": "input_image", "image_url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]
                if !aliyunWebSearch { part["detail"] = "auto" }
                return part
            }
            body = ["model": config.modelID, "instructions": system,
                    "input": [["role": "user", "content": content]], "stream": g.stream, "store": false]
            if let tokens = g.maxTokens { body["max_output_tokens"] = aliyunWebSearch ? max(16, tokens) : tokens }
            if let effort = g.reasoningEffort ?? (aliyunWebSearch ? ModelReasoningEffort.none : nil) {
                body["reasoning"] = ["effort": effort.rawValue]
            }
            if webSearch {
                body["tools"] = [["type": "web_search"]]
                body["tool_choice"] = "required"
            }
        case .openAI:
            address = root + "/chat/completions"
            var userMessage: [String: Any] = ["role": "user", "content": prompt]
            if !imageJPEGs.isEmpty {
                let images: [[String: Any]] = imageJPEGs.map { jpeg in
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]]
                }
                userMessage["content"] = [["type": "text", "text": prompt]] + images
            }
            let role = config.id == GPTModel.id ? GPTModel.instructionRole(for: config.modelID) : "system"
            body = ["model": config.modelID, "messages": [["role": role, "content": system], userMessage], "stream": g.stream]
            if let model = AliyunModels.model(config.id) {
                if g.stream { body["stream_options"] = ["include_usage": true] }
                for (key, value) in model.reasoningParameters(g.reasoningEffort) { body[key] = value }
            } else if managerDomestic && g.stream {
                body["stream_options"] = ["include_usage": true]
            }
            if managerDomestic, config.baseURL == AliyunModels.tencentBaseURL, let effort = g.reasoningEffort {
                body["reasoning_effort"] = effort == ModelReasoningEffort.none && config.modelID.hasPrefix("hy4")
                    ? "no_think" : effort.rawValue
            }
            if config.id == GPTModel.id {
                body["store"] = false
                if g.stream { body["stream_options"] = ["include_usage": true] }
                if let effort = g.reasoningEffort { body["reasoning_effort"] = effort.rawValue }
            }
            if let n = g.maxTokens { body[g.tokenField] = n }
            if let t = g.temperature { body["temperature"] = t }
            if let p = g.topP { body["top_p"] = p }
            if !g.stop.isEmpty { body["stop"] = g.stop }
            if g.jsonOutput { body["response_format"] = ["type": "json_object"] }
        case .anthropic:
            address = root + "/messages"
            body = ["model": config.modelID, "system": system, "messages": [["role": "user", "content": prompt]], "max_tokens": g.maxTokens ?? 1024, "stream": g.stream]
            if !g.stop.isEmpty { body["stop_sequences"] = g.stop }
        case .gemini:
            guard config.modelID.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else { throw ModelFailure("Gemini 模型标识包含不支持的路径字符") }
            address = root + "/models/" + config.modelID + (g.stream ? ":streamGenerateContent?alt=sse" : ":generateContent")
            body = ["systemInstruction": ["parts": [["text": system]]], "contents": [["role": "user", "parts": [["text": prompt]]]]]
            var generation: [String: Any] = [:]
            if let n = g.maxTokens { generation["maxOutputTokens"] = n }
            if let t = g.temperature { generation["temperature"] = t }
            if let p = g.topP { generation["topP"] = p }
            if !g.stop.isEmpty { generation["stopSequences"] = g.stop }
            if g.jsonOutput { generation["responseMimeType"] = "application/json" }
            if !generation.isEmpty { body["generationConfig"] = generation }
        case .mlx, .transcription: throw ModelFailure("此配置不支持文字对话，请选择文字模型")
        }
        if managerGPT { body["service_tier"] = g.fast == true ? "fast" : "default" }
        guard let url = URL(string: address) else { throw ModelFailure("服务地址无效") }
        var request = URLRequest(url: url, timeoutInterval: min(Double(config.timeoutSeconds), deadline))
        request.httpMethod = "POST"; request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if config.requiresKey, let key {
            switch config.adapter {
            case .openAI: request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            case .anthropic: request.setValue(key, forHTTPHeaderField: "x-api-key")
            case .gemini: request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            case .mlx, .transcription: break
            }
        }
        if config.adapter == .anthropic { request.setValue(config.apiVersion, forHTTPHeaderField: "anthropic-version") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func response(_ data: Data, config: ModelConfiguration, status: Int, webSearch: Bool = false) throws -> String {
        guard data.count <= 2_000_000 else { throw ModelFailure("响应过大，请降低输出上限") }
        guard (200...299).contains(status) else {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let error = object?["error"] as? [String: Any]
            let code = (error?["code"] as? String ?? error?["type"] as? String ?? object?["code"] as? String ?? "").lowercased()
            if config.id == GPTModel.id, status == 403, code == "unsupported_country_region_territory" {
                throw ModelFailure("OpenAI 不支持当前出口地区（403），请检查代理节点")
            }
            if AliyunModels.contains(config.id) {
                if code.contains("freetieronly") {
                    throw ModelFailure("此模型免费额度已用尽或到期，请在阿里云控制台查看额度或切换模型")
                }
                if code.contains("arrearage") || code.contains("insufficient_balance") || code.contains("insufficientquota") {
                    throw ModelFailure("阿里云账户余额或额度不足，请在控制台查看或切换模型")
                }
            }
            switch status {
            case 401, 403: throw ModelFailure("鉴权失败（\(status)），请检查密钥和模型权限")
            case 402: throw ModelFailure("服务余额不足（402），请检查服务商账户")
            case 429:
                if code == "gpt_balance_exhausted" {
                    throw ModelFailure("Manager 的 OpenAI API 余额已用完，请切换到国内模型或联系管理员充值。", retryable: false)
                }
                if code == "gpt_quota_exceeded" {
                    throw ModelFailure("Manager 的 OpenAI API 额度不足，请切换到国内模型或联系管理员检查额度。", retryable: false)
                }
                if code.contains("quota") || code.contains("balance") { throw ModelFailure("服务额度或余额不足（429），请检查服务商账户") }
                throw ModelFailure("服务限流（429），请稍后重试并检查额度")
            case 404: throw ModelFailure("模型或接口不存在（404），请检查模型 ID 和 API 根路径")
            case 300...399: throw ModelFailure("服务返回重定向，已停止请求，请检查 API 根地址")
            case 500...599: throw ModelFailure("模型服务暂不可用（\(status)），稍后重试")
            default: throw ModelFailure("服务拒绝请求（\(status)），请核对模型、协议和参数")
            }
        }
        if config.generation.stream { return try stream(data, config: config, webSearch: webSearch) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["error"] == nil || object["error"] is NSNull else { throw ModelFailure("服务未返回有效模型 JSON 响应") }
        let text = try usesResponses(config, webSearch: webSearch) ? responsesContent(object) : content(object, adapter: config.adapter)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ModelFailure("模型返回了空结果或不兼容格式") }
        return text
    }

    static func usesResponses(_ config: ModelConfiguration, webSearch: Bool = false) -> Bool {
        (config.id == GPTModel.id && (webSearch || GPTModel.usesResponses(config.modelID))) ||
            (webSearch && supportsAliyunWebSearch(config))
    }

    static func supportsWebSearch(_ config: ModelConfiguration) -> Bool {
        guard config.id == GPTModel.id, config.adapter == .openAI, !config.modelID.hasPrefix("ft:") else { return false }
        let parts = config.modelID.split(separator: "-")
        return !parts.contains("chat") && !parts.contains("codex")
    }

    static func managerSearchModel(_ config: ModelConfiguration, managerGPT: Bool) throws -> String {
        if managerGPT, config.id == GPTModel.id, GPTModel.permitsManagedModel(config.modelID),
           !config.modelID.localizedCaseInsensitiveContains("astra") {
            return config.modelID
        }
        if config.baseURL == AliyunModels.tencentBaseURL, config.id == AliyunModels.managedID(config.modelID),
           config.execution == .thirdParty, config.adapter == .openAI, config.credentialRef == nil {
            return config.modelID
        }
        guard let model = AliyunModels.model(config.id), model.code == config.modelID,
              config.execution == .thirdParty, AliyunModels.compatibleURL(config.baseURL) != nil else {
            throw ModelFailure("当前模型无法联网搜索。请切换到 Manager 托管的 GPT 或国内模型。", retryable: false)
        }
        return model.code
    }

    static func supportsAliyunWebSearch(_ config: ModelConfiguration) -> Bool {
        guard config.execution == .thirdParty, config.adapter == .openAI, config.textCapable, config.requiresKey,
              let model = AliyunModels.model(config.id), model.code == config.modelID,
              model.code == "qwen4-max",
              let host = AliyunModels.compatibleURL(config.baseURL)?.host else { return false }
        if host == "dashscope.aliyuncs.com" { return true }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 5, !labels[0].isEmpty,
              labels.suffix(3).elementsEqual(["maas", "aliyuncs", "com"]) else { return false }
        return ["cn-beijing", "us-east-1"].contains(labels[1])
    }

    fileprivate static func responsesContent(_ object: [String: Any]) throws -> String {
        guard object["status"] as? String == "completed" else {
            if (object["incomplete_details"] as? [String: Any])?["reason"] as? String == "max_output_tokens" {
                throw ModelFailure("输出被截断，请增加输出上限或缩短输入")
            }
            throw ModelFailure("模型响应未完整结束")
        }
        return responseTextBlocks(object).compactMap { $0["text"] as? String }.joined()
    }

    private static func responseTextBlocks(_ object: [String: Any]) -> [[String: Any]] {
        let items = object["output"] as? [[String: Any]] ?? []
        return items.filter { $0["type"] as? String == "message" && $0["role"] as? String == "assistant" }
            .flatMap { $0["content"] as? [[String: Any]] ?? [] }.filter { $0["type"] as? String == "output_text" }
    }

    static func webReply(_ object: [String: Any], aliyun: Bool = false) throws -> ModelWebReply {
        let searchCalls = completedWebSearchCalls(in: object)
        guard object["status"] as? String == "completed", !searchCalls.isEmpty else {
            throw ModelFailure("模型未完成联网搜索，请重试")
        }
        if aliyun { return try aliyunWebReply(text: responsesContent(object), searchCalls: searchCalls) }

        var text = ""
        var offset = 0
        var citations: [ModelWebReply.Citation] = []
        for block in responseTextBlocks(object) {
            guard let value = block["text"] as? String else { continue }
            let count = value.unicodeScalars.count
            for annotation in block["annotations"] as? [[String: Any]] ?? [] {
                guard annotation["type"] as? String == "url_citation", let address = annotation["url"] as? String,
                      let url = webURL(address), let host = url.host else { continue }
                let end = annotation["end_index"] as? Int ?? count
                let title = (annotation["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? host
                citations.append(.init(title: String(title.prefix(180)), url: url, endIndex: offset + min(max(0, end), count)))
            }
            text += value
            offset += count
        }
        return ModelWebReply(text: text, citations: citations.sorted { $0.endIndex < $1.endIndex })
    }

    fileprivate static func isCompletedWebSearchCall(_ item: [String: Any]) -> Bool {
        item["type"] as? String == "web_search_call" && item["status"] as? String == "completed"
    }

    fileprivate static func completedWebSearchCalls(in response: [String: Any]) -> [[String: Any]] {
        (response["output"] as? [[String: Any]] ?? []).filter(isCompletedWebSearchCall)
    }

    fileprivate static func aliyunWebReply(text: String, searchCalls: [[String: Any]]) throws -> ModelWebReply {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ModelFailure("百炼未返回网页摘要，请重试")
        }
        let endIndex = text.unicodeScalars.count
        var used = Set<URL>()
        var citations: [ModelWebReply.Citation] = []
        for call in searchCalls {
            let action = call["action"] as? [String: Any]
            for source in action?["sources"] as? [[String: Any]] ?? [] {
                guard source["type"] as? String == "url", let address = source["url"] as? String,
                      let url = webURL(address), let host = url.host, used.insert(url).inserted else { continue }
                let title = (source["title"] as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
                citations.append(.init(title: title.isEmpty ? host : String(title.prefix(180)), url: url, endIndex: endIndex))
                if citations.count == 6 { return ModelWebReply(text: text, citations: citations) }
            }
        }
        guard !citations.isEmpty else { throw ModelFailure("百炼未返回可核对的网页来源，请重试") }
        return ModelWebReply(text: text, citations: citations)
    }

    static func webURL(_ address: String) -> URL? {
        guard address.count <= 2048, let url = URL(string: address), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func content(_ object: [String: Any], adapter: ModelAdapter) throws -> String {
        switch adapter {
        case .openAI:
            guard let first = (object["choices"] as? [[String: Any]])?.first else { return "" }
            if first["finish_reason"] as? String == "length" { throw ModelFailure("输出被截断，请增加输出上限或缩短输入") }
            if first["finish_reason"] as? String == "content_filter" { throw ModelFailure("服务中断了此回复，请调整输入；本轮属性未应用") }
            let message = (first["message"] as? [String: Any]) ?? (first["delta"] as? [String: Any]) ?? [:]
            if let value = message["content"] as? String { return value }
            return (message["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        case .anthropic:
            if object["stop_reason"] as? String == "max_tokens" || (object["delta"] as? [String: Any])?["stop_reason"] as? String == "max_tokens" { throw ModelFailure("输出被截断，请增加输出上限或缩短输入") }
            if object["type"] as? String == "error" { throw ModelFailure("模型流返回错误，请检查配置后重试") }
            if object["type"] as? String == "content_block_start", let block = object["content_block"] as? [String: Any], block["type"] as? String == "text" { return block["text"] as? String ?? "" }
            if let delta = object["delta"] as? [String: Any], delta["type"] as? String == "text_delta" { return delta["text"] as? String ?? "" }
            return (object["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        case .gemini:
            guard let candidate = (object["candidates"] as? [[String: Any]])?.first else { return "" }
            if candidate["finishReason"] as? String == "MAX_TOKENS" { throw ModelFailure("输出被截断，请增加输出上限或缩短输入") }
            return ((candidate["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []).filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        case .mlx, .transcription: return ""
        }
    }
    private static func stream(_ data: Data, config: ModelConfiguration, webSearch: Bool) throws -> String {
        var decoder = ModelStreamDecoder(adapter: config.adapter, responses: usesResponses(config, webSearch: webSearch),
                                         webSearch: webSearch, aliyunWebSearch: webSearch && supportsAliyunWebSearch(config))
        for byte in data { _ = try decoder.append(byte) }
        return try decoder.finish()
    }
}

/// Bytes may split UTF-8 characters or SSE lines. Only decoded content reaches callers.
struct ModelStreamDecoder {
    let adapter: ModelAdapter
    let responses: Bool
    let webSearch: Bool
    let aliyunWebSearch: Bool
    init(adapter: ModelAdapter, responses: Bool = false, webSearch: Bool = false, aliyunWebSearch: Bool = false) {
        self.adapter = adapter
        self.responses = responses
        self.webSearch = webSearch
        self.aliyunWebSearch = aliyunWebSearch
    }
    private var line = Data()
    private var dataLines: [String] = []
    private var byteCount = 0
    private var aliyunSearchCalls: [[String: Any]] = []
    private(set) var text = ""
    private(set) var packets = 0
    private(set) var usage: ModelTokenUsage?
    private(set) var webReply: ModelWebReply?
    private(set) var phase = ModelResponsePhase.waiting
    private var terminated = false

    mutating func append(_ byte: UInt8) throws -> Bool {
        byteCount += 1
        guard byteCount <= 2_000_000 else { throw ModelFailure("响应过大，请降低输出上限") }
        if byte != 10 { line.append(byte); return false }
        return try consumeLine()
    }
    private mutating func consumeLine() throws -> Bool {
        if line.last == 13 { line.removeLast() }
        guard let value = String(data: line, encoding: .utf8) else { throw ModelFailure("流式响应编码无效") }
        line.removeAll(keepingCapacity: true)
        if value.isEmpty { return try dispatch() }
        if value.hasPrefix("data:") { dataLines.append(String(value.dropFirst(5)).trimmingCharacters(in: .whitespaces)) }
        return false
    }
    private mutating func dispatch() throws -> Bool {
        guard !dataLines.isEmpty else { return false }
        let value = dataLines.joined(separator: "\n"); dataLines.removeAll(keepingCapacity: true)
        guard !terminated else { return false }
        if value == "[DONE]", adapter == .openAI, !responses { terminated = true; return true }
        guard let bytes = value.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              object["error"] == nil || object["error"] is NSNull else { throw ModelFailure("流式响应包含错误或无效片段") }
        if responses { return try dispatchResponse(object) }
        if let value = ModelTokenUsage.decode(object) { usage = value }
        let content = try ModelWire.content(object, adapter: adapter)
        if !content.isEmpty { phase = .responding }
        else if text.isEmpty,
                let choices = object["choices"] as? [[String: Any]],
                choices.contains(where: { choice in
                    let delta = choice["delta"] as? [String: Any]
                    return !(delta?["reasoning_content"] as? String ?? "").isEmpty
                }) { phase = .thinking }
        text += content; packets += 1
        if adapter == .gemini, let candidates = object["candidates"] as? [[String: Any]], candidates.first?["finishReason"] as? String == "STOP" { terminated = true }
        if adapter == .anthropic, object["type"] as? String == "message_stop" { terminated = true }
        return true
    }

    private mutating func dispatchResponse(_ object: [String: Any]) throws -> Bool {
        switch object["type"] as? String {
        case "response.output_text.delta":
            text += object["delta"] as? String ?? ""
            phase = .responding
        case "response.output_item.added":
            if text.isEmpty, (object["item"] as? [String: Any])?["type"] as? String == "reasoning" { phase = .thinking }
        case "response.web_search_call.in_progress":
            if webSearch, text.isEmpty { phase = .thinking }
        case "response.output_item.done" where aliyunWebSearch:
            if let item = object["item"] as? [String: Any], ModelWire.isCompletedWebSearchCall(item) {
                aliyunSearchCalls.append(item)
            }
        case "response.completed", "response.incomplete", "response.failed":
            guard let response = object["response"] as? [String: Any] else { throw ModelFailure("流式响应缺少结束数据") }
            usage = ModelTokenUsage.decode(response)
            let finalText = try ModelWire.responsesContent(response)
            if aliyunWebSearch {
                // Bailian can send a terminal event with status and usage only.
                if !finalText.isEmpty { text = finalText }
                let searchCalls = ModelWire.completedWebSearchCalls(in: response) + aliyunSearchCalls
                webReply = try ModelWire.aliyunWebReply(text: text, searchCalls: searchCalls)
            } else {
                text = finalText
                if webSearch { webReply = try ModelWire.webReply(response) }
            }
            terminated = true
        case "error":
            throw ModelFailure("流式响应中断")
        default: return false
        }
        packets += 1
        return true
    }
    mutating func finish() throws -> String {
        if !line.isEmpty { _ = try consumeLine() }
        _ = try dispatch()
        guard terminated, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ModelFailure("流式响应未完整结束，未应用任务属性") }
        return text
    }
}

/// Extract only a top-level JSON message; never show raw attributes, protocol or reasoning.
enum ModelReplyPreview {
    /// Plain Markdown responses (recording analysis and web-only search).
    /// Streaming prefixes must not expose a partial thinking block.
    static func publicText(in output: String) -> String {
        var body = output.trimmingCharacters(in: .whitespacesAndNewlines)
        while !body.isEmpty {
            if "<think>".hasPrefix(body) { return "" }
            guard body.hasPrefix("<think>") else { return body }
            guard let end = body.range(of: "</think>") else { return "" }
            body = String(body[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    /// Summary chat may return ordinary prose even when JSON was requested.
    /// Keep task-editing proposals on the strict JSON path in TaskAI.
    static func summaryText(in output: String) -> String {
        guard let raw = visibleBody(in: output) else { return "" }
        if raw.hasPrefix("{") { return message(in: raw) }
        guard !raw.hasPrefix("[") else { return "" }
        return String(raw.prefix(2000))
    }

    static func finishedSummary(in output: String) throws -> String {
        guard let raw = visibleBody(in: output), !raw.isEmpty else { throw ModelFailure("模型没有返回有效回答") }
        if raw.hasPrefix("{") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                  let message = object["message"] as? String,
                  !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ModelFailure("模型回答格式无效，请重试") }
            return String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
        }
        guard !raw.hasPrefix("[") else { throw ModelFailure("模型回答格式无效，请重试") }
        return String(raw.prefix(2000))
    }

    private static func visibleBody(in output: String) -> String? {
        var raw = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("<think>") {
            guard let end = raw.range(of: "</think>") else { return nil }
            raw = String(raw[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if raw.hasPrefix("```") {
            guard let newline = raw.firstIndex(of: "\n") else { return nil }
            raw = String(raw[raw.index(after: newline)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.hasSuffix("```") { raw = String(raw.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return raw
    }

    static func message(in output: String, field: String = "message") -> String {
        var raw = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("<think>") {
            guard let end = raw.range(of: "</think>") else { return "" }
            raw = String(raw[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if raw.hasPrefix("```") {
            guard let newline = raw.firstIndex(of: "\n") else { return "" }
            raw = String(raw[raw.index(after: newline)...])
        }
        guard raw.first == "{" else { return "" }
        let chars = Array(raw)
        var depth = 0, index = 0, expectsKey = false
        while index < chars.count {
            let char = chars[index]
            if char == "\"" {
                let start = index; index += 1
                var escaped = false
                while index < chars.count {
                    if !escaped && chars[index] == "\"" { break }
                    if !escaped && chars[index] == "\\" { escaped = true } else { escaped = false }
                    index += 1
                }
                guard index < chars.count else { return "" }
                if depth == 1 && expectsKey {
                    let key = String(chars[start...index])
                    var next = index + 1
                    while next < chars.count && chars[next].isWhitespace { next += 1 }
                    guard next < chars.count, chars[next] == ":" else { return "" }
                    next += 1
                    while next < chars.count && chars[next].isWhitespace { next += 1 }
                    if (try? JSONDecoder().decode(String.self, from: Data(key.utf8))) == field {
                        guard next < chars.count && chars[next] == "\"" else { return "" }
                        return partialString(chars, from: next)
                    }
                    expectsKey = false
                }
            } else if char == "{" || char == "[" { depth += 1; if depth == 1 { expectsKey = true } }
            else if char == "}" || char == "]" { depth -= 1 }
            else if char == "," && depth == 1 { expectsKey = true }
            index += 1
        }
        return ""
    }
    private static func partialString(_ chars: [Character], from start: Int) -> String {
        var index = start + 1, escaped = false
        while index < chars.count {
            if !escaped && chars[index] == "\"" { break }
            if !escaped && chars[index] == "\\" { escaped = true } else { escaped = false }
            index += 1
        }
        // An unfinished escape or surrogate pair can occupy at most twelve characters.
        for dropped in 0...min(12, index - start - 1) {
            let end = index - dropped
            let candidate = String(chars[start..<end]) + "\""
            if let decoded = try? JSONDecoder().decode(String.self, from: Data(candidate.utf8)) { return String(decoded.prefix(2000)) }
        }
        return ""
    }
}

enum ModelTranscriptionWire {
    static func request(_ config: ModelConfiguration, key: String?, audio: Data, deadline: TimeInterval = 60, wav: Bool = false) throws -> URLRequest {
        try ModelValidation.validate(config, among: [])
        guard config.adapter == .transcription, !audio.isEmpty, audio.count <= 20_000_000 else { throw ModelFailure("请选择音频转写模型并提供 20 MB 以内的录音") }
        guard !config.modelID.contains("\r"), !config.modelID.contains("\n") else { throw ModelFailure("模型标识含无效控制字符") }
        try ModelValidation.validateKey(key ?? "")
        if config.requiresKey, key?.isEmpty != false { throw ModelFailure("语音转写配置缺少密钥") }
        let boundary = "Venus-" + UUID().uuidString
        var body = Data()
        func add(_ value: String) { body.append(Data(value.utf8)) }
        for (name, value) in [("model", config.modelID), ("response_format", "json")] {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"recording.\(wav ? "wav" : "m4a")\"\r\nContent-Type: \(wav ? "audio/wav" : "audio/mp4")\r\n\r\n")
        body.append(audio); add("\r\n--\(boundary)--\r\n")
        let root = config.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: root + "/audio/transcriptions") else { throw ModelFailure("语音转写地址无效") }
        var request = URLRequest(url: url, timeoutInterval: min(Double(config.timeoutSeconds), deadline))
        request.httpMethod = "POST"; request.httpBody = body
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        if config.requiresKey, let key { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        return request
    }
    static func response(_ data: Data, config: ModelConfiguration, status: Int) throws -> String {
        if !(200...299).contains(status) { return try ModelWire.response(data, config: config, status: status) }
        guard data.count <= 2_000_000, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["error"] == nil,
              let text = object["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ModelFailure("转写服务没有返回有效文字，请检查音频模型及接口") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
