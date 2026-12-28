import Foundation

final class GatewayLogin {
    enum Step { case form(GatewayForm), authenticated(RemoteAPI) }
    private let session: URLSession
    private let jar: HTTPCookieStorage?

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 20
        config.httpCookieAcceptPolicy = .always
        jar = config.httpCookieStorage
        session = URLSession(configuration: config, delegate: RemoteRedirectGuard(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func begin(reset: Bool = false) async throws -> Step {
        try await exchange(RemoteAPI.base.appendingPathComponent(reset ? "oauth2/reset" : "venus_perspective/"), nil)
    }

    func submit(_ form: GatewayForm, fields: [String: String]) async throws -> Step {
        guard let url = form.endpoint, GatewayForm.allowed(url, origin: RemoteAPI.base),
              url.path.hasPrefix("/oauth2/login/") || url.path == "/oauth2/reset", !form.csrf.isEmpty else {
            throw RemoteFailure.expired
        }
        var values = fields
        values["csrf"] = form.csrf
        return try await exchange(url, GatewayForm.encode(values))
    }

    private func exchange(_ start: URL, _ body: Data?) async throws -> Step {
        var url = start
        for index in 0..<10 {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.setValue("text/html", forHTTPHeaderField: "Accept")
            if index == 0, let body {
                request.httpMethod = "POST"
                request.httpBody = body
                request.setValue(RemoteAPI.origin, forHTTPHeaderField: "Origin")
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.url == url else { throw RemoteFailure.invalid }
            if [301, 302, 303, 307, 308].contains(http.statusCode) {
                if url.path == "/oauth2/callback", let cookie = jar?.cookies(for: RemoteAPI.base.appendingPathComponent("oauth2/account"))?.first(where: {
                    $0.isHTTPOnly && $0.isSecure && $0.path == "/" && $0.name == "__Host-venus" &&
                    $0.domain == RemoteAPI.base.host && !$0.value.isEmpty
                }) {
                    return .authenticated(RemoteAPI(cookie: cookie.value))
                }
                guard let location = http.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: location, relativeTo: url)?.absoluteURL, GatewayForm.allowed(next, origin: RemoteAPI.base) else {
                    throw RemoteFailure.invalid
                }
                // Only GET may follow an OAuth redirect. Credentials stay on the form endpoint.
                url = next
                continue
            }
            guard http.mimeType == "text/html", data.count < 128 * 1024,
                  let html = String(data: data, encoding: .utf8) else { throw RemoteFailure.expired }
            return .form(try GatewayForm(html: html, url: url))
        }
        throw RemoteFailure.invalid
    }
}
