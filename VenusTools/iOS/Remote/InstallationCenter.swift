import SwiftUI

struct InstallationList: Decodable {
    struct Package: Identifiable, Decodable {
        let id: String
        let version: String
        let bytes: Int64
    }

    struct Request: Identifiable, Decodable {
        let id: String
        let owner: String
        let issuer: String
        let package: String
        let version: String
        let status: String
        let message: String
        let created: Double

        var title: String { package.isEmpty ? "编译当前代码" : version }
        var state: String {
            switch status {
            case "pending": return "待同意"
            case "queued": return "等待安装主机"
            case "installing": return package.isEmpty ? "编译中" : "安装中"
            case "installed": return "已安装"
            case "published": return "已发布"
            case "failed": return "未完成"
            case "cancelled": return "已取消"
            default: return status
            }
        }
    }

    let packages: [Package]
    let requests: [Request]
    let admin: Bool
    let online: Bool
    let worker: String
}

@MainActor
final class InstallationCenter: ObservableObject {
    @Published private(set) var list: InstallationList?
    @Published private(set) var busy = false
    @Published var error: String?
    static let notifyKey = "venus.install.notifyNewVersion"
    private let defaults = UserDefaults.standard
    private var session: UUID?
    private weak var tasks: TaskStore?
    private let approvals = URL.applicationSupportDirectory.appendingPathComponent("VenusInstall", isDirectory: true)
    private var deviceKey: String {
        if let existing = defaults.string(forKey: "venus.install.device") { return existing }
        let key = UUID().uuidString
        defaults.set(key, forKey: "venus.install.device")
        return key
    }

    func checkActivation(tasks: TaskStore) {
        guard let expiration = SettingsView.signatureExpiration,
              let date = TaskRules.activationReminder(expiration: expiration) else { return }
        let stamp = SettingsView.buildVersion + "/" + String(expiration.timeIntervalSince1970)
        guard defaults.string(forKey: "venus.install.activation") != stamp else { return }
        do {
            try tasks.saveInstallationReminder(key: "activation/" + deviceKey, title: "重新认证 Venus",
                                               details: "当前签名将于 \(expiration.formatted(date: .numeric, time: .shortened)) 到期。请在设置中打开「安装包与续签」，重新安装并激活。",
                                               due: date)
            defaults.set(stamp, forKey: "venus.install.activation")
        } catch { tasks.errorMessage = error.localizedDescription }
    }

    func observe(account: RemoteAccount, tasks: TaskStore) async {
        self.tasks = tasks
        session = account.sessionID
        list = nil
        error = nil
        busy = false
        guard account.api != nil else { return }
        while !Task.isCancelled {
            if UIApplication.shared.applicationState == .active { await refresh(account) }
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
        }
    }

    func refresh(_ account: RemoteAccount, fields: [String: String]? = nil) async {
        guard !busy, let api = account.api, let owner = account.owner else { return }
        let current = account.sessionID
        busy = true
        defer { if session == current { busy = false } }
        do {
            let updated = try await api.installations(owner: owner, fields: fields)
            guard session == current, !Task.isCancelled else { return }
            list = updated
            error = nil
            if !updated.requests.contains(where: { $0.owner == owner.accountId && !$0.package.isEmpty &&
                ["queued", "installing"].contains($0.status) }) {
                removeApprovals(owner: owner)
            }
            notifyIfNeeded(updated, owner: owner)
        } catch {
            guard session == current, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private func removeApprovals(owner: RemoteProfile) {
        let files = try? FileManager.default.contentsOfDirectory(at: approvals, includingPropertiesForKeys: nil)
        for file in files ?? [] where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let approval = try? JSONDecoder().decode([String: String].self, from: data),
                  approval["owner"] == owner.accountId else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func notifyIfNeeded(_ list: InstallationList, owner: RemoteProfile) {
        let key = "venus.install.lastNotice." + owner.accountId
        guard defaults.object(forKey: Self.notifyKey) == nil || defaults.bool(forKey: Self.notifyKey),
              let latest = list.packages.first, SettingsView.buildVersion != "—",
              latest.version > SettingsView.buildVersion,
              latest.version > (defaults.string(forKey: key) ?? ""),
              !list.requests.contains(where: { $0.owner == owner.accountId && $0.package == latest.id &&
                  ["pending", "queued", "installing", "installed"].contains($0.status) }),
              let tasks else { return }
        do {
            try tasks.saveInstallationReminder(key: "update/" + deviceKey, title: "Venus 有新版本",
                                               details: "版本 \(latest.version) 已发布。可在设置中打开「安装包与续签」。",
                                               due: Date().addingTimeInterval(60))
            defaults.set(latest.version, forKey: key)
        } catch { tasks.errorMessage = error.localizedDescription }
    }

    func isOlder(_ version: String) -> Bool {
        (SettingsView.buildVersion != "—" && version < SettingsView.buildVersion) ||
            version < (list?.packages.first?.version ?? version)
    }

    func install(_ account: RemoteAccount, package: String, version: String, request: InstallationList.Request?,
                 confirmed: Bool) async {
        guard let owner = account.owner, !busy else { return }
        let proof = UUID().uuidString
        let current = SettingsView.buildVersion == "—" ? "unknown" : SettingsView.buildVersion
        let approval = ["proof": proof, "owner": owner.accountId, "package": package, "current": current]
        do {
            try FileManager.default.createDirectory(at: approvals, withIntermediateDirectories: true)
            // A rejected or concurrent request must not overwrite a previously queued approval.
            let url = approvals.appendingPathComponent(proof + ".json")
            try JSONEncoder().encode(approval).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var fields = approval
            fields.removeValue(forKey: "owner")
            fields["action"] = request.map { $0.status == "failed" ? "retry" : "approve" } ?? "self"
            fields["id"] = request?.id
            if confirmed { fields["confirmOlder"] = version }
            await refresh(account, fields: fields)
        } catch { self.error = error.localizedDescription }
    }
}
