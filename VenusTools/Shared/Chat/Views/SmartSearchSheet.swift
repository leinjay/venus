import SwiftUI

struct SmartSearchBar: View {
    let placeholder: String
    @Binding var text: String
    let focused: FocusState<Bool>.Binding
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(AppTheme.secondary).accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .submitLabel(.search)
                .focused(focused)
                .onSubmit { focused.wrappedValue = false }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(AppTheme.secondary)
                        .frame(minWidth: 32, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
            Button {
                focused.wrappedValue = false
                onOpen()
            } label: {
                Image(systemName: "sparkles")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppTheme.pine)
                    .frame(width: 44, height: 44)
                    .background(AppTheme.sage, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("智能查找")
            .accessibilityHint("打开查找对话")
        }
        .padding(.leading, 12).padding(.trailing, 3).padding(.vertical, 3)
        .background(AppTheme.line.opacity(0.65), in: Capsule())
    }
}

struct SmartSearchSheet: View {
    let scope: SmartSearchScope
    @ObservedObject var conversation: SmartSearchConversation
    let match: (SmartSearchFilters, Date) throws -> [SmartSearchMatch]
    let onOpen: (UUID) -> Void
    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var drawerHeight: PresentationDetent = .large
    @State private var followReply = true
    @State private var webSearchEnabled = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            if conversation.messages.isEmpty { introduction }
                            ForEach(conversation.messages) { message in
                                ChatMessageCard(text: message.state == .receiving && message.searchedWeb ? (conversation.agent?.preview ?? "") : message.text,
                                                isUser: message.isUser, state: message.state,
                                                trace: message.state == .receiving ? conversation.agent?.trace : message.trace) {
                                    if let error = message.error {
                                        Text(error).font(.footnote).foregroundStyle(AppTheme.terracotta).textSelection(.enabled)
                                    }
                                    if let results = message.results, !results.isEmpty {
                                        SmartSearchResultList(results: results, onOpen: onOpen)
                                    }
                                }
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: message.state)
                                .id(message.id)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 12)
                        .padding(.bottom, 6)
                        Color.clear.frame(height: 1).id("smart-search-bottom")
                    }
                    .padding(.horizontal, 16)
                }
                .chatTranscript(draft: $conversation.input, focused: $focused, busy: conversation.generating)
                .simultaneousGesture(DragGesture().onChanged { _ in followReply = false })
                .onPreferenceChange(ChatStreamHeightKey.self) { _ in
                    if followReply && conversation.generating { proxy.scrollTo("smart-search-bottom", anchor: .bottom) }
                }
                .onChange(of: conversation.messages.last?.id) { _, _ in
                    if followReply { proxy.scrollTo("smart-search-bottom", anchor: .bottom) }
                }
                .onChange(of: conversation.messages.last?.state) { _, state in
                    if followReply, state != .receiving, let id = conversation.messages.last?.id { proxy.scrollTo(id, anchor: .top) }
                }
                .overlay(alignment: .bottom) {
                    if !followReply && !conversation.messages.isEmpty {
                        ChatJumpToLatestButton {
                            followReply = true
                            if let id = conversation.messages.last?.id { proxy.scrollTo(id, anchor: .top) }
                        }
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { composer.conversationControls(conversation.agent) }
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle(scope.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !conversation.messages.isEmpty {
                    ToolbarItem(placement: .topBarLeading) { Button("新对话") { conversation.reset(); followReply = true } }
                }
                ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } }
            }
        }
        .chatDrawerPresentation(selection: $drawerHeight)
        .onDisappear { conversation.stop() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { conversation.stop() } }
    }

    private var introduction: some View {
        ChatIntroduction(title: "想找什么\(scope.itemName)？") {
            Button(action: fillExample) {
                Label(scope.example, systemImage: "arrow.up.left")
                    .font(.subheadline).foregroundStyle(AppTheme.pine)
            }
            .buttonStyle(.plain)
        }
    }

    private var composer: some View {
        let hasText = !conversation.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return ChatComposer(purpose: .search, conversation: conversation.modelConversation, draftText: $conversation.input,
                            online: $webSearchEnabled, generating: conversation.generating,
                            canSend: conversation.generating || (hasText && conversation.input.count <= ChatInput.limit),
                            onSend: sendOrStop) {
            EmptyView()
        } actions: {
            if !hasText { Button("填入查找示例", systemImage: "text.badge.plus", action: fillExample) }
        } input: {
            ChatComposerField(placeholder: webSearchEnabled ? "搜索网页…" : "输入查找条件…", text: $conversation.input, focused: $focused,
                              voiceEnabled: !conversation.generating)
        }
    }

    private func fillExample() {
        conversation.input = scope.example
        focused = true
    }

    private func sendOrStop() {
        if conversation.generating { conversation.stop() }
        else {
            focused = false
            followReply = true
            conversation.send(scope: scope, calendar: calendar, online: webSearchEnabled, match: match)
        }
    }
}

private struct SmartSearchResultList: View {
    let results: [SmartSearchMatch]
    let onOpen: (UUID) -> Void
    @State private var visibleCount = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(results.prefix(visibleCount)) { result in
                Button { onOpen(result.id) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: result.symbol)
                            .font(.subheadline).foregroundStyle(AppTheme.pine)
                            .frame(width: 22).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(result.title).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
                            Text(result.detail).font(.caption).foregroundStyle(AppTheme.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.secondary).accessibilityHidden(true)
                    }
                    .padding(10)
                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
            }
            if visibleCount < results.count {
                Button("查看更多（还有 \(results.count - visibleCount) 条）") { visibleCount += 10 }
                    .font(.caption.weight(.medium)).padding(.vertical, 6)
            }
        }
    }
}
