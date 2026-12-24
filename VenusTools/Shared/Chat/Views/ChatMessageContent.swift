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
    let conversation: ModelConversation
    @Binding var draftText: String
    var online: Binding<Bool>?
    var didImport: () -> Void = {}
    var onModelChanged: () -> Void = {}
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
            ConversationModelControl(purpose: purpose, conversation: conversation, onModelChanged: onModelChanged)
                .disabled(generating || optionsDisabled)
            header()
            HStack(alignment: .bottom, spacing: 4) {
                Menu {
                    actions()
                    ChatFileImportButton(choosing: $choosingFile).disabled(generating)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 23)).foregroundStyle(AppTheme.pine)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("对话选项")
                .disabled(optionsDisabled)
                if let online {
                    ChatWebSearchButton(enabled: online, purpose: purpose, conversation: conversation)
                        .disabled(generating || optionsDisabled)
                }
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

struct ChatWebSearchButton: View {
    @Binding var enabled: Bool
    let purpose: ModelPurpose
    let conversation: ModelConversation
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var showingSettings = false
    @State private var enableAfterSetup = false
    @State private var confirmingSharedGPT = false

    private var provider: ModelWebSearchProvider? {
        registry.webSearchProvider(for: registry.selected(purpose, conversation: conversation))
    }

    private func serviceName(for provider: ModelWebSearchProvider?) -> String? {
        switch provider {
        case .aliyun: return "阿里云百炼"
        case .tavily: return "Tavily"
        case .gpt: return "GPT"
        case nil: return nil
        }
    }

    private var searchHint: String {
        switch provider {
        case .aliyun: return "由当前百炼模型检索本轮问题"
        case .tavily: return "开启后将本轮检索文字发给 Tavily"
        case .gpt(_, shared: true): return "由 GPT 检索本轮问题，再由当前对话模型回答"
        case .gpt: return "开启后由当前 GPT 模型检索本轮问题"
        case nil: return "打开联网搜索设置"
        }
    }

    var body: some View {
        Button {
            if enabled { enabled = false }
            else if provider != nil { enableSearch() }
            else {
                enableAfterSetup = true
                showingSettings = true
            }
        } label: {
            Image(systemName: "globe")
                .font(.body.weight(.semibold))
                .foregroundStyle(enabled ? .white : AppTheme.pine)
                .frame(width: 34, height: 34)
                .background(enabled ? AppTheme.pine : AppTheme.sage, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("联网搜索")
        .accessibilityValue(enabled ? "已开启" : "已关闭")
        .accessibilityHint(searchHint)
        .contextMenu {
            Section(serviceName(for: provider).map { "检索服务 · \($0)" } ?? "检索服务待配置") {
                Button("联网搜索设置", systemImage: "gearshape") { showingSettings = true }
            }
        }
        .onChange(of: provider) { old, new in
            if new == nil || serviceName(for: old) != serviceName(for: new) ||
                (new?.usesSharedGPT == true && old?.usesSharedGPT != true) {
                enabled = false
            }
        }
        .sheet(isPresented: $showingSettings, onDismiss: {
            if enableAfterSetup { enableSearch() }
            enableAfterSetup = false
        }) { WebSearchSettingsSheet() }
        .alert("用 GPT 检索网页？", isPresented: $confirmingSharedGPT) {
            Button("开启联网") { enabled = provider?.usesSharedGPT == true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("联网时，本轮搜索问题会发给 GPT。当前对话模型会根据检索结果继续回答。")
        }
    }

    private func enableSearch() {
        guard let provider else { return }
        if provider.usesSharedGPT { confirmingSharedGPT = true }
        else { enabled = true }
    }
}

private struct WebSearchSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WebSearchSettingsView()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

struct ChatComposerField: View {
    let placeholder: String
    @Binding var text: String
    let focused: FocusState<Bool>.Binding
    var maximumLines = 5
    var voiceEnabled = true
    var usesSharedVoice = true

    var body: some View {
        if usesSharedVoice {
            ChatVoiceInput(text: $text, focused: focused, available: voiceEnabled) { field }
        } else {
            field
        }
    }

    private var field: some View {
        TextField(placeholder, text: $text, axis: .vertical)
            .lineLimit(1...maximumLines)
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

    func chatInputSurface(verticalPadding: CGFloat = 10) -> some View {
        padding(.horizontal, 12)
            .padding(.vertical, verticalPadding)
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
