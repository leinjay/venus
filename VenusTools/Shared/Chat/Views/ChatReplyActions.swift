#if os(iOS)
import SwiftUI
import UIKit
import AVFoundation

struct ChatAuthorLabel: View {
    let model: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppTheme.pine)
                .frame(width: 26, height: 26)
                .background(AppTheme.sage, in: Circle())
                .accessibilityHidden(true)
            Text(model).font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.ink).textSelection(.enabled)
        }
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
    @ObservedObject private var speech = ChatSpeech.shared
    @State private var id = UUID()
    @State private var feedback: String?
    private var plain: String { markdown ? ChatMarkdownDocument(text).plainText : text }
    private var playing: Bool { speech.owner == id }

    init(text: String, markdown: Bool = true, quote: ((String) -> Void)? = nil) {
        self.text = text
        self.markdown = markdown
        self.quote = quote
    }

    var body: some View {
        HStack(spacing: 0) {
            Button("复制回答", systemImage: feedback == "已复制" ? "checkmark" : "doc.on.doc") { copy(plain) }
            if let quote {
                Button("引用回答", systemImage: "text.quote") { quote(plain) }
            }
            Button(playing ? "停止朗读" : "朗读回答", systemImage: playing ? "stop.circle.fill" : "speaker.wave.2") {
                speech.toggle(id, text: plain)
            }
            .foregroundStyle(playing ? AppTheme.pine : AppTheme.secondary)
            ShareLink(item: text) { Label("分享回答", systemImage: "square.and.arrow.up") }
            if markdown {
                Menu {
                    Button("复制 Markdown", systemImage: "doc.plaintext") { copy(text) }
                } label: {
                    Label("更多操作", systemImage: "ellipsis")
                }
            }
            if let feedback { Text(feedback).font(.caption).lineLimit(1) }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(ChatActionStyle())
        .foregroundStyle(AppTheme.secondary)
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
            configuration.label.font(.body)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.45 : 1)
        }
    }
}
#endif
