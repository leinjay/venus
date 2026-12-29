#if os(iOS)
import SwiftUI
import UIKit
import AVFoundation

struct ModelIcon: View {
    let modelID: String
    var size: CGFloat = 22
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let logo = ModelConfiguration.logo(for: modelID) {
                Image(logo).resizable().scaledToFit()
                    .padding(logo == "KimiLogo" ? 2 : 0)
                    .background(logo == "KimiLogo" && scheme == .dark ? Color.white : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5))
            } else {
                Image(systemName: "sparkles").font(.system(size: size * 0.8, weight: .medium))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct ModelLabel: View {
    let title: String
    let provider: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).lineLimit(1).minimumScaleFactor(0.85)
            if let provider, !provider.isEmpty {
                Text(provider)
                    .font(.caption2)
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ChatAuthorLabel: View {
    let model: String
    var date: Date?
    var isUser = false
    var provider: String?
    var modelTimeMs: Int?

    var body: some View {
        HStack(spacing: 8) {
            if !isUser { icon }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 2) {
                ModelLabel(title: model, provider: provider)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                HStack(spacing: 8) {
                    if let date {
                        Text(date, format: Calendar.current.isDateInToday(date)
                             ? .dateTime.hour().minute().second() : .dateTime.year().month().day().hour().minute().second())
                            .accessibilityLabel(date.formatted(date: .abbreviated, time: .standard))
                    }
                    if let time = AssistantTrace.modelTimeLabel(modelTimeMs) {
                        Text(time).foregroundStyle(.secondary)
                    }
                }
                .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }
            if isUser { icon }
        }
        .accessibilityElement(children: .combine)
    }

    private var icon: some View {
        Group {
            if isUser { Image(systemName: "person").foregroundStyle(.secondary) }
            else { ModelIcon(modelID: model, size: 19).foregroundStyle(ChatColors.accent) }
        }
        .frame(width: 30, height: 30)
        .background(ChatColors.bubble, in: Circle())
        .accessibilityHidden(true)
    }
}

@MainActor
final class ChatSpeech: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = ChatSpeech()
    @Published private(set) var owner: UUID?
    private lazy var synth: AVSpeechSynthesizer = {
        let value = AVSpeechSynthesizer()
        value.delegate = self
        return value
    }()
    private var utterance: AVSpeechUtterance?

    func toggle(_ id: UUID, text: String) {
        let wasPlaying = owner == id
        stop()
        guard !wasPlaying else { return }
        let phrase = AVSpeechUtterance(string: text)
        owner = id
        utterance = phrase
        synth.speak(phrase)
    }

    func stop() {
        guard owner != nil else { return }
        owner = nil
        utterance = nil
        synth.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish phrase: AVSpeechUtterance) {
        completed(ObjectIdentifier(phrase))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel phrase: AVSpeechUtterance) {
        completed(ObjectIdentifier(phrase))
    }

    nonisolated private func completed(_ id: ObjectIdentifier) {
        Task { @MainActor in
            guard let current = utterance, ObjectIdentifier(current) == id else { return }
            owner = nil
            utterance = nil
        }
    }
}

@MainActor
struct ChatReplyActions: View {
    let text: String
    let markdown: Bool
    let quote: ((String) -> Void)?
    var edit: (() -> Void)?
    var isUser = false
    @ObservedObject private var speech = ChatSpeech.shared
    @State private var id = UUID()
    @State private var feedback: String?
    @State private var selecting = false
    private var plain: String { markdown ? ChatMarkdownDocument(text).plainText : text }
    private var playing: Bool { speech.owner == id }

    init(text: String, markdown: Bool = true, quote: ((String) -> Void)? = nil,
         edit: (() -> Void)? = nil, isUser: Bool = false) {
        self.text = text
        self.markdown = markdown
        self.quote = quote
        self.edit = edit
        self.isUser = isUser
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(isUser ? "复制问题" : "复制回答", systemImage: feedback == "已复制" ? "checkmark" : "doc.on.doc") {
                copy(plain)
            }
            if let edit { Button("编辑问题", systemImage: "pencil", action: edit) }
            if let quote {
                Button(isUser ? "引用问题" : "引用回答", systemImage: "text.quote") { quote(plain) }
            }
            if !isUser {
                Button(playing ? "停止朗读" : "朗读回答", systemImage: playing ? "stop.circle.fill" : "speaker.wave.2") {
                    speech.toggle(id, text: plain)
                }
                .foregroundStyle(playing ? ChatColors.accent : Color.secondary)
            }
            Menu {
                ShareLink(item: text) { Label("分享", systemImage: "square.and.arrow.up") }
                if markdown {
                    Button("复制 Markdown", systemImage: "doc.plaintext") { copy(text) }
                }
                Button("选择文字", systemImage: "text.viewfinder") { selecting = true }
            } label: {
                Label("更多操作", systemImage: "ellipsis")
            }
            if let feedback { Text(feedback).font(.caption).lineLimit(1) }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(ChatActionStyle())
        .foregroundStyle(.secondary)
        .sheet(isPresented: $selecting) {
            NavigationStack {
                ScrollView {
                    ChatMarkdownText(text: text, allowsLinks: false, plain: !markdown, quote: quote)
                        .padding(16)
                }
                .navigationTitle("选择文字")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { selecting = false } }
            }
        }
        .task(id: feedback) {
            guard feedback != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            feedback = nil
        }
        .onDisappear { if playing { speech.stop() } }
    }

    private func copy(_ content: String) {
        let board = UIPasteboard.general
        let previous = board.changeCount
        board.string = content
        feedback = board.changeCount != previous ? "已复制" : "复制失败"
    }

    private struct ChatActionStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.font(.system(size: 16, weight: .medium))
                .frame(width: 36, height: 40)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.45 : 1)
        }
    }
}
#endif
