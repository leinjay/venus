import Foundation

/// Never navigate to a scanned URL. Extract a single opaque request ID and
/// resolve it only through the signed-in Venus API.
struct MCPLink: Identifiable, Equatable {
    let id: String

    init?(_ raw: String, origin: String) {
        let prefixes = [origin + "/oauth2/mcp/authorize?request=", "venustools-mcp://authorize/"]
        guard let prefix = prefixes.first(where: { raw.hasPrefix($0) }) else { return nil }
        let value = String(raw.dropFirst(prefix.count))
        guard value.utf8.count == 32, value.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }) else { return nil }
        id = value
    }
}

struct MCPGrant: Decodable, Identifiable {
    let id: String
    let name: String
    let canEdit: Bool?
    let created: Date
    let expires: Date
}

struct MCPAccessReply: Decodable {
    let grants: [MCPGrant]?
    let name: String?
    let code: String?
    let expires: Date?

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(Self.self, from: data)
    }
}
