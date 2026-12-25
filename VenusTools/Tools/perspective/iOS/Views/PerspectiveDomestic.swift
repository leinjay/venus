import Foundation
import WebKit

/// Only the first-party reader can request speech or a structured assistant reply.
/// URLs, headers and credentials stay native. Subframes have no access.
@MainActor
final class PerspectiveDomestic: NSObject, WKScriptMessageHandlerWithReply {
    private let api: RemoteAPI
    private let owner: RemoteProfile
    private var running: [String: Task<Void, Never>] = [:]
    private var active = true

    init(api: RemoteAPI, owner: RemoteProfile) {
        self.api = api
        self.owner = owner
    }

    func stop() {
        active = false
        for task in running.values { task.cancel() }
    }

    private var current: Bool {
        active && ModelRegistry.shared.managerAPI?.cookie == api.cookie &&
            AtlasRoutingSettings.boundAccount == owner.accountId
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        let frame = message.frameInfo
        guard current, frame.isMainFrame, frame.securityOrigin.protocol == "https",
              frame.securityOrigin.host == RemoteAPI.base.host, [0, 443].contains(frame.securityOrigin.port),
              let url = frame.request.url, url.path.hasPrefix("/venus_perspective"),
              PerspectiveSite(origin: RemoteAPI.base).destination(url) == .page,
              let data = message.body as? [String: Any], let id = data["id"] as? String,
              UUID(uuidString: id) != nil, let action = data["action"] as? String else {
            replyHandler(nil, "无权使用此服务")
            return
        }
        if action == "cancel" {
            running[id]?.cancel()
            replyHandler(true, nil)
            return
        }
        guard running.count < 6, running[id] == nil, let payload = data["payload"] as? [String: Any] else {
            replyHandler(nil, "请求过多")
            return
        }
        running[id] = Task {
            defer { running[id] = nil }
            do {
                try Task.checkCancellation()
                let auth = try ModelRegistry.shared.aliyunCredentials()
                guard current, auth.baseURL.host == "dashscope.aliyuncs.com" else { throw RemoteFailure.invalid }
                let result = try await Self.perform(action, payload, key: auth.key)
                try Task.checkCancellation()
                guard current else { throw RemoteFailure.expired }
                replyHandler(result, nil)
            } catch { replyHandler(nil, "百炼直连失败，请检查网络或登录后重试") }
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 260
        return URLSession(configuration: config, delegate: RemoteRedirectGuard(), delegateQueue: nil)
    }()

    private static func perform(_ action: String, _ payload: [String: Any], key: String) async throws -> String {
        let body: [String: Any]
        let path: String
        switch action {
        case "speech":
            guard let text = payload["text"] as? String, !text.isEmpty, text.utf16.count <= 512,
                  let voice = payload["voice"] as? String, voice.utf8.count <= 150,
                  voice.wholeMatch(of: #/aliyun:(flash|plus):[A-Za-z0-9._-]+/#) != nil,
                  let rate = payload["rate"] as? Double, (0.5...2.0).contains(rate) else { throw RemoteFailure.invalid }
            let parts = voice.components(separatedBy: ":")
            path = "/api/v1/services/audio/tts/SpeechSynthesizer"
            body = ["model": "qwen-audio-3.1-tts-" + parts[1],
                    "input": ["voice": parts[2], "text": text, "format": "mp3", "sample_rate": 44100, "rate": rate] as [String: Any]]
        case "assistant":
            guard let model = payload["model"] as? String,
                  model.wholeMatch(of: #/qwen[\w.-]{1,60}/#) != nil,
                  let input = payload["input"] as? [[String: String]], (1...25).contains(input.count),
                  input.allSatisfy({ ["user", "assistant"].contains($0["role"] ?? "") && $0.count == 2 && $0["content"] != nil }),
                  let instructions = payload["instructions"] as? String,
                  let effort = payload["effort"] as? String, ["none","low","medium","high","xhigh"].contains(effort),
                  let search = payload["search"] as? Bool else { throw RemoteFailure.invalid }
            path = "/compatible-mode/v1/responses"
            var options: [String: Any] = ["model": model, "input": input, "store": false,
                "instructions": instructions + (search ? "\n可联网查找公开资料并标明来源，搜索词不包含私人信息。" : "\n本次不使用联网搜索。"),
                "reasoning": ["effort": effort], "max_output_tokens": effort == "xhigh" ? 24000 : effort == "high" ? 16000 : 9600]
            if search {
                options["tools"] = [["type": "web_search"]]
                options["include"] = ["web_search_call.action.sources"]
            }
            body = options
        default: throw RemoteFailure.invalid
        }
        var request = URLRequest(url: URL(string: "https://dashscope.aliyuncs.com" + path)!)
        request.timeoutInterval = action == "speech" ? 50 : 240
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if action == "speech" { request.setValue("enable", forHTTPHeaderField: "X-DashScope-SSE") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        guard (request.httpBody?.count ?? 0) <= 512 * 1024 else { throw RemoteFailure.invalid }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == request.url, data.count <= 12 * 1024 * 1024 else { throw RemoteFailure.unavailable }
        if action == "assistant" {
            guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  !["failed", "incomplete"].contains(result["status"] as? String ?? ""),
                  let output = result["output"] as? [[String: Any]] else { throw RemoteFailure.invalid }
            let visible = output.filter { ["message", "web_search_call"].contains($0["type"] as? String ?? "") }
            let reply = try JSONSerialization.data(withJSONObject: ["output": visible])
            guard reply.count < 192 * 1024 else { throw RemoteFailure.invalid }
            return String(decoding: reply, as: UTF8.self)
        }
        guard http.mimeType == "text/event-stream" else { throw RemoteFailure.invalid }
        var audio = Data()
        var complete = false
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
            let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if json.isEmpty || json == "[DONE]" { continue }
            guard let event = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                  event["code"] == nil, let output = event["output"] as? [String: Any] else { throw RemoteFailure.invalid }
            if output["finish_reason"] as? String == "stop" { complete = true }
            if let part = output["audio"] as? [String: Any], let bytes = part["data"] as? String {
                guard let decoded = Data(base64Encoded: bytes) else { throw RemoteFailure.invalid }
                audio.append(decoded)
            }
        }
        guard complete, audio.count >= 300, audio.starts(with: "ID3".utf8) ||
              (audio[0] == 255 && (audio[1] & 224) == 224) else { throw RemoteFailure.invalid }
        return audio.base64EncodedString()
    }

    // Adapt only the reader's same-origin JSON calls. Keep native credentials
    // out of the document, including after cancellation or a failed fallback.
    static let bootstrap = #"""
    (() => {
        const root = '/venus_perspective/';
        if (!location.pathname.startsWith(root)) return;
        const send = window.fetch.bind(window);
        const bridge = window.webkit.messageHandlers.venusDomestic;
        const chapters = new Map(), titles = new Map(), english = new Set();
        function remember(map, key, item) {
            map.delete(key);
            map.set(key, item);
            if (map.size > 6) map.delete(map.keys().next().value);
        }
        async function native(action, payload, signal) {
            const id = crypto.randomUUID();
            const cancel = () => bridge.postMessage({id, action:'cancel'}).catch(() => {});
            signal?.throwIfAborted();
            signal?.addEventListener('abort', cancel, {once:true});
            try {
                const result = await bridge.postMessage({id, action, payload});
                signal?.throwIfAborted();
                return result;
            } finally { signal?.removeEventListener('abort', cancel); }
        }
        async function speech(path, input, init) {
            const {id, voice, chapter, segment} = input;
            let text = input.text;
            if (input.preview) {
                text = input.lang === 'ja' ? '風が吹いて、ページがめくれました。' :
                    input.lang === 'en' || english.has(voice) ? 'A gentle breeze turned the pages of the book.' : '晚风吹过树梢，翻开了下一页。';
            } else if (path === 'books/speech') {
                const key = JSON.stringify([id,chapter]);
                if (!chapters.has(key)) {
                    const res = await send(root + 'books/chapter', {...init, body:JSON.stringify({id,chapter})});
                    if (!res.ok) return res;
                    remember(chapters, key, (await res.json()).segments);
                }
                text = chapters.get(key)?.[segment];
                if (!text) throw Error('Missing chapter');
                const title = titles.get(id)?.[chapter];
                if (segment === 0 && title && title.length <= 38 && !text.startsWith(title)) text = title + '。\n' + text;
            }
            const encoded = await native('speech', {text, voice, rate:input.rate ?? 1}, init.signal);
            const raw = atob(encoded), bytes = new Uint8Array(raw.length);
            for (let i = 0; i < bytes.length; ++i) bytes[i] = raw.charCodeAt(i);
            return new Response(bytes, {headers:{'Content-Type':'audio/mpeg','Cache-Control':'no-store'}});
        }
        async function assistant(url, input, init) {
            const ask = input.action === 'ask';
            const request = {...input, action:ask ? 'appAsk' : 'appListen'};
            const first = await send(url, {...init, body:JSON.stringify(request)});
            async function finish(device) {
                const result = JSON.parse(await native('assistant', device, init.signal));
                if (!ask) {
                    const answer = result.output.flatMap(m => m.content ?? []).filter(p => p.type === 'output_text')
                        .map(p => p.text).join('\n');
                    if (!answer) throw Error('Empty response');
                    return Response.json({answer});
                }
                // Save the visible answer in the user's versioned thread. This
                // request never runs a second inference or includes a key.
                const headers = new Headers(init.headers);
                headers.set('Accept','application/json');
                return send(url, {...init, headers, body:JSON.stringify({...request, deviceOutput:result})});
            }
            if (first.status === 424) return finish((await first.json()).device);
            if (!first.body || !first.headers.get('content-type')?.includes('application/x-ndjson')) return first;
            let pending = '';
            const decoder = new TextDecoder(), encoder = new TextEncoder();
            const transform = new TransformStream({
                async transform(chunk, controller) {
                    const lines = (pending + decoder.decode(chunk,{stream:true})).split('\n');
                    pending = lines.pop();
                    for (const line of lines) {
                        if (!line) continue;
                        const event = JSON.parse(line);
                        if (event.type === 'error' && event.data?.error?.code === 'VENUS_DEVICE_REQUIRED') {
                            const result = await finish(event.data.device);
                            controller.enqueue(encoder.encode(JSON.stringify({type:result.ok ? 'done' : 'error', data:await result.json()}) + '\n'));
                        } else controller.enqueue(encoder.encode(line + '\n'));
                    }
                }
            });
            return new Response(first.body.pipeThrough(transform), {headers:{'Content-Type':'application/x-ndjson'}});
        }
        window.fetch = async (url, init) => {
            const u = new URL(url instanceof Request ? url.url : url, location.href);
            if (u.origin !== location.origin || !u.pathname.startsWith(root) || init?.method !== 'POST') return send(url, init);
            const path = u.pathname.slice(root.length);
            if (!['assistant','books/narrate','books/speech','books/chapter','books/open','books/voices'].includes(path)) return send(url,init);
            if (typeof init.body !== 'string') throw Error('Expected reader JSON');
            const input = JSON.parse(init.body);
            if (path === 'assistant' && ['ask','listen'].includes(input.action)) return assistant(url, input, init);
            if (['books/speech','books/narrate'].includes(path) && input.voice?.startsWith('aliyun:')) return speech(path,input,init);
            const res = await send(url,init);
            if (res.ok && ['books/chapter','books/open','books/voices'].includes(path)) {
                const data = await res.clone().json();
                if (path === 'books/chapter') remember(chapters, JSON.stringify([input.id,input.chapter]), data.segments);
                if (path === 'books/open') remember(titles, input.id, data.chapters);
                for (const voice of data.voices ?? []) if (voice.group === '英文') english.add(voice.id);
            }
            return res;
        };
    })();
    """#
}
