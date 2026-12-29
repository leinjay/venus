#if os(iOS)
import SwiftUI

private struct ChatBoundsKey: PreferenceKey {
    static var defaultValue: CGRect { .zero }
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// The end of the conversation can precede scene controls, e.g. the daily task list.
struct ChatTimelineEnd: View {
    var body: some View { Color.clear.frame(height: 1).id("chat-end") }
}

struct ChatTurnJump: Equatable {
    let target: UUID
    private let request = UUID()

    init(_ target: UUID) { self.target = target }
}

struct ChatTimeline<Rows: View>: View {
    let generating: Bool
    let hasMessages: Bool
    var inlineEnd = false
    var jump: ChatTurnJump?
    @ViewBuilder var rows: (ScrollViewProxy) -> Rows
    @Namespace private var viewport
    @State private var following = true
    @State private var contentHeight: CGFloat = 0
    @State private var canReturnToTop = false

    var body: some View {
        ScrollViewReader { proxy in
            GeometryReader { frame in
                ScrollView {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 1).id("chat-start")
                        rows(proxy)
                        if !inlineEnd { ChatTimelineEnd() }
                    }
                    .frame(maxWidth: .infinity)
                    .background {
                        GeometryReader { region in
                            Color.clear.preference(key: ChatBoundsKey.self, value: region.frame(in: .named(viewport)))
                        }
                    }
                }
                .coordinateSpace(name: viewport)
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { drag in
                    let delta = drag.translation
                    if delta.height > abs(delta.width), contentHeight > frame.size.height {
                        following = false
                    }
                })
                .onPreferenceChange(ChatBoundsKey.self) { next in
                    let awayFromTop = next.minY < -frame.size.height * 0.7
                    if canReturnToTop != awayFromTop { canReturnToTop = awayFromTop }
                    if !following && next.maxY <= frame.size.height + 12 { following = true }
                    guard abs(next.height - contentHeight) > 0.5 else { return }
                    let initial = contentHeight == 0
                    contentHeight = next.height
                    if following && hasMessages && (initial || generating) {
                        proxy.scrollTo("chat-end", anchor: .bottom)
                    }
                }
                .onChange(of: jump) { _, jump in
                    guard let jump else { return }
                    following = false
                    proxy.scrollTo(jump.target, anchor: .top)
                }
                .onChange(of: generating) { _, running in
                    if running {
                        following = true
                        ChatSpeech.shared.stop()
                    }
                    if following && hasMessages { proxy.scrollTo("chat-end", anchor: .bottom) }
                }
                .onAppear { if generating { ChatSpeech.shared.stop() } }
                .onChange(of: hasMessages) { _, populated in
                    following = true
                    if populated { proxy.scrollTo("chat-end", anchor: .bottom) }
                }
                .onChange(of: frame.size.height) { _, _ in
                    if following && hasMessages { proxy.scrollTo("chat-end", anchor: .bottom) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if hasMessages {
                        VStack(spacing: 8) {
                            if canReturnToTop && !generating {
                                ChatJumpButton(title: "回到对话开头", symbol: "arrow.up") {
                                    following = false
                                    proxy.scrollTo("chat-start", anchor: .top)
                                }
                            }
                            if !following {
                                ChatJumpButton(title: "回到最新对话", symbol: "arrow.down") {
                                    following = true
                                    proxy.scrollTo("chat-end", anchor: .bottom)
                                }
                            }
                        }
                        .padding(.trailing, 14).padding(.bottom, 10)
                    }
                }
            }
        }
    }
}

private struct ChatJumpButton: View {
    let title: String
    let symbol: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let action: () -> Void

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24), action)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 38, height: 38)
                .background(.regularMaterial, in: Circle())
                .overlay { Circle().strokeBorder(ChatColors.border) }
                .shadow(color: .black.opacity(0.07), radius: 3, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
#endif
