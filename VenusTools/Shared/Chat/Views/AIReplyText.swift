import SwiftUI

#if os(iOS)
/// Packet arrivals and display cadence are separate: bursts reveal smoothly without replaying old text.
struct AIReplyText: View {
    let text: String
    var generating = false
    var animate = true
    var replayID = ""
    var markdown = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var reveal = ChatTextRevealBuffer()
    @State private var lastReplayID = ""

    private struct Input: Equatable {
        var text: String
        var replayID: String
        var generating: Bool
        var animate: Bool
        var reduceMotion: Bool
    }

    var body: some View {
        Group {
            if markdown {
                VStack(alignment: .leading, spacing: 2) {
                    if !reveal.visible.isEmpty || generating {
                        ChatMarkdownText(text: reveal.visible, streaming: (generating || reveal.pending) && scenePhase == .active)
                            .frame(maxWidth: .infinity, minHeight: generating ? 22 : nil, alignment: .leading)
                    }
                }
            } else {
                (Text(reveal.visible) + Text(generating || reveal.pending ? " ▍" : "").foregroundColor(AppTheme.pine))
                    .textSelection(.enabled)
                    .accessibilityLabel(text)
            }
        }
            .task(id: Input(text: text, replayID: replayID, generating: generating, animate: animate, reduceMotion: reduceMotion)) {
                if lastReplayID != replayID { lastReplayID = replayID; reveal.reset() }
                reveal.update(text, immediately: reduceMotion || (!animate && !generating))
                while reveal.pending && !Task.isCancelled {
                    reveal.advance()
                    do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
                }
            }
    }
}

#endif
