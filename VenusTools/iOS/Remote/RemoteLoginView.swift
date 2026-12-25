import SwiftUI
import WebKit

struct RemoteAccountSection: View {
    @EnvironmentObject private var account: RemoteAccount
    @State private var confirming = false
    var body: some View {
        Section("Venus Remotes") {
            if let owner = account.owner {
                LabeledContent(owner.username, value: owner.accountId)
            }
            Label(account.status, systemImage: account.api == nil ? "iphone" : "arrow.triangle.2.circlepath")
                .font(.subheadline).foregroundStyle(.secondary)
            if !account.conflicts.isEmpty {
                NavigationLink("本机冲突副本（\(account.conflicts.count)）") {
                    List {
                        Section {
                            Text("同一条记录在两端都发生了变化。当前显示服务器版本，本机修改和附件可从这里导出。")
                        }
                        ForEach(account.conflicts, id: \.self) { folder in
                            Section {
                                ForEach(files(in: folder), id: \.self) { url in
                                    ShareLink(item: url) {
                                        Label(url.lastPathComponent, systemImage: "square.and.arrow.up")
                                    }
                                }
                            } header: { Text(folder.lastPathComponent) }
                        }
                    }.navigationTitle("本机冲突副本")
                }
            }
            if account.api == nil {
                Button("登录 Venus Remotes") { account.showLogin = true }
            } else {
                Button("立即同步") { account.sync() }.disabled(account.syncing)
                Button("退出登录", role: .destructive) { confirming = true }
                    .confirmationDialog("退出后停止同步，本机数据仍可使用。", isPresented: $confirming, titleVisibility: .visible) {
                        Button("退出登录", role: .destructive) { account.signOut() }
                    }
            }
        }
    }

    private func files(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                       options: .skipsHiddenFiles)) ?? []
    }
}

struct RemoteLoginView: View {
    @EnvironmentObject private var account: RemoteAccount
    @State private var browsing = false
    @State private var pending: (RemoteAPI, RemoteProfile)?
    @State private var error: String?
    @State private var checking = false

    var body: some View {
        NavigationStack {
            Group {
                if browsing {
                    GatewayLoginView(onCookie: verify, onFailure: {
                        browsing = false
                        error = "暂时无法打开登录页。可以先离线使用。"
                    })
                    .overlay { if checking { ProgressView().padding().background(.regularMaterial, in: Capsule()) } }
                } else {
                    ScrollView {
                        VStack(spacing: 20) {
                            Image(systemName: "person.crop.circle.badge.checkmark")
                                .font(.system(size: 54)).foregroundStyle(AppTheme.pine)
                                .padding(.top, 46)
                            Text(pending?.1.username ?? "登录 Venus Remotes")
                                .font(.title2.bold())
                            if let (_, profile) = pending {
                                Text(profile.accountId).monospaced().foregroundStyle(.secondary)
                                Text("开启后，本机已有的庶务和拾音数据（包括对话、录音原件和文档）将与该账号双向同步。为避免混入他人数据，此资料库只可连接这个账号。")
                                Button("确认账号并开启同步", action: connect)
                                    .buttonStyle(.borderedProminent).controlSize(.large)
                            } else {
                                Text("登录后可同步庶务和拾音，并在视角中使用期刊、英语训练、书架、资源和 AI 助手。高德和百炼服务自动配置到本机，退出后仍可直连使用。")
                                if let owner = account.owner {
                                    Text("请使用已绑定的账号 \(owner.username) 登录。").font(.callout)
                                }
                                Button("前往登录") { error = nil; browsing = true }
                                    .buttonStyle(.borderedProminent).controlSize(.large)
                            }
                            if let error { Text(error).foregroundStyle(.red).font(.callout) }
                            Button("暂不登录，离线使用", action: dismiss)
                        }
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 30)
                        .frame(maxWidth: 480)
                        .frame(maxWidth: .infinity)
                    }.background(AppTheme.canvas.ignoresSafeArea())
                }
            }
            .navigationTitle(RemoteAPI.base.host ?? "Venus Remotes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭", action: dismiss) }
            }
        }
        .interactiveDismissDisabled()
    }

    private func dismiss() {
        if let (api, _) = pending { Task { await api.logout() } }
        account.closeWelcome()
    }

    private func verify(_ token: String) {
        guard !checking else { return }
        checking = true
        Task {
            let api = RemoteAPI(cookie: token)
            defer { checking = false; browsing = false }
            do {
                let profile = try await api.profile()
                guard account.showLogin else { await api.logout(); return }
                if let owner = account.owner, owner != profile {
                    error = "本机资料库已绑定 \(owner.username)，请使用原账号登录。"
                    await api.logout()
                    return
                }
                pending = (api, profile)
            } catch { self.error = "无法验证登录，请联网后重试。" }
        }
    }

    private func connect() {
        guard let (api, profile) = pending else { return }
        do { try account.connect(api, profile: profile) }
        catch { self.error = "未能绑定账号，尚未上传本机数据。" }
    }
}

// Use the existing gateway's full login flow, including email verification and password recovery.
// The transient web view neither shares Safari cookies nor exposes the password to native code.
private struct GatewayLoginView: UIViewRepresentable {
    let onCookie: (String) -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: RemoteAPI.base.appendingPathComponent("venus_perspective/")))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: GatewayLoginView
        init(parent: GatewayLoginView) { self.parent = parent }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, url.scheme == "https", url.host == RemoteAPI.base.host,
                  url.port == nil || url.port == 443, url.user == nil, url.password == nil else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let store = webView.configuration.websiteDataStore.httpCookieStore
            store.getAllCookies { [weak self] cookies in
                guard let self, let cookie = cookies.first(where: {
                    $0.name == "__Host-venus" && $0.isSecure && $0.isHTTPOnly &&
                    $0.domain == RemoteAPI.base.host && $0.path == "/"
                }) else { return }
                self.parent.onCookie(cookie.value)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { parent.onFailure() }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { parent.onFailure() }
        }
    }
}
