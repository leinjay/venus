#if os(iOS)
import SwiftUI
import UIKit

struct ChatStreamHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ChatScrollMetrics: Equatable {
    var contentHeight: CGFloat = 0
    var viewportHeight: CGFloat = 0
}

struct ChatScrollMetricsKey: PreferenceKey {
    static var defaultValue = ChatScrollMetrics()
    static func reduce(value: inout ChatScrollMetrics, nextValue: () -> ChatScrollMetrics) {
        let next = nextValue()
        value.contentHeight = max(value.contentHeight, next.contentHeight)
        value.viewportHeight = max(value.viewportHeight, next.viewportHeight)
    }
}

struct ChatJumpToLatestButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let action: () -> Void

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24), action)
        } label: {
            Image(systemName: "arrow.down")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(AppTheme.ink)
                .frame(width: 44, height: 44)
                .background(AppTheme.surface, in: Circle())
                .overlay { Circle().strokeBorder(AppTheme.line, lineWidth: 1) }
                .shadow(color: .black.opacity(0.09), radius: 3, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("回到最新对话")
        .padding(.bottom, 10)
    }
}

private struct ChatMessageContent: View {
    let text: String
    var isUser = false
    var generating = false
    var animate = false
    var activity = ModelResponsePhase.waiting
    var completed = false
    var completionTitle = "回复已完成"
    @State private var copiedText: String?

    var body: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: 7) {
            if generating || completed {
                AIResponseActivity(phase: activity, complete: completed, completionTitle: completionTitle)
            }
            if isUser {
                ChatMarkdownText(text: text, compact: true)
            } else if !text.isEmpty || generating {
                AIReplyText(text: text, generating: generating, animate: animate, markdown: true)
            }
            if !text.isEmpty && !generating {
                Button {
                    UIPasteboard.general.string = ChatMarkdownDocument(text).plainText
                    copiedText = text
                } label: {
                    Label(copiedText == text ? "已复制" : "复制", systemImage: copiedText == text ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(AppTheme.ink.opacity(0.72))
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("复制消息纯文本")
                .frame(maxWidth: isUser ? nil : .infinity, alignment: .trailing)
            }
        }
        .frame(maxWidth: isUser ? nil : .infinity, alignment: .leading)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: ChatStreamHeightKey.self, value: generating ? geometry.size.height : 0)
            }
        }
    }
}

struct ChatMessageCard<Footer: View>: View {
    let text: String
    let isUser: Bool
    var generating = false
    var animate = false
    var activity = ModelResponsePhase.waiting
    var completed = false
    var completionTitle = "回复已完成"
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if isUser {
                Spacer(minLength: 44)
            } else {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.pine)
                    .frame(width: 28, height: 28)
                    .background(AppTheme.sage, in: Circle())
                    .padding(.top, 4)
                    .accessibilityHidden(true)
            }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 8) {
                if !text.isEmpty || generating || completed {
                    ChatMessageContent(text: text, isUser: isUser, generating: generating, animate: animate,
                                       activity: activity, completed: completed, completionTitle: completionTitle)
                }
                footer()
            }
            .frame(maxWidth: isUser ? nil : .infinity, alignment: .leading)
            .padding(12)
            .background(isUser ? AppTheme.sage : AppTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(AppTheme.line, lineWidth: 1).allowsHitTesting(false) }
            .overlay { AIResponseHalo(active: generating && !isUser) }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isUser ? "你" : "助手")
    }
}

struct ChatSendButton: View {
    let generating: Bool
    var compact = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            let fill = AppTheme.pine.opacity(isEnabled ? 1 : 0.4)
            if compact {
                icon
                    .frame(width: 34, height: 34)
                    .background(fill, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            } else {
                icon
                    .frame(width: 46, height: 46)
                    .background(fill, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(generating ? "停止回复" : "发送")
    }

    private var icon: some View {
        Image(systemName: generating ? "stop.fill" : "arrow.up")
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
    }
}

struct ChatIntroduction<Details: View>: View {
    let title: String
    @ViewBuilder var details: () -> Details

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 30)).foregroundStyle(AppTheme.pine)
                .accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            details()
        }
        .padding(.top, 24)
        .padding(.bottom, 12)
    }
}

struct ChatComposer<Header: View, Actions: View, Input: View>: View {
    let purpose: ModelPurpose
    @Binding var draftText: String
    var didImport: () -> Void = {}
    private var inputCount: Int { draftText.count }
    let generating: Bool
    let canSend: Bool
    var optionsDisabled = false
    var showsSend = true
    let onSend: () -> Void
    @ViewBuilder var header: () -> Header
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var input: () -> Input
    @State private var choosingFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header()
            HStack(alignment: .bottom, spacing: 4) {
                ConversationModelControl(purpose: purpose, compact: true, modelEnabled: !generating) {
                    actions()
                    ChatFileImportButton(choosing: $choosingFile).disabled(generating)
                }
                .disabled(optionsDisabled)
                input()
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsSend {
                    ChatSendButton(generating: generating, compact: true, action: onSend)
                        .disabled(!canSend)
                }
            }
            .padding(2)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 22))
            .overlay {
                RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(AppTheme.line, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            if inputCount >= 1800 {
                Text("\(inputCount) / 2,000 字")
                    .font(.caption2)
                    .foregroundStyle(inputCount > 2000 ? AppTheme.terracotta : AppTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 8)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .background(AppTheme.canvas)
        .chatFileImporter(isPresented: $choosingFile, input: $draftText, limit: 2000, didImport: didImport)
    }
}

struct ChatComposerField: View {
    let placeholder: String
    @Binding var text: String
    let focused: FocusState<Bool>.Binding

    var body: some View {
        TextField(placeholder, text: $text, axis: .vertical)
            .lineLimit(1...5)
            .focused(focused)
            .padding(.vertical, 9)
            .frame(minHeight: 44)
    }
}

extension View {
    func chatComposerSurface() -> some View {
        padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .background(AppTheme.surface)
            .overlay(alignment: .top) { Rectangle().fill(AppTheme.line).frame(height: 1) }
    }

    func chatInputSurface() -> some View {
        padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 46)
            .background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder func chatDrawerPresentation(selection: Binding<PresentationDetent>? = nil) -> some View {
        let drawer = presentationDragIndicator(.visible).presentationCornerRadius(28)
        if let selection {
            drawer.presentationDetents([.medium, .large], selection: selection)
        } else {
            drawer.presentationDetents([.medium, .large])
        }
    }
}
#endif
