import Foundation

struct AssistantToolSettings: Codable, Equatable, Sendable {
    enum Permission: String, Codable, CaseIterable, Sendable {
        case ask, read, deny

        var title: String {
            switch self {
            case .ask: "每次批准"
            case .read: "允许只读"
            case .deny: "禁止访问"
            }
        }
    }

    struct Folder: Codable, Equatable, Sendable {
        let name: String
        let bookmark: Data
    }

    struct Server: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        let name: String
        let endpoint: URL
        let hasToken: Bool
        let tools: [String]
        var enabled = false
        var disabled = Set<String>()
        var activeTools: [String] { tools.filter { !disabled.contains($0) } }
        var credentialRef: String { "assistant.mcp." + id.uuidString }

        static func url(_ input: String) -> URL? {
            guard let parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
                  parts.scheme == "https", parts.host?.isEmpty == false, parts.user == nil,
                  parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
            return parts.url
        }
    }

    var disabled = Set<AssistantAction>()
    var permission: Permission = .ask
    var folder: Folder?
    var servers: [Server] = []

    var available: Set<AssistantAction> {
        var actions = Set(AssistantAction.allCases).subtracting(disabled)
        if folder == nil || permission == .deny { actions.subtract([.files, .readFile]) }
        if !servers.contains(where: { $0.enabled && !$0.activeTools.isEmpty }) { actions.remove(.mcp) }
        return actions
    }

    var catalog: String {
        servers.enumerated().compactMap { index, server in
            guard server.enabled, !server.activeTools.isEmpty else { return nil }
            return "server=S\(index + 1) name=" + server.activeTools.joined(separator: ", ")
        }.joined(separator: "\n")
    }

    func server(for request: AssistantRequest) -> Server? {
        guard available.contains(.mcp), let index = servers.indices.first(where: { request["server"] == "S\($0 + 1)" }),
              servers[index].enabled, servers[index].activeTools.contains(request["name"]) else { return nil }
        return servers[index]
    }

    func requiresApproval(_ action: AssistantAction) -> Bool {
        switch action {
        case .mcp: true
        case .readFile, .files: permission != .read
        default: false
        }
    }
}
