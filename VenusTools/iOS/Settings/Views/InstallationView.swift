import SwiftUI

struct InstallationLink: View {
    @EnvironmentObject private var center: InstallationCenter
    @EnvironmentObject private var account: RemoteAccount

    var body: some View {
        let pending = center.list?.requests.filter { $0.owner == account.owner?.accountId && $0.status == "pending" }.count ?? 0
        HStack {
            Label("安装包与续签", systemImage: "square.and.arrow.down")
            Spacer()
            if pending > 0 { Text("\(pending) 项待同意").font(.caption).foregroundStyle(AppTheme.terracotta) }
            else if let newest = center.list?.packages.first, newest.version > SettingsView.buildVersion {
                Text("有新版本").font(.caption).foregroundStyle(AppTheme.pine)
            }
        }
    }
}

struct InstallationView: View {
    var managing = false
    var target: String?
    var name: String?
    @EnvironmentObject private var account: RemoteAccount
    @EnvironmentObject private var center: InstallationCenter
    @AppStorage(InstallationCenter.notifyKey) private var notify = true
    @State private var selected: Selection?

    private struct Selection: Identifiable {
        let id: String
        let version: String
        let request: InstallationList.Request?
    }

    private var owner: String? { account.owner?.accountId }

    var body: some View {
        List {
            if let target {
                Section("目标账户") {
                    LabeledContent(name ?? "账号", value: target)
                    Text("发送后，对方可以在 Venus 中选择何时同意。请求会保留指定版本。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if !managing {
                Section("本机") {
                    LabeledContent("当前版本", value: SettingsView.buildVersion)
                    if let expiration = SettingsView.signatureExpiration {
                        LabeledContent("签名到期") { Text(expiration, format: .dateTime.year().month().day().hour().minute()) }
                        if let reminder = TaskRules.activationReminder(expiration: expiration) {
                            LabeledContent("激活提醒") { Text(reminder, format: .dateTime.month().day().hour().minute()) }
                        }
                    }
                    Toggle("新版本提醒一次", isOn: $notify)
                }
            }
            if account.api == nil {
                Section { Button("登录 Venus Remotes") { account.showLogin = true } }
            } else {
                Section("安装主机") {
                    if let list = center.list {
                        Label(list.online ? list.worker : "安装主机离线", systemImage: list.online ? "macbook" : "wifi.slash")
                        if managing && list.admin {
                            Button("编译当前代码并发布", systemImage: "hammer") {
                                submit(["action": "build"])
                            }
                        }
                    }
                    if center.busy { ProgressView() }
                    if let error = center.error { Text(error).font(.footnote).foregroundStyle(AppTheme.terracotta) }
                }
                if let list = center.list {
                    let requests = list.requests.filter { target == nil || $0.owner == target }
                    if !requests.isEmpty {
                        Section("安装请求") {
                            ForEach(requests) { request in requestRow(request) }
                        }
                    }
                    Section("最近的安装包") {
                        if list.packages.isEmpty { Text("暂无可用安装包").foregroundStyle(.secondary) }
                        ForEach(list.packages) { package in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(package.version).monospacedDigit()
                                    Text(ByteCountFormatter.string(fromByteCount: package.bytes, countStyle: .file))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let target {
                                    Button("发送请求") {
                                        submit(["action": "request", "package": package.id, "target": target])
                                    }.buttonStyle(.bordered)
                                } else if !managing {
                                    Button(package.version == SettingsView.buildVersion ? "重新签名" : "安装") {
                                        start(.init(id: package.id, version: package.version, request: nil))
                                    }.buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                }
            }
            if target == nil && !managing {
                Section("安装准备") {
                    Text("1. 在 iPhone 和安装主机上打开 Tailscale，确认两台设备可以互通。也可使用同一局域网或 USB。")
                    Text("2. 首次连接时在 Mac 的 Xcode 中配对 iPhone，信任这台 Mac，并在手机上启用开发者模式。")
                    Text("3. 保持手机解锁，确认 Mac 在线。选择安装包，或在请求中点「同意安装」。安装期间 Venus 可能会重启。")
                    Text("4. 安装完成后打开 Venus，检查版本和签名到期时间。激活提醒安排在到期前一天 20:00。")
                }.font(.subheadline)
            }
        }
        .navigationTitle(target != nil ? "发起安装" : managing ? "安装包管理" : "安装包与续签")
        .toolbar {
            if account.api != nil {
                Button("刷新", systemImage: "arrow.clockwise") { Task { await center.refresh(account) } }
                    .disabled(center.busy)
            }
        }
        .disabled(center.busy)
        .task { await center.refresh(account) }
        .refreshable { await center.refresh(account) }
        .alert("确认安装较旧版本？", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
               presenting: selected) { choice in
            Button("取消", role: .cancel) {}
            Button("仍然安装", role: .destructive) { install(choice, confirmed: true) }
        } message: { choice in
            Text("指定版本 \(choice.version) 早于本机或最新发布版本。确认后仍会安装指定版本。")
        }
    }

    private func requestRow(_ job: InstallationList.Request) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(job.title, value: job.state)
            if managing || job.owner != owner {
                Text(job.owner).font(.caption).foregroundStyle(.secondary)
            }
            if !job.message.isEmpty { Text(job.message).font(.caption).foregroundStyle(.secondary) }
            HStack {
                if !managing, target == nil, job.owner == owner, !job.package.isEmpty,
                   job.status == "pending" || job.status == "failed" {
                    Button(job.status == "pending" ? "同意安装" : "重试安装") {
                        start(.init(id: job.package, version: job.version, request: job))
                    }.buttonStyle(.borderedProminent)
                }
                if ["pending", "queued", "failed"].contains(job.status) {
                    Button("取消请求", role: .destructive) { submit(["action": "cancel", "id": job.id]) }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private func submit(_ fields: [String: String]) {
        Task { await center.refresh(account, fields: fields) }
    }

    private func start(_ choice: Selection) {
        if center.isOlder(choice.version) { selected = choice }
        else { install(choice, confirmed: false) }
    }

    private func install(_ choice: Selection, confirmed: Bool) {
        Task {
            await center.install(account, package: choice.id, version: choice.version,
                                 request: choice.request, confirmed: confirmed)
        }
    }
}
