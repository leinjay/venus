import SwiftUI

#if os(iOS)
/// Packet arrivals and display cadence are separate: bursts reveal smoothly without replaying old text.
struct AIReplyText: View {
    let text: String
    var generating = false
    var animate = true
    var replayID = ""
    var markdown = true
    var allowsLinks = true
    var quote: ((String) -> Void)?
    var citations: [ChatMarkdownDocument.Source] = []
    var renderBlocks = false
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
                    if renderBlocks && !generating && !reveal.pending {
                        ChatAnswerBlocks(text: reveal.visible, quote: quote, citations: citations)
                    } else if !reveal.visible.isEmpty || generating {
                        ChatMarkdownText(text: reveal.visible, streaming: (generating || reveal.pending) && scenePhase == .active,
                                         allowsLinks: allowsLinks, quote: quote, citations: citations)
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

private struct ChatAnswerBlocks: View {
    let text: String
    let quote: ((String) -> Void)?
    let citations: [ChatMarkdownDocument.Source]
    @State private var width: CGFloat = 0

    var body: some View {
        let blocks = ChatMarkdownDocument(text).blocks
        VStack(alignment: .leading, spacing: 16) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .prose(let formatted):
                    ChatMarkdownText(text: "", allowsLinks: false, quote: quote, citations: citations, formatted: formatted)
                case .code(let language, let code):
                    ChatBlockCard(title: language ?? "代码", content: code) {
                        ScrollView(.horizontal) {
                            Text(verbatim: code)
                                .font(.system(.subheadline, design: .monospaced))
                                .textSelection(.enabled)
                                .lineSpacing(4).padding(12)
                        }
                    }
                case .table(let rows):
                    ChatBlockCard(title: "表格", content: rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")) {
                        ScrollView(.horizontal) {
                            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                                ForEach(rows.indices, id: \.self) { row in
                                    GridRow {
                                        ForEach(rows[row].indices, id: \.self) { column in
                                            Text(verbatim: rows[row][column])
                                                .font(.subheadline.weight(row == 0 ? .semibold : .regular))
                                                .frame(minWidth: min(235, max(82, width / CGFloat(rows[row].count) - 20)),
                                                       maxWidth: 235, alignment: .leading)
                                                .padding(10)
                                                .frame(maxHeight: .infinity, alignment: .topLeading)
                                                .background(row == 0 ? ChatColors.bubble : .clear)
                                                .overlay { Rectangle().strokeBorder(ChatColors.border, lineWidth: 0.5) }
                                        }
                                    }
                                }
                            }
                            .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

private struct ChatBlockCard<Content: View>: View {
    let title: String
    let content: String
    @ViewBuilder let bodyContent: () -> Content
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(title).lineLimit(1).font(.caption.weight(.medium))
                Spacer()
                ChatIconButton(title: "复制" + title, symbol: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = content
                    copied = true
                }
                ShareLink(item: content) {
                    Image(systemName: "square.and.arrow.up").frame(width: 40, height: 40)
                }
                .accessibilityLabel("分享" + title)
            }
            .padding(.leading, 12).foregroundStyle(.secondary)
            .background(Color.primary.opacity(0.045))
            bodyContent()
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(ChatColors.border) }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }
}

#endif
