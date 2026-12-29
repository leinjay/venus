import SwiftUI
import UniformTypeIdentifiers

struct AssistantToolList: View {
    @Binding var settings: AssistantToolSettings
    @Environment(\.dismiss) private var dismiss
    @State private var venus = false
    @State private var local = false
    @State private var mcp = true
    @State private var workspace = true
    @State private var choosingFolder = false
    @State private var addingServer = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                group("Venus 工具", actions: AssistantAction.allCases.filter { $0.group == .venus }, expanded: $venus)
                group("本地工具", actions: AssistantAction.allCases.filter { $0.group == .local }, expanded: $local)
                Section {
                    DisclosureGroup(isExpanded: $mcp) {
                        ForEach($settings.servers) { $server in
                            DisclosureGroup {
                                ForEach(server.tools, id: \.self) { name in
                                    Toggle(name, isOn: Binding(get: { !server.disabled.contains(name) }, set: { value in
                                        if value { server.disabled.remove(name) }
                                        else { server.disabled.insert(name) }
                                    }))
                                }
                                Button("移除服务器", systemImage: "trash", role: .destructive) {
                                    if server.hasToken { ModelKeychain.delete(server.credentialRef) }
                                    settings.servers.removeAll { $0.id == server.id }
                                }
                            } label: {
                                Toggle(isOn: $server.enabled) {
                                    Label(server.name, systemImage: "point.3.connected.trianglepath.dotted")
                                    Text("\(server.activeTools.count)/\(server.tools.count)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Button("添加 MCP 服务器", systemImage: "plus.circle") { addingServer = true }
                    } label: {
                        heading("MCP 工具", active: settings.servers.filter { $0.enabled && !$0.activeTools.isEmpty }.count,
                                total: settings.servers.count)
                    }
                }
                Section {
                    DisclosureGroup("工作区", isExpanded: $workspace) {
                        Button { choosingFolder = true } label: {
                            HStack {
                                Label(settings.folder?.name ?? "绑定工作区", systemImage: "folder.badge.plus")
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                        }.foregroundStyle(.primary)
                        if settings.folder != nil {
                            Button("解除绑定", systemImage: "folder.badge.minus", role: .destructive) {
                                settings.folder = nil
                            }
                        }
                        Picker(selection: $settings.permission) {
                            ForEach(AssistantToolSettings.Permission.allCases, id: \.self) { option in
                                Text(option.title).tag(option)
                            }
                        } label: { Label("权限", systemImage: "checkmark.shield") }
                        Text("本对话可读取所选文件夹根目录的文本文件。读取结果会发送给当前模型。MCP 调用始终需要批准。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .tint(ChatColors.accent)
            .navigationTitle("工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                do {
                    settings.folder = try AssistantToolSettings.Folder(url: result.get())
                    settings.permission = .ask
                    local = true
                } catch { self.error = "无法绑定文件夹，请重新选择。" }
            }
            .sheet(isPresented: $addingServer) {
                MCPServerForm { server in
                    settings.servers.append(server)
                    settings.disabled.remove(.mcp)
                }
            }
            .alert("工作区", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
        }
        .chatDrawerPresentation()
    }

    private func heading(_ title: String, active: Int, total: Int) -> some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            Text("\(active)/\(total)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func group(_ title: String, actions: [AssistantAction], expanded: Binding<Bool>) -> some View {
        Section {
            DisclosureGroup(isExpanded: expanded) {
                ForEach(actions, id: \.self) { action in
                    let needsFolder = action == .files || action == .readFile
                    let unavailable = needsFolder && (settings.folder == nil || settings.permission == .deny)
                    Toggle(isOn: Binding(get: { settings.available.contains(action) }, set: { enabled in
                        if enabled { settings.disabled.remove(action) }
                        else { settings.disabled.insert(action) }
                    })) {
                        Label(action.title, systemImage: action.symbol)
                        if unavailable { Text(settings.folder == nil ? "先绑定工作区" : "工作区已禁止访问").font(.caption) }
                    }.disabled(unavailable)
                }
            } label: {
                heading(title, active: actions.filter { settings.available.contains($0) }.count, total: actions.count)
            }
        }
    }
}

private struct MCPServerForm: View {
    let add: (AssistantToolSettings.Server) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    @State private var token = ""
    @State private var connecting = false
    @State private var error: String?
    @State private var connection: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("服务器名称", text: $name)
                    TextField("https://…/mcp", text: $address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Bearer 令牌（可选）", text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: {
                    Text("支持 HTTPS Streamable HTTP。连接后可核对工具列表，再打开服务器开关。")
                }
                if connecting { ProgressView("正在获取工具列表") }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .disabled(connecting)
            .navigationTitle("添加 MCP 服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("连接") { connect() }.disabled(connecting || address.isEmpty)
                }
            }
        }
        .onDisappear { connection?.cancel() }
    }

    private func connect() {
        let secret = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let endpoint = AssistantToolSettings.Server.url(address), secret.utf8.count <= 4096,
              secret.utf8.allSatisfy({ (33...126).contains($0) }) else {
            error = "请检查 HTTPS 地址和令牌格式"
            return
        }
        connecting = true
        error = nil
        connection = Task {
            defer { connecting = false }
            do {
                var client = AssistantMCP(endpoint: endpoint, token: secret.isEmpty ? nil : secret)
                let tools = try await client.discover()
                try Task.checkCancellation()
                let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let server = AssistantToolSettings.Server(id: UUID(), name: title.isEmpty ? endpoint.host ?? "MCP" : String(title.prefix(60)),
                                                         endpoint: endpoint, hasToken: !secret.isEmpty, tools: tools)
                if !secret.isEmpty { try ModelKeychain.write(ModelCredential(key: secret), reference: server.credentialRef) }
                add(server)
                dismiss()
            } catch {
                self.error = (error as? ModelFailure)?.localizedDescription ?? "无法连接 MCP 服务器"
            }
        }
    }
}
