import SwiftUI
import PhotosUI

enum ReaderPanel: String, Identifiable {
    case personal = "个人账户", admin = "账户管理"
    var id: Self { self }
}

struct ReaderAvatar: View {
    let client: ReaderClient
    let size: CGFloat
    static let colors: [(String, UInt)] = [("blue",0x345ec2),("mint",0x127665),("violet",0x7851b6),("amber",0xa45919),("rose",0xb34a69),("slate",0x47556e)]
    var body: some View {
        Group {
            if let data = client.avatar, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(String(client.displayName.prefix(1)).uppercased()).foregroundStyle(.white).bold()
                    .frame(width: size, height: size).background(Color(hex: Self.colors.first { $0.0 == client.profile?.color }?.1 ?? 0x345ec2))
            }
        }.frame(width: size, height: size).clipShape(Circle())
    }
}

struct ReaderAccount: View {
    @Environment(ReaderClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let panel: ReaderPanel
    let showBooks, feedback: () -> Void
    @State private var directory: ReaderDirectoryAccounts?
    @State private var nickname = ""
    @State private var bio = ""
    @State private var color = "blue"
    @State private var picture: PhotosPickerItem?
    @State private var photo = "keep"
    @State private var preview: UIImage?
    @State private var status = ""
    @State private var pending: Action?
    @State private var busy = false
    @State private var current = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var username = ""
    @State private var email = ""
    @State private var code = ""
    @State private var sent = false
    @State private var waitUntil = Date.distantPast
    @State private var result = ""
    private struct Action: Identifiable {
        let kind: ReaderClient.AccountAction
        let title: String
        var fields = [String:String]()
        var id: String { title }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(panel.rawValue).font(.title2.bold())
                        Spacer()
                        if panel == .personal { Button("我的书架 →") { dismiss(); showBooks() } }
                        else { Button("刷新") { Task { await reload() } } }
                    }
                    if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
                    if let user = client.profile {
                        if panel == .personal { personal(user) }
                        else if let directory { management(directory) }
                    } else if !busy { Button("重新加载") { Task { await reload() } } }
                    if busy { ProgressView() }
                }.padding().disabled(busy)
            }.background(AppTheme.canvas).navigationTitle("Venus Remotes").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { dismiss() } }.refreshable { await reload() }
        }.tint(AppTheme.pine).textFieldStyle(.roundedBorder).task { await reload() }
            .sheet(item: $pending, onDismiss: resetFields) { action in dialog(action) }
    }

    @ViewBuilder private func personal(_ user: ReaderIdentity) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                ReaderAvatar(client: client, size: 56)
                VStack(alignment: .leading) {
                    Text(client.displayName).font(.title3.bold())
                    Text(user.canCreate ? "管理员" : "普通账户").font(.footnote).foregroundStyle(.secondary)
                }
            }
            LabeledContent("登录名", value: user.username)
            LabeledContent("账号 ID") {
                Text(user.accountId).monospaced()
                Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = user.accountId }.labelStyle(.iconOnly)
            }
            LabeledContent("邮箱", value: user.email?.isEmpty == false ? user.email! : "未绑定")
            if user.mailReady == true && (!user.canCreate || user.emailVerified != true) {
                Button(user.emailVerified == true ? "更换邮箱" : "验证邮箱") {
                    email = user.emailVerified == true ? "" : user.email ?? ""
                    pending = Action(kind: .email, title: user.emailVerified == true ? "更换邮箱" : "验证邮箱")
                }
            }
            MCPSettingsLinks()
            Button("修改密码", systemImage: "lock") { pending = Action(kind: .password, title: "修改密码") }.buttonStyle(.bordered)
        }.readerCard()
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑资料").font(.headline)
            HStack {
                if let preview { Image(uiImage: preview).resizable().frame(width: 54,height: 54).clipShape(Circle()) }
                else if photo == "keep" { ReaderAvatar(client: client, size: 54) }
                PhotosPicker("选择图片", selection: $picture, matching: .images)
                    .onChange(of: picture) { _, item in Task { await select(item) } }
                if preview != nil || user.hasAvatar == true {
                    Button("移除头像") { picture = nil; photo = "remove"; preview = nil }
                }
            }
            HStack {
                ForEach(ReaderAvatar.colors, id: \.0) { name, tint in
                    Button {
                        color = name
                    } label: {
                        Circle().fill(Color(hex: tint)).frame(width: 30, height: 30)
                            .overlay { if name == color { Image(systemName: "checkmark").foregroundStyle(.white) } }
                    }.accessibilityLabel(name)
                }
            }
            Text("昵称").font(.subheadline.bold())
            TextField("昵称", text: $nickname)
            Text("个人简介　\(bio.count) / 120").font(.subheadline.bold())
            TextField("个人简介", text: $bio, axis: .vertical).lineLimit(2...5)
            HStack {
                Button("还原") { restore(user) }
                Spacer()
                Button("保存修改") { Task { await save() } }.buttonStyle(.borderedProminent)
                    .disabled(bio.count > 120 || nickname.count > 32)
            }
            if !status.isEmpty { Text(status).font(.footnote) }
        }.readerCard()
    }

    @ViewBuilder private func management(_ data: ReaderDirectoryAccounts) -> some View {
        HStack {
            Text("\(data.users.count) 个账号").font(.subheadline)
            Spacer()
            Button("新增账号", systemImage: "plus") { pending = Action(kind: .users, title: "新增账号") }
                .buttonStyle(.borderedProminent).disabled(!data.mailReady)
        }
        Text(data.mailReady ? "管理员发信邮箱已启用" : "管理员发信邮箱尚未启用，请在服务器本机设置。").font(.footnote)
        VStack(alignment: .leading, spacing: 12) {
            Text("注册审批 · \(data.applications.count)").font(.headline)
            ForEach(data.applications) { item in
                Text(item.username + " · " + item.email).bold()
                Text(item.relationship)
                HStack {
                    Button("通过") { pending = Action(kind: .review, title: "通过 \(item.username) 的申请", fields: ["requestId":item.id, "action":"approve"]) }
                    Button("拒绝", role: .destructive) { pending = Action(kind: .review, title: "拒绝 \(item.username) 的申请", fields: ["requestId":item.id, "action":"reject"]) }
                }.buttonStyle(.bordered)
            }
        }.readerCard()
        Button("查看用户反馈 →") { dismiss(); feedback() }.readerCard()
        NavigationLink("安装包管理") { InstallationView(managing: true) }.readerCard()
        ForEach(data.users, id: \.accountId) { user in
            HStack {
                VStack(alignment: .leading) {
                    Text(user.username).bold()
                    Text(user.accountId + (user.canCreate ? " · 管理员" : "")).font(.footnote)
                    Text(user.email).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if user.enabled {
                    NavigationLink("发起安装") { InstallationView(target: user.accountId, name: user.username) }
                        .buttonStyle(.bordered)
                }
                if !user.canCreate {
                    let label = user.enabled ? "停用" : "启用"
                    Button(label) {
                        pending = Action(kind: .status, title: label + " " + user.username, fields: ["accountId":user.accountId,"action":user.enabled ? "disable" : "enable"])
                    }.buttonStyle(.bordered)
                }
            }.readerCard()
        }
    }

    private func dialog(_ action: Action) -> some View {
        NavigationStack {
            Form {
                if action.kind == .users {
                    TextField("登录名", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                if action.kind == .users || action.kind == .email {
                    TextField("邮箱地址", text: $email).keyboardType(.emailAddress).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().disabled(sent)
                }
                SecureField("当前登录密码", text: $current).textContentType(.password)
                if action.kind == .password || action.kind == .users {
                    SecureField("新密码", text: $password).textContentType(.newPassword)
                    SecureField("确认密码", text: $confirm).textContentType(.newPassword)
                    Text("至少 10 个字符，需包含英文字母和数字。").font(.footnote)
                    if action.kind == .password { Text("修改后所有设备都需要重新登录。").font(.footnote) }
                }
                if action.kind == .email {
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        let seconds = max(0, Int(ceil(waitUntil.timeIntervalSince(tick.date))))
                        Button(seconds > 0 ? "\(seconds) 秒后可重发" : "发送验证码") { Task { await commit(action, sending: true) } }
                            .disabled(current.isEmpty || email.isEmpty || seconds > 0)
                    }
                    if sent { TextField("邮箱验证码", text: $code).textContentType(.oneTimeCode).keyboardType(.numberPad) }
                }
                if !result.isEmpty { Text(result).foregroundStyle(.secondary) }
                Button("确认" + action.title) { Task { await commit(action) } }
                    .disabled(current.isEmpty || (action.kind == .email && (!sent || code.count != 6)))
            }.disabled(busy).navigationTitle(action.title).navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("取消") { pending = nil }.disabled(busy) }
        }.interactiveDismissDisabled(busy)
    }

    private func commit(_ action: Action, sending: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        var fields = action.fields
        fields["currentPassword"] = current
        if action.kind == .users || action.kind == .password {
            guard password == confirm, password.count >= 10 else { result = "请检查两次输入的新密码。"; return }
            fields["password"] = password; fields["confirmPassword"] = confirm
        }
        if action.kind == .users { fields["username"] = username; fields["email"] = email }
        if action.kind == .email {
            fields["email"] = email
            let prefix = client.profile?.emailVerified == true ? "" : "verify-"
            fields["action"] = prefix + (sending ? "send" : "confirm")
            if !sending { fields["code"] = code }
        }
        do {
            try await client.updateAccount(action.kind, fields)
            if sending { result = "验证码已发送。"; sent = true; waitUntil = Date().addingTimeInterval(60); return }
            pending = nil
            if action.kind == .password {
                if client.account?.api?.cookie == client.api.cookie { client.account?.signOut(expired: true) }
                return
            }
            await reload()
        } catch { result = error.localizedDescription }
    }

    private func resetFields() {
        current = ""; password = ""; confirm = ""; username = ""; email = ""; code = ""; result = ""; sent = false
    }

    private func restore(_ user: ReaderIdentity) {
        nickname = user.displayName ?? ""; color = user.color ?? "blue"; bio = user.bio ?? ""
        picture = nil; preview = nil; photo = "keep"
    }

    private func select(_ item: PhotosPickerItem?) async {
        guard let item, let data = try? await item.loadTransferable(type: Data.self), picture == item,
              let image = UIImage(data: data), min(image.size.width, image.size.height) > 0 else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 192,height: 192), format: format).image { _ in
            let scale = 192 / min(image.size.width,image.size.height)
            let width = image.size.width * scale, height = image.size.height * scale
            image.draw(in: CGRect(x: (192-width)/2, y: (192-height)/2, width: width, height: height))
        }
        guard let jpeg = photo.jpegData(compressionQuality: 0.83), jpeg.count <= 65536 else { status = "头像过大，请重新选择。"; return }
        preview = photo
        self.photo = "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }

    private func save() async {
        busy = true
        defer { busy = false }
        do {
            try await client.updateAccount(.profile, ["displayName":nickname,"color":color,"bio":bio,"avatar":photo])
            await reload()
            if status.isEmpty { status = "资料已保存" }
        } catch { status = error.localizedDescription }
    }

    private func reload() async {
        busy = true; status = ""
        defer { busy = false }
        do {
            try await client.loadProfile()
            if let user = client.profile { restore(user) }
            if panel == .admin { directory = try await client.members() }
        } catch { status = error.localizedDescription }
    }
}
