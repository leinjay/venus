import AuthenticationServices
import SwiftUI
import WebKit

struct RemoteAccountSection: View {
    @EnvironmentObject private var account: RemoteAccount
    @EnvironmentObject private var navigation: AppNavigation
    @State private var confirming = false
    @State private var panel: ReaderPanel?
    @State private var pendingSection: ReaderSection?
    @State private var words = false
    @State private var offline = false

    var body: some View {
        Section("Venus Remotes") {
            if let client = account.reader {
                Button { panel = .personal } label: {
                    HStack(spacing: 12) {
                        ReaderAvatar(client: client, size: 46)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(client.displayName).font(.headline).foregroundStyle(AppTheme.ink)
                            let role = client.profile == nil ? "" : (client.admin ? "管理员 · " : "普通账户 · ")
                            Text(role + client.owner.accountId).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("账户设置").font(.subheadline)
                        Image(systemName: "chevron.right").font(.caption)
                    }
                }
                .task { if client.profile == nil { try? await client.loadProfile() } }
                .sheet(item: $panel, onDismiss: {
                    if let pendingSection { open(pendingSection) }
                    pendingSection = nil
                }) { panel in
                    ReaderAccount(panel: panel, showBooks: { pendingSection = .books },
                                  feedback: { pendingSection = .feedback })
                        .environment(client)
                }
                if client.admin {
                    Button("账户管理", systemImage: "person.2") { panel = .admin }
                }
            } else if let owner = account.owner {
                LabeledContent(owner.username, value: owner.accountId)
            }
            Label(account.status, systemImage: account.api == nil ? "iphone" : "arrow.triangle.2.circlepath")
                .font(.subheadline).foregroundStyle(.secondary)
            if !account.conflicts.isEmpty {
                NavigationLink("冲突副本（\(account.conflicts.count)）") {
                    List {
                        Section {
                            Text("两端同时修改了同一条记录。未采用的版本和附件可从这里导出，名称带 remote 的是服务器副本。")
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
                    }.navigationTitle("冲突副本")
                }
            }
            if account.api == nil {
                Button("登录 Venus Remotes") { account.showLogin = true }
            } else {
                MCPSettingsLinks()
                Button("立即同步") { account.sync() }.disabled(account.syncing)
                Button("退出登录", role: .destructive) { confirming = true }
                    .confirmationDialog("退出后停止同步，本机数据仍可使用。", isPresented: $confirming, titleVisibility: .visible) {
                        Button("退出登录", role: .destructive) { account.signOut() }
                    }
            }
        }
        if let client = account.reader {
            Section {
                Button("我的书架", systemImage: "books.vertical") { open(.books) }
                Button("我的生词本", systemImage: "character.book.closed") { words = true }
                    .sheet(isPresented: $words) { VocabularyBook().environment(client) }
                Button("离线阅读", systemImage: "arrow.down.circle") { offline = true }
                    .sheet(isPresented: $offline) {
                        PerspectiveLibraryView(isSelected: true, store: client.library)
                            .presentationDragIndicator(.visible)
                    }
            } header: { Text("视角") } footer: {
                Text("推荐内容共享。生词和学习记录按账户保存在本机，AI 对话按账户保存。")
            }
        }
    }

    private func open(_ section: ReaderSection) {
        guard let client = account.reader else { return }
        client.section = section
        navigation.selectedTab = .perspective
        navigation.settings = nil
    }

    private func files(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                       options: .skipsHiddenFiles)) ?? []
    }
}

struct RemoteLoginView: View {
    @EnvironmentObject private var account: RemoteAccount
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var appleAccount: AppleAccountStore
    @State private var gateway = GatewayLogin()
    @State private var form = GatewayForm()
    @State private var pending: (RemoteAPI, RemoteProfile)?
    @State private var busy = false
    @State private var problem = ""
    @State private var name = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var email = ""
    @State private var relationship = ""
    @State private var code = ""
    @State private var remember = false
    @State private var work: Task<Void, Never>?

    private var symbol: String {
        if pending != nil { return "person.crop.circle.badge.checkmark" }
        switch form.mode {
        case .login: return "person.fill"
        case .register: return "person.badge.plus"
        case .reset: return "lock.rotation"
        case .bind: return "envelope"
        case .registered, .changed: return "checkmark"
        }
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 12) {
                        Image(systemName: symbol)
                            .font(.title2.weight(.medium)).foregroundStyle(AppTheme.pine)
                            .frame(width: 54, height: 54).background(AppTheme.sage, in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Venus Remotes").font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.pine)
                            Text(pending == nil ? form.mode.rawValue : "确认账号")
                                .font(.title.bold()).accessibilityAddTraits(.isHeader)
                        }
                        Spacer()
                        if busy { ProgressView() }
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        if let (_, profile) = pending {
                            Text(profile.username).font(.title3.bold())
                            hint(profile.accountId).padding(.top, 4)
                            Divider().padding(.vertical, 16)
                            hint("开启后，本机已有的庶务和拾音数据（包括对话、录音原件和文档）及常用偏好将与该账号双向同步。此资料库只可连接这个账号。")
                            errors
                            primary("确认账号并开启同步", action: connect)
                        } else if form.mode == .login {
                            signIn
                        } else {
                            enrollment
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .surfaceCard(padding: 20)
                    .disabled(busy)
                    if AppleAccountStore.isSignInEnabled, pending == nil, form.mode == .login {
                        VStack(spacing: 8) {
                            if let profile = appleAccount.profile {
                                Text(profile.name ?? "已通过 Apple 登录")
                                Button("退出 Apple 登录", role: .destructive, action: appleAccount.signOut)
                            } else {
                                SignInWithAppleButton(.signIn, onRequest: appleAccount.prepareSignIn) { result in
                                    appleAccount.completeSignIn(result)
                                    if case .success = result, appleAccount.profile != nil { close() }
                                }
                                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                                .frame(height: 44)
                            }
                            if let errorMessage = appleAccount.errorMessage {
                                Text(errorMessage).font(.footnote).foregroundStyle(.red)
                            }
                            hint("通过 Apple 登录后使用本机资料。同步和在线阅读需要登录 Venus Remotes。")
                        }
                    }
                    Button(action: close) {
                        Label("暂不登录，离线使用", systemImage: "iphone")
                            .font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.pine)
                            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }
                }
                .frame(maxWidth: 460)
                .padding(.horizontal, 20).padding(.vertical, 26)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }.scrollDismissesKeyboard(.interactively)
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .foregroundStyle(AppTheme.ink)
        .tint(AppTheme.pine).buttonStyle(.plain)
        .interactiveDismissDisabled()
        .onAppear { if form.endpoint == nil && pending == nil { start() } }
        .onDisappear { work?.cancel() }
    }

    private var signIn: some View {
        Group {
            hint("同步庶务和拾音，在视角阅读期刊、练习英语。")
            if let owner = account.owner { hint("请使用已绑定的账号 \(owner.username) 登录。").padding(.top, 8) }
            heading("账号")
            box { TextField("请输入登录名", text: $name).textContentType(.username).accessibilityLabel("账号") }
            HStack(alignment: .lastTextBaseline) {
                heading("密码")
                Spacer()
                action("忘记密码？") { start(reset: true) }
            }
            passwordBox("密码", value: $password, current: true)
            Toggle(isOn: $remember) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("记住登录").font(.subheadline.weight(.medium))
                    Text("7 天后需重新登录").font(.caption).foregroundStyle(AppTheme.ink.opacity(0.68))
                }
            }.padding(.top, 16)
            errors
            if form.endpoint == nil {
                primary(busy ? "登录" : "重新连接") { start() }
            } else {
                primary("登录") {
                    guard !name.isEmpty && !password.isEmpty else { problem = "请输入账号和密码。"; return }
                    var fields = ["username": name, "password": password]
                    if remember { fields["remember"] = "1" }
                    submit(fields)
                }
            }
            if form.registration {
                Divider().padding(.top, 21)
                HStack(spacing: 3) {
                    hint("还没有账号？")
                    action("申请注册") { submit(["intent": "register"]) }
                }.frame(maxWidth: .infinity).padding(.top, 16)
            }
        }
    }

    @ViewBuilder private var enrollment: some View {
        switch form.mode {
        case .registered: hint("邮箱已验证。管理员审批通过后，你就可以使用申请的账号和密码登录。")
        case .changed: hint("所有设备的旧登录已失效，请使用新密码登录。")
        default:
            hint(form.mode == .register ? "请说明你与网站管理者的关系。邮箱验证后提交申请，由管理员审批。" :
                    form.mode == .bind ? "账号密码已验证。首次使用前，请验证并绑定你本人的邮箱。" :
                    "输入账号已验证的绑定邮箱，用验证码设置新密码。未绑定邮箱请联系管理员。")
            if !form.notice.isEmpty { Text(form.notice).padding(12).background(AppTheme.sage, in: .rect(cornerRadius: 14)).padding(.top, 14) }
            heading("邮箱地址")
            box { TextField("请输入邮箱地址", text: $email).keyboardType(.emailAddress).textContentType(.emailAddress).accessibilityLabel("邮箱地址") }
                .disabled(form.sent || form.fixed)
            if form.mode == .register {
                heading("登录名")
                box { TextField("请输入登录名", text: $name).textContentType(.username).accessibilityLabel("登录名") }
                hint("以小写字母开头，可用数字、点、横线和下划线。")
                heading("你与网站管理者的关系")
                box { TextField("请说明你是谁，以及你们如何认识", text: $relationship, axis: .vertical).lineLimit(2...5) }
            }
            if form.sent {
                heading("邮箱验证码")
                box { TextField("6 位数字", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode) }
                if form.mode != .bind {
                    let label = form.mode == .reset ? "新密码" : "设置密码"
                    heading(label)
                    passwordBox(label, value: $password)
                    heading("确认密码")
                    passwordBox("确认密码", value: $confirm)
                    hint("至少 10 个字符，需包含英文字母和数字。")
                }
            }
            errors
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let wait = max(0, Int(ceil(form.wait.timeIntervalSince(timeline.date))))
                let button = form.mode == .register ? "提交注册申请" : form.mode == .reset ? "重置密码" : "验证并登录"
                primary(form.sent ? button : wait > 0 ? "\(wait) 秒后重新发送" : "发送验证码") { enroll(send: !form.sent) }
                    .disabled(form.disabled || (!form.sent && wait > 0))
                if form.sent {
                    HStack {
                        if !form.fixed { action("更换邮箱") { submit(["intent": form.mode.intent]) } }
                        Spacer()
                        action(wait == 0 ? "重新发送" : "\(wait) 秒后重新发送") { enroll(send: true) }.disabled(wait > 0)
                    }.padding(.top, 12)
                }
            }
        }
        Divider().padding(.vertical, 16)
        action("返回登录") { start() }.frame(maxWidth: .infinity)
    }

    private func enroll(send: Bool) {
        guard !email.isEmpty else { problem = "请输入邮箱地址。"; return }
        var fields = ["email": email, "intent": form.mode.intent + (send ? "-send" : "-confirm")]
        if form.mode == .register {
            guard !name.isEmpty, !relationship.isEmpty else { problem = "请填写登录名和关系说明。"; return }
            fields["username"] = name
            fields["relationship"] = relationship
        }
        if !send {
            guard code.count == 6 else { problem = "请输入 6 位验证码。"; return }
            fields["code"] = code
            if form.mode != .bind {
                guard confirm == password else { problem = "两次输入的密码不一致。"; return }
                fields["password"] = password
                fields["confirmPassword"] = confirm
            }
        }
        submit(fields)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).padding(.top, 18)
    }
    private func hint(_ text: String) -> some View {
        Text(text).font(.subheadline).lineSpacing(4).foregroundStyle(AppTheme.ink.opacity(0.72)).fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private var errors: some View {
        if !problem.isEmpty { Label(problem, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(AppTheme.terracotta).padding(.top, 12) }
    }
    private func action(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(title, action: run).font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.pine).frame(minHeight: 36)
    }
    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 50).background(AppTheme.pine, in: .rect(cornerRadius: 16))
        }.padding(.top, 20)
    }
    private func box<Body: View>(@ViewBuilder _ make: () -> Body) -> some View {
        make().font(.body).textInputAutocapitalization(.never).autocorrectionDisabled()
            .padding(.horizontal, 13).frame(minHeight: 47)
            .background(AppTheme.canvas, in: .rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(AppTheme.line).allowsHitTesting(false) }
            .padding(.top, 8)
    }
    private func passwordBox(_ title: String, value: Binding<String>, current: Bool = false) -> some View {
        box { LoginSecret(title: title, value: value, current: current) }
    }

    private func start(reset: Bool = false) {
        gateway = GatewayLogin()
        form = GatewayForm()
        email = ""; code = ""; relationship = ""; name = ""
        run { try await gateway.begin(reset: reset) }
    }
    private func submit(_ fields: [String: String]) {
        run { try await gateway.submit(form, fields: fields) }
    }
    private func run(_ operation: @escaping () async throws -> GatewayLogin.Step) {
        guard !busy else { return }
        busy = true
        problem = ""; password = ""; confirm = ""
        work = Task {
            defer { busy = false }
            do {
                switch try await operation() {
                case .form(let next):
                    try Task.checkCancellation()
                    if next.mode != form.mode || !next.sent { code = "" }
                    if next.mode == .register && form.mode == .login { name = "" }
                    email = next.email
                    form = next
                    problem = next.error
                case .authenticated(let api):
                    do {
                        let profile = try await api.profile()
                        guard !Task.isCancelled && account.showLogin else { await api.logout(); return }
                        guard account.owner == nil || account.owner == profile else {
                            throw RemoteFailure.wrongOwner
                        }
                        pending = (api, profile)
                    } catch {
                        await api.logout()
                        throw error
                    }
                }
            } catch RemoteFailure.wrongOwner {
                form = GatewayForm()
                problem = "本机资料库已绑定其他账号，请使用原账号登录。"
            } catch {
                if Task.isCancelled { return }
                form = GatewayForm()
                problem = "登录会话已失效或网络暂时不可用，请重新连接。"
            }
        }
    }
    private func close() {
        work?.cancel()
        if let (api, _) = pending { Task { await api.logout() } }
        account.closeWelcome()
    }
    private func connect() {
        guard let (api, profile) = pending else { return }
        do { try account.connect(api, profile: profile) }
        catch { problem = "未能绑定账号，尚未上传本机数据。" }
    }
}

private struct LoginSecret: View {
    let title: String
    @Binding var value: String
    let current: Bool
    @State private var visible = false
    var body: some View {
        HStack {
            Group {
                if visible { TextField(title, text: $value) }
                else { SecureField(title, text: $value) }
            }.textContentType(current ? .password : .newPassword).accessibilityLabel(title)
            Button(visible ? "隐藏密码" : "显示密码", systemImage: visible ? "eye.slash" : "eye") {
                visible.toggle()
            }.labelStyle(.iconOnly).foregroundStyle(AppTheme.pine).frame(width: 44, height: 44)
        }
    }
}

// Clear cookies left by pre-native versions, without creating a new WebKit profile.
@MainActor
enum LegacyReaderCookies {
    static func clear(_ api: RemoteAPI, owner: RemoteProfile) {
        let key = "venus.perspective.profile." + Data((RemoteAPI.origin + "|" + owner.accountId).utf8).venusDigest
        guard let value = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: value) else { return }
        let jar = WKWebsiteDataStore(forIdentifier: id).httpCookieStore
        jar.getAllCookies { cookies in
            for cookie in cookies where cookie.name == "__Host-venus" && cookie.domain == RemoteAPI.base.host &&
                cookie.value == api.cookie {
                jar.delete(cookie)
            }
        }
    }
}
