import Foundation
import VenusGPTProxy

fileprivate enum GPTProxyEvent: Sendable {
    case headers(Int, String?, String)
    case body(Data)
}

enum GPTProxyTransport {
    static let bundledSubscription = loadSubscription("GPTProxySubscription")
    static let presetCustomSubscription = loadSubscription("GPTCustomProxySubscription")

    private static func loadSubscription(_ name: String) -> String? {
        guard let file = Bundle.main.url(forResource: name, withExtension: "txt"),
              let contents = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return try? GPTProxySettings.validateSubscription(contents)
    }

    @MainActor
    static func readResponse(for request: URLRequest, route: GPTProxyRoute,
                             consume: @MainActor (GPTProxyBytes, Int, String?, String) async throws -> String) async throws -> String {
        let chat = request.url?.absoluteString == GPTModel.baseURL + "/chat/completions"
        guard chat || request.url?.absoluteString == GPTModel.baseURL + "/responses",
              request.httpMethod == "POST", let body = request.httpBody,
              let authorization = request.value(forHTTPHeaderField: "Authorization") else {
            throw ModelFailure("GPT 请求配置无效")
        }
        let timeoutMS = Int64(request.timeoutInterval * 1_000)
        return try await read(start: { sink in
            if chat { return GptproxyStart(route.subscription, route.regionCodes, authorization, body, timeoutMS, sink) }
            return GptproxyStartResponses(route.subscription, route.regionCodes, authorization, body, timeoutMS, sink)
        }, consume: consume)
    }

    @MainActor
    static func models(_ route: GPTProxyRoute, key: String) async throws -> [String] {
        try ModelValidation.validateKey(key)
        return try await read(start: { sink in
            GptproxyListModels(route.subscription, route.regionCodes, "Bearer " + key, sink)
        }, consume: { bytes, status, _, _ in
            var data = Data()
            var iterator = bytes.makeAsyncIterator()
            while let byte = try await iterator.next() {
                try Task.checkCancellation()
                data.append(byte)
            }
            if !(200...299).contains(status) {
                _ = try ModelWire.response(data, config: GPTModel.configuration, status: status)
            }
            do { return try GPTModel.conversationModels(from: data) }
            catch { throw ModelFailure("OpenAI 未返回有效的模型列表") }
        })
    }

    @MainActor
    private static func read<Result>(start: (GPTProxyReceiver) -> GptproxyCall?,
                                     consume: @MainActor (GPTProxyBytes, Int, String?, String) async throws -> Result) async throws -> Result {
        try Task.checkCancellation()
        let (stream, continuation) = AsyncThrowingStream<GPTProxyEvent, Error>.makeStream()
        guard let call = start(GPTProxyReceiver(continuation)) else { throw ModelFailure("GPT 代理无法启动") }
        defer { call.cancel() }
        var events = stream.makeAsyncIterator()
        let first = try await events.next()
        try Task.checkCancellation()
        guard case let .headers(status, mimeType, rateLimits)? = first else { throw ModelFailure("GPT 未返回 HTTP 响应") }
        return try await consume(GPTProxyBytes(events: events), status, mimeType, rateLimits)
    }

    static func probe(_ route: GPTProxyRoute, refresh: Bool = true) async throws -> GPTProxySnapshot {
        try Task.checkCancellation()
        let (stream, continuation) = AsyncThrowingStream<GPTProxySnapshot, Error>.makeStream()
        let receiver = GPTProxyProbeReceiver(continuation)
        guard let call = GptproxyProbe(route.subscription, route.regionCodes, refresh, receiver) else {
            throw ModelFailure("GPT 代理测试无法启动")
        }
        defer { call.cancel() }
        var events = stream.makeAsyncIterator()
        let result = try await events.next()
        try Task.checkCancellation()
        guard let result else { throw ModelFailure("GPT 代理未返回测速结果") }
        return result
    }

    static func allowance(_ route: GPTProxyRoute) async throws -> GPTProxyAllowance {
        try Task.checkCancellation()
        let (stream, continuation) = AsyncThrowingStream<GPTProxyAllowance, Error>.makeStream()
        let receiver = GPTProxyAllowanceReceiver(continuation)
        guard let call = GptproxyReadAllowance(route.subscription, receiver) else {
            throw ModelFailure("无法启动 VPN 额度查询")
        }
        defer { call.cancel() }
        var events = stream.makeAsyncIterator()
        let allowance = try await events.next()
        try Task.checkCancellation()
        guard let allowance else { throw ModelFailure("订阅未返回 VPN 额度") }
        return allowance
    }

    fileprivate static func failure(for code: String?) -> Error? {
        switch code ?? "" {
        case "": return nil
        case "cancelled": return CancellationError()
        case "timeout": return ModelFailure("GPT 请求超时")
        case "subscription": return ModelFailure("无法读取 GPT 代理订阅，请检查网络或订阅是否有效")
        case "nodes": return ModelFailure("GPT 代理订阅未返回有效的 Clash 配置")
        case "region_nodes": return ModelFailure("此订阅没有匹配所选地区的代理节点")
        case "allowance": return ModelFailure("此订阅没有提供 VPN 额度数据")
        case "route": return ModelFailure("所选地区的节点无法连接 OpenAI，请稍后重试")
        case "response_size": return ModelFailure("GPT 响应过大，请缩短输入")
        default: return ModelFailure("GPT 代理连接已中断，请重试")
        }
    }
}

private final class GPTProxyReceiver: NSObject, GptproxyResponseSinkProtocol {
    private let continuation: AsyncThrowingStream<GPTProxyEvent, Error>.Continuation

    init(_ continuation: AsyncThrowingStream<GPTProxyEvent, Error>.Continuation) {
        self.continuation = continuation
    }

    func headers(_ status: Int, contentType: String?, rateLimits: String?) {
        let mimeType = contentType?.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces)
        continuation.yield(.headers(status, mimeType, rateLimits ?? ""))
    }

    func bodyChunk(_ data: Data?) {
        if let data { continuation.yield(.body(data)) }
    }

    func finished(_ code: String?) {
        continuation.finish(throwing: GPTProxyTransport.failure(for: code))
    }
}

private final class GPTProxyProbeReceiver: NSObject, GptproxyProbeSinkProtocol {
    private let continuation: AsyncThrowingStream<GPTProxySnapshot, Error>.Continuation

    init(_ continuation: AsyncThrowingStream<GPTProxySnapshot, Error>.Continuation) {
        self.continuation = continuation
    }

    func probed(_ snapshot: String?, code: String?) {
        if let failure = GPTProxyTransport.failure(for: code) {
            continuation.finish(throwing: failure)
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let snapshot, let result = try? decoder.decode(GPTProxySnapshot.self, from: Data(snapshot.utf8)) else {
            continuation.finish(throwing: ModelFailure("无法读取代理测速结果"))
            return
        }
        continuation.yield(result)
        continuation.finish()
    }
}

struct GPTProxyAllowance: Sendable {
    let usedBytes: Int64?
    let totalBytes: Int64?
    let expiresAt: Date?

    var remainingBytes: Int64? {
        guard let usedBytes, let totalBytes, totalBytes > 0 else { return nil }
        return max(0, totalBytes - usedBytes)
    }
}

private final class GPTProxyAllowanceReceiver: NSObject, GptproxyAllowanceSinkProtocol {
    private let continuation: AsyncThrowingStream<GPTProxyAllowance, Error>.Continuation

    init(_ continuation: AsyncThrowingStream<GPTProxyAllowance, Error>.Continuation) {
        self.continuation = continuation
    }

    func allowance(_ used: Int64, total: Int64, expires: Int64, code: String?) {
        if let failure = GPTProxyTransport.failure(for: code) {
            continuation.finish(throwing: failure)
            return
        }
        continuation.yield(GPTProxyAllowance(
            usedBytes: used >= 0 ? used : nil,
            totalBytes: total >= 0 ? total : nil,
            expiresAt: expires > 0 ? Date(timeIntervalSince1970: TimeInterval(expires)) : nil
        ))
        continuation.finish()
    }
}

struct GPTProxyBytes: AsyncSequence {
    typealias Element = UInt8
    fileprivate let events: AsyncThrowingStream<GPTProxyEvent, Error>.Iterator

    func makeAsyncIterator() -> Iterator { Iterator(events: events) }

    struct Iterator: AsyncIteratorProtocol {
        fileprivate var events: AsyncThrowingStream<GPTProxyEvent, Error>.Iterator
        private var chunk: Data.Iterator?

        fileprivate init(events: AsyncThrowingStream<GPTProxyEvent, Error>.Iterator) {
            self.events = events
        }

        mutating func next() async throws -> UInt8? {
            while true {
                if let byte = chunk?.next() { return byte }
                guard let event = try await events.next() else { return nil }
                guard case let .body(bytes) = event else { throw ModelFailure("GPT 响应格式无效") }
                chunk = bytes.makeIterator()
            }
        }
    }
}
