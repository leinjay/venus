import SwiftUI
import AVFoundation

struct LookupRequest: Identifiable {
    let id = UUID()
    let text: String
    let context: String
}

struct ReaderLookup: View {
    @Environment(ReaderClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let request: LookupRequest
    var showBookLink = true
    @State private var query = ""
    @State private var language = "zh"
    @State private var definition: ReaderDefinition?
    @State private var lookupMessage = ""
    @State private var speaking = AVSpeechSynthesizer()
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                dictionary.padding()
                if showBookLink { Button("我的生词本") { showingWords = true } }
            }
            .background(ReaderTheme.canvas)
            .navigationTitle("查词翻译").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .sheet(isPresented: $showingWords) { VocabularyBook().environment(client) }
        }
        .presentationDetents([.medium, .large])
        .task { query = request.text; focused = query.isEmpty; await lookup() }
        .onChange(of: language) { _, _ in Task { await lookup() } }
        .onDisappear { speaking.stopSpeaking(at: .immediate) }
    }

    @State private var showingWords = false
    private var dictionary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("输入单词或句子", text: $query).textFieldStyle(.roundedBorder).focused($focused).onSubmit { Task { await lookup() } }
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                Picker("释义", selection: $language) {
                    Text("中").tag("zh"); Text("英").tag("en")
                }.frame(width: 68)
                Button("查询") { Task { await lookup() } }
            }
            if !lookupMessage.isEmpty { Text(lookupMessage).textSelection(.enabled) }
            if let definition {
                HStack {
                    Text(definition.word).bold()
                    Text(definition.phonetic ?? "").font(.subheadline)
                    Button("发音", systemImage: "speaker.wave.2") {
                        let utterance = AVSpeechUtterance(string: definition.word)
                        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
                        speaking.speak(utterance)
                    }.labelStyle(.iconOnly)
                    Spacer()
                    let saved = client.study.words.contains { $0.id == definition.id }
                    Button(saved ? "已加入" : "加入生词本") {
                        let example = request.context.components(separatedBy: "\n").first { $0.localizedCaseInsensitiveContains(definition.word) } ?? ""
                        client.study.words.insert(.init(definition: definition, context: example), at: 0)
                    }.disabled(saved)
                }
                Text(definition.meanings.joined(separator: "\n")).textSelection(.enabled)
            }
        }.padding().background(ReaderTheme.surface, in: .rect(cornerRadius: 14))
    }

    private func lookup() async {
        struct Result: Decodable { let entry: ReaderDefinition? }
        struct Translation: Decodable { let translation: String }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        definition = nil
        lookupMessage = "正在查询…"
        do {
            if text.range(of: #"^[A-Za-z'’-]+$"#, options: .regularExpression) != nil,
               let word = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
                let result: Result = try await client.json("dictionary?q=\(word)&lang=\(language)")
                if query.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                    definition = result.entry
                    lookupMessage = result.entry == nil ? "未找到释义" : ""
                }
            } else {
                let result: Translation = try await client.json("translate", ["text": text])
                if query.trimmingCharacters(in: .whitespacesAndNewlines) == text { lookupMessage = result.translation }
            }
        } catch { lookupMessage = error.localizedDescription }
    }

}
