import Foundation

/// Form metadata for the existing gateway. No document is displayed or executed.
struct GatewayForm {
    enum Mode: String {
        case login = "登录", register = "申请注册", bind = "绑定邮箱", reset = "重置密码"
        case registered = "申请已提交", changed = "密码已重置"
        var intent: String {
            switch self {
            case .register: "register"
            case .bind: "bind"
            case .reset: "reset"
            default: ""
            }
        }
    }
    var mode = Mode.login
    var endpoint: URL?
    var csrf = ""
    var registration = false
    var sent = false
    var fixed = false
    var disabled = false
    var email = ""
    var error = ""
    var notice = ""
    var wait = Date.distantPast

    init() {}

    init(html: String, url: URL) throws {
        func field(_ pattern: String) -> String {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let hit = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(hit.range(at: 1), in: html) else { return "" }
            return String(html[range]).replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
        }
        guard let page = Mode(rawValue: field("<h1>([^<]+)</h1>")) else { throw URLError(.cannotParseResponse) }
        mode = page
        if page == .registered || page == .changed { return }
        guard url.path == "/oauth2/reset" || url.path.hasPrefix("/oauth2/login/") else { throw URLError(.cannotParseResponse) }
        endpoint = url
        csrf = field(#"name="csrf" value="([^"]+)""#)
        guard !csrf.isEmpty else { throw URLError(.cannotParseResponse) }
        registration = html.contains(#"value="register">申请注册"#)
        email = field(#"name="email"[^>]*?value="([^"]*)""#)
        sent = html.contains(#"name="code""#)
        fixed = html.contains(#"name="email""#) && html.contains(" readonly>") && !html.contains("更换邮箱")
        disabled = html.contains("管理员尚未启用发信邮箱") || !field(#"(<button type="submit"[^>]* disabled>)"#).isEmpty
        notice = field(#"<p class="info"[^>]*>([^<]+)</p>"#)
        error = field(#"<p role="alert">([^<]+)</p>"#)
        wait = Date().addingTimeInterval(Double(field(#"data-mail-wait="(\d+)""#)) ?? 0)
    }

    static func encode(_ fields: [String: String]) -> Data {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(fields.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&").utf8)
    }

    static func allowed(_ url: URL, origin: URL) -> Bool {
        url.scheme == "https" && url.host == origin.host && (url.port ?? 443) == (origin.port ?? 443) &&
        url.user == nil && url.password == nil && url.fragment == nil &&
        url.path.range(of: #"\A/oauth2/(?:reset|authorize(?:/[\w-]+)?|login/[\w-]+|callback)\z"#, options: .regularExpression) != nil
    }

}
