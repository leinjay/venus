import SwiftUI

struct ChatFileImportButton: View {
    @Binding var choosing: Bool

    var body: some View {
        Button("导入文件", systemImage: "paperclip") { choosing = true }
    }
}

struct ChatFileImportMenu: View {
    @Binding var input: String
    var limit: Int?
    @State private var choosing = false

    var body: some View {
        Menu {
            ChatFileImportButton(choosing: $choosing)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 23)).foregroundStyle(AppTheme.pine)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("对话选项")
        .chatFileImporter(isPresented: $choosing, input: $input, limit: limit)
    }
}

extension View {
    func chatFileImporter(isPresented: Binding<Bool>, input: Binding<String>, limit: Int?,
                          didImport: @escaping () -> Void = {}) -> some View {
        modifier(ChatFileImporter(choosing: isPresented, input: input, limit: limit, didImport: didImport))
    }
}

private struct ChatFileImporter: ViewModifier {
    @Binding var choosing: Bool
    @Binding var input: String
    let limit: Int?
    let didImport: () -> Void

    private struct Selection: Identifiable {
        let id = UUID()
        let url: URL
    }

    @State private var selection: Selection?
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $choosing, allowedContentTypes: ChatFileText.supportedTypes) { result in
                switch result {
                case .success(let url): selection = Selection(url: url)
                case .failure(let failure):
                    if (failure as NSError).code != NSUserCancelledError { error = failure.localizedDescription }
                }
            }
            .sheet(item: $selection) { file in
                ChatFilePreview(url: file.url, input: $input, limit: limit, didImport: didImport)
            }
            .alert("无法打开文件", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
    }
}

private struct ChatFilePreview: View {
    let url: URL
    @Binding var input: String
    let limit: Int?
    let didImport: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var reading = true
    @State private var error: String?

    private var prefix: String { (input.isEmpty ? "" : "\n\n") + "【" + url.lastPathComponent + "】\n" }
    private var available: Int? { limit.map { max(0, $0 - input.count - prefix.count) } }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text(url.lastPathComponent).font(.headline)
                if reading { ProgressView("正在读取文件…") }
                else if let error { Text(error).foregroundStyle(.secondary) }
                else {
                    TextEditor(text: $text).accessibilityLabel("要加入消息的文字")
                    if let available, text.count > available {
                        Text("本轮还可加入 \(available) 字，请编辑摘录。").font(.caption)
                        if available > 0 {
                            Button("使用前 \(available) 字") { text = String(text.prefix(available)) }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle("导入文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("加入消息") {
                        let addition = prefix + text
                        input += addition
                        didImport()
                        dismiss()
                    }
                    .disabled(reading || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              available.map { text.count > $0 } == true)
                }
            }
        }
        .task {
            let fileURL = url
            let result = await Task.detached(priority: .userInitiated) { Result { try ChatFileText.read(fileURL) } }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let content): text = content
            case .failure(let failure): error = failure.localizedDescription
            }
            reading = false
        }
    }
}
