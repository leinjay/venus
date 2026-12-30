import AVFoundation
import SwiftUI
import VisionKit

struct MCPSettingsLinks: View {
    @State private var scan = false
    @State private var list = false

    var body: some View {
        Button("扫一扫", systemImage: "qrcode.viewfinder") { scan = true }
            .sheet(isPresented: $scan) { MCPAccessView(scan: true) }
        Button("MCP 已授权客户端", systemImage: "desktopcomputer") { list = true }
            .sheet(isPresented: $list) { MCPAccessView() }
    }
}

// A link can arrive while another sheet is presenting, or before sign-in completes.
struct MCPLinkHandler: ViewModifier {
    @ObservedObject var account: RemoteAccount
    @Environment(\.scenePhase) private var phase
    @State private var pending: MCPLink?

    func body(content: Content) -> some View {
        content.onOpenURL { url in
            guard let link = MCPLink(url.absoluteString, origin: RemoteAPI.origin) else { return }
            pending = link
            if account.api == nil { account.showLogin = true }
        }
        .task(id: phase == .active && account.api != nil && !account.showLogin ? pending?.id : nil) {
            guard let link = pending, account.api != nil, !account.showLogin, phase == .active else { return }
            for _ in 0..<20 {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive }),
                      var top = scene.keyWindow?.rootViewController else { continue }
                while let next = top.presentedViewController { top = next }
                guard !top.isBeingDismissed, !top.isBeingPresented, top.transitionCoordinator == nil else { continue }
                let sheet = UIHostingController(rootView: MCPAccessView(link: link).environmentObject(account))
                top.present(sheet, animated: true)
                pending = nil
                break
            }
        }
    }
}

struct MCPAccessView: View {
    @EnvironmentObject private var account: RemoteAccount
    @Environment(\.dismiss) private var dismiss
    @State private var scanning: Bool
    @State private var cameraReady = false
    @State private var link: MCPLink?
    @State private var preview: MCPAccessReply?
    @State private var grants: [MCPGrant]?
    @State private var revoke: MCPGrant?
    @State private var editing: MCPGrant?
    @State private var allowEdit = true
    @State private var message = ""
    @State private var busy = false

    init(scan: Bool = false, link: MCPLink? = nil) {
        _scanning = State(initialValue: scan)
        _link = State(initialValue: link)
    }

    var body: some View {
        NavigationStack {
            List {
                if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                if busy { ProgressView("正在联系 Venus…") }
                if scanning {
                    Section {
                        if cameraReady {
                            MCPScanner(received: read, unavailable: cameraFailed)
                                .frame(height: 310).listRowInsets(EdgeInsets())
                        }
                        PasteButton(payloadType: String.self) { values in
                            if let value = values.first { read(value) }
                        }.buttonBorderShape(.capsule)
                    } header: { Text("对准 Agent 提供的二维码，也可粘贴授权链接") }
                    .task { await prepareCamera() }
                } else if let link {
                    if let preview, let code = preview.code, let name = preview.name {
                        Section("是否授权此客户端？") {
                            LabeledContent("客户端自报名称", value: name)
                            LabeledContent("Venus 账号", value: account.owner?.username ?? "")
                            LabeledContent("核对码") { Text(code).font(.title2.monospacedDigit().bold()) }
                            if let expires = preview.expires { LabeledContent("请求有效至") { Text(expires, style: .time) } }
                        }
                        Section {
                            Label("查询任务，包括已完成任务和正文", systemImage: "magnifyingglass")
                            Label("添加任务，包括设置提醒", systemImage: "plus.circle")
                            Label("读取全部已同步录音、文字和分析材料", systemImage: "waveform")
                            Label("添加录音原件", systemImage: "plus.circle")
                            Toggle("允许修改已有任务，包括完成状态", isOn: $allowEdit)
                            Text("授权有效期 90 天，可随时撤销。仅在你发起了本次连接，且核对码和 Agent 显示的一致时授权。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Section {
                            Button("授权") { Task { await perform(allowEdit ? "approveEdit" : "approve", id: link.id) } }.bold()
                            Button("拒绝", role: .destructive) { Task { await perform("deny", id: link.id) } }
                        }
                    } else if !busy {
                        Button("重新检查请求") { Task { await perform("preview", id: link.id) } }
                    }
                } else {
                    Button("扫一扫", systemImage: "qrcode.viewfinder") { scanning = true; message = "" }
                    if let grants {
                        Section("已授权客户端") {
                            Text("已授权客户端可读取拾音录音、文字和分析材料，并添加录音原件。")
                                .font(.footnote).foregroundStyle(.secondary)
                            if grants.isEmpty { Text("暂无有效授权").foregroundStyle(.secondary) }
                            ForEach(grants) { grant in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(grant.name).font(.headline)
                                    Text(grant.canEdit == true ? "可查询、添加和修改庶务任务" : "可查询和添加庶务任务")
                                    Text("授权于 " + grant.created.formatted(date: .abbreviated, time: .standard))
                                    Text("有效至 " + grant.expires.formatted(date: .abbreviated, time: .shortened))
                                    HStack(spacing: 20) {
                                        Button(grant.canEdit == true ? "关闭修改权限" : "允许修改任务") { editing = grant }
                                        Button("撤销授权", role: .destructive) { revoke = grant }
                                    }.buttonStyle(.borderless)
                                }.font(.subheadline)
                            }
                        }
                    }
                    Button("刷新列表") { Task { await perform() } }
                }
            }
            .disabled(busy)
            .navigationTitle(scanning ? "扫一扫" : link == nil ? "MCP 授权" : "连接 Venus MCP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(busy) }
            .confirmationDialog(editing?.canEdit == true ? "关闭后仍可查询和添加任务。" : "允许此客户端修改已有任务，包括正文、提醒和完成状态？", isPresented: Binding(
                get: { editing != nil }, set: { if !$0 { editing = nil } }
            ), titleVisibility: .visible, presenting: editing) { grant in
                Button(grant.canEdit == true ? "关闭修改权限" : "允许修改任务") {
                    Task { await perform(grant.canEdit == true ? "disableEdit" : "enableEdit", id: grant.id) }
                }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog("撤销后，该客户端将不能再访问庶务和拾音。", isPresented: Binding(
                get: { revoke != nil }, set: { if !$0 { revoke = nil } }
            ), titleVisibility: .visible, presenting: revoke) { grant in
                Button("撤销授权", role: .destructive) { Task { await perform("revoke", id: grant.id) } }
                Button("取消", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(busy)
        .tint(AppTheme.pine)
        .onChange(of: account.sessionID) { _, _ in dismiss() }
        .task {
            if let link { await perform("preview", id: link.id) }
            else if !scanning { await perform() }
        }
    }

    private func read(_ value: String) {
        guard scanning else { return }
        guard let found = MCPLink(value.trimmingCharacters(in: .whitespacesAndNewlines), origin: RemoteAPI.origin) else {
            message = "请扫描 Venus MCP 的授权二维码。"
            return
        }
        scanning = false
        cameraReady = false
        link = found
        Task { await perform("preview", id: found.id) }
    }

    private func prepareCamera() async {
        guard DataScannerViewController.isSupported, await AVCaptureDevice.requestAccess(for: .video),
              DataScannerViewController.isAvailable else { cameraFailed(); return }
        cameraReady = true
    }

    private func cameraFailed() {
        cameraReady = false
        message = "相机不可用。请检查相机权限或复制 Agent 提供的链接后粘贴。"
    }

    private func perform(_ action: String? = nil, id: String? = nil) async {
        guard !busy, let api = account.api, let owner = account.owner else { return }
        let session = account.sessionID
        busy = true
        message = ""
        defer { busy = false }
        do {
            let reply = try await api.mcpAccess(owner: owner, action: action, id: id)
            guard account.sessionID == session else { return }
            if action == "preview" { preview = reply; return }
            grants = reply.grants
            preview = nil
            link = nil
            if action == "approve" || action == "approveEdit" { message = "已授权。请返回 Agent，等待客户端完成连接。" }
            if action == "deny" { message = "已拒绝连接。" }
            if action == "enableEdit" { message = "已允许此客户端修改任务。" }
            if action == "disableEdit" { message = "已关闭此客户端的修改权限。" }
            if action == "revoke" { message = "已撤销授权。" }
        } catch RemoteFailure.changed {
            preview = nil
            link = nil
            message = "请求已处理或已过期。请刷新授权列表，或让 Agent 重新发起。"
        } catch RemoteFailure.expired {
            if account.sessionID == session { account.signOut(expired: true) }
        } catch {
            message = "暂时无法确认授权状态，请检查网络并刷新。"
        }
    }
}

private struct MCPScanner: UIViewControllerRepresentable {
    let received: (String) -> Void
    let unavailable: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                 recognizesMultipleItems: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        Task { @MainActor in
            do { try scanner.startScanning() } catch { unavailable() }
        }
        return scanner
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let parent: MCPScanner
        init(_ parent: MCPScanner) { self.parent = parent }
        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let barcode) in addedItems {
                if let text = barcode.payloadStringValue { parent.received(text) }
            }
        }
        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            parent.unavailable()
        }
    }
}
