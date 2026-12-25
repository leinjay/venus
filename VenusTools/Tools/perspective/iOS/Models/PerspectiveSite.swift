import Foundation

struct PerspectiveSite {
    let origin: URL
    var home: URL { origin.appendingPathComponent("venus_perspective", isDirectory: true) }

    enum Destination: Equatable {
        case page, authentication, external, blocked
    }

    func destination(_ url: URL) -> Destination {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return .blocked }
        guard host.lowercased() == origin.host?.lowercased(), (url.port ?? 443) == (origin.port ?? 443)
        else { return .external }
        let path = url.standardized.path
        if path == "/oauth2/authorize" || path == "/oauth2/start" || path.hasPrefix("/oauth2/login/") {
            return .authentication
        }
        if path == "/venus_perspective" || path.hasPrefix("/venus_perspective/") ||
            path == "/overview/accounts" || path == "/overview/accounts/" {
            return .page
        }
        return .external
    }

    func allowsEmbed(_ url: URL) -> Bool {
        if url.absoluteString == "about:blank" || destination(url) == .page { return true }
        guard destination(url) == .external, (url.port ?? 443) == 443, let host = url.host else { return false }
        return ["www.youtube.com", "www.youtube-nocookie.com", "player.vimeo.com", "w.soundcloud.com"]
            .contains(host.lowercased())
    }

    static func readingID(_ url: URL) -> String? {
        guard let fragment = url.fragment, fragment.hasPrefix("/read/") else { return nil }
        let id = String(fragment.dropFirst(6).prefix { $0 != "?" })
        return PerspectiveItem.isValidID(id) ? id : nil
    }
}

// A plain-text copy of a rendered journal article. No account, assistant or resource data.
struct PerspectiveReading: Decodable {
    let id: String
    let title: String
    let source: String
    let section: String
    let body: String
    let link: String?

    var card: PerspectiveItem {
        let kind: PerspectiveKind = section.contains("诗") ? .poem : .article
        return PerspectiveItem(id: id, kind: kind, title: title, summary: "", source: source,
                               author: nil, coverUrl: nil, readingMinutes: nil, section: section)
    }

    var isValid: Bool {
        PerspectiveItem.isValidID(id) && !title.isEmpty && !body.isEmpty &&
        title.utf8.count <= 4096 && source.utf8.count <= 4096 && section.utf8.count <= 512 &&
        body.utf8.count <= 1024 * 1024
    }
}
