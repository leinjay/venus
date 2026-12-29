#if os(iOS)
import SwiftUI

enum ChatColors {
    static let canvas = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.09, alpha: 1) : UIColor(white: 0.965, alpha: 1)
    })
    static let bubble = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.19, alpha: 1) : UIColor(red: 0.906, green: 0.918, blue: 0.937, alpha: 1)
    })
    static let activity = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.15, green: 0.16, blue: 0.22, alpha: 1) : UIColor(red: 0.925, green: 0.935, blue: 0.979, alpha: 1)
    })
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.67, green: 0.73, blue: 1, alpha: 1) : UIColor(red: 0.29, green: 0.38, blue: 0.85, alpha: 1)
    })
    static let border = Color.primary.opacity(0.14)
}

struct ChatIconButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

struct ClearChatButton: View {
    let action: () -> Void
    @State private var confirming = false

    var body: some View {
        Button("清空对话", systemImage: "trash") { confirming = true }
            .confirmationDialog("清空当前对话？", isPresented: $confirming, titleVisibility: .visible) {
                Button("清空对话", role: .destructive, action: action)
            } message: {
                Text("将清空当前问答和输入草稿。")
            }
    }
}

struct ChatSendButton: View {
    let generating: Bool
    var compact = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: generating ? "stop.fill" : "arrow.up")
                .font(.system(size: generating ? 14 : 18, weight: .semibold))
                .foregroundStyle(isEnabled ? Color.white : Color.secondary)
                .frame(width: compact ? 32 : 40, height: compact ? 32 : 40)
                .background(isEnabled ? ChatColors.accent : Color.primary.opacity(0.10), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(generating ? "停止回复" : "发送")
    }
}

struct ChatIntroduction<Details: View>: View {
    let title: String
    @ViewBuilder var details: () -> Details

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 28, weight: .medium)).foregroundStyle(ChatColors.accent)
                .accessibilityHidden(true)
            Text(title).font(.title2.weight(.semibold)).foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
            details()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 22)
        .padding(.bottom, 12)
    }
}

struct ChatComposer<Header: View, Actions: View, Input: View>: View {
    let purpose: ModelPurpose
    let conversation: ModelConversation
    @Binding var draftText: String
    var didImport: () -> Void = {}
    var onModelChanged: () -> Void = {}
    private var inputCount: Int { draftText.count }
    let generating: Bool
    let canSend: Bool
    var optionsDisabled = false
    var showsSend = true
    let scope: AssistantScope
    @Binding var disabledTools: Set<AssistantAction>
    var toolSettings: Binding<AssistantToolSettings>?
    let onSend: () -> Void
    @ViewBuilder var header: () -> Header
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var input: () -> Input
    @State private var choosingFile = false
    @State private var showingTools = false

    var body: some View {
        let draft = ChatInput(draftText)
        let needsQuestion = draft.quote != nil && draft.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ChatComposerPanel {
            header()
            if let quote = draft.quote {
                ChatQuotePreview(text: quote) { draftText = draft.question }
                    .frame(maxHeight: 96)
            }
            input()
                .frame(maxWidth: .infinity, alignment: .leading)
            if inputCount >= ChatInput.limit - 200 {
                Text("\(inputCount) / 8,000 字")
                    .font(.caption2)
                    .foregroundStyle(inputCount > ChatInput.limit ? AppTheme.terracotta : AppTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        } controls: {
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ConversationModelControl(purpose: purpose, conversation: conversation,
                                             onModelChanged: onModelChanged, compact: true)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(generating || optionsDisabled)
                    if !scope.tools.isEmpty {
                        ChatIconButton(title: "对话工具", symbol: "wrench.and.screwdriver") { showingTools = true }
                            .foregroundStyle(disabledTools.isEmpty && toolSettings?.wrappedValue.folder == nil &&
                                             toolSettings?.wrappedValue.servers.isEmpty != false ? Color.secondary : ChatColors.accent)
                            .accessibilityValue("已关闭 \(disabledTools.count) 项")
                            .disabled(generating || optionsDisabled)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Menu {
                actions()
                ChatFileImportButton(choosing: $choosingFile)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 40, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("添加附件和对话选项")
            .disabled(optionsDisabled || generating)
            if showsSend {
                ChatSendButton(generating: generating, compact: true, action: onSend)
                    .disabled(!canSend || (!generating && (inputCount > ChatInput.limit || needsQuestion)))
            }
        }
        .sheet(isPresented: $showingTools) {
            if let toolSettings { AssistantToolList(settings: toolSettings) }
            else { ChatToolList(scope: scope, disabledTools: $disabledTools) }
        }
        .chatFileImporter(isPresented: $choosingFile, input: $draftText, limit: ChatInput.limit, didImport: didImport)
    }
}

private struct ChatToolList: View {
    let scope: AssistantScope
    @Binding var disabledTools: Set<AssistantAction>
    @Environment(\.dismiss) private var dismiss

    private var selectable: [AssistantAction] { scope.tools.filter { $0 != .memory && $0 != .web } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(selectable, id: \.self) { action in
                        Toggle(isOn: enabled(action)) {
                            Label(action.title, systemImage: action.symbol)
                        }
                    }
                } footer: {
                    Text(scope == .assistant ? "本次对话中，助手会直接执行你明确要求的操作。" : "本次对话中，助手会在调用额外工具前逐次征求你的确认。")
                }
                if scope == .assistant {
                    Section("按需使用") {
                        Label(AssistantAction.memory.title, systemImage: AssistantAction.memory.symbol)
                        Label(AssistantAction.web.title, systemImage: AssistantAction.web.symbol)
                    }
                }
            }
            .tint(ChatColors.accent)
            .navigationTitle("对话工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("全部启用") { disabledTools.removeAll() }.disabled(disabledTools.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func enabled(_ action: AssistantAction) -> Binding<Bool> {
        Binding(get: { !disabledTools.contains(action) }, set: { enabled in
            if enabled { disabledTools.remove(action) }
            else { disabledTools.insert(action) }
        })
    }
}

struct ChatComposerPanel<Input: View, Controls: View>: View {
    @ViewBuilder var input: () -> Input
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            input()
            HStack(spacing: 2) { controls() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 13)
        .padding(.trailing, 5)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(ChatColors.border)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
    }
}

struct ChatComposerField: View {
    let placeholder: String
    @Binding var text: String
    let focused: FocusState<Bool>.Binding
    var maximumLines = 6
    var voiceEnabled = true
    var usesSharedVoice = true
    @ScaledMetric(relativeTo: .body) private var fontSize = 16.0
    @State private var expanded = false

    var body: some View {
        if usesSharedVoice {
            ChatVoiceInput(text: $text, focused: focused, available: voiceEnabled) { field }
        } else {
            field
        }
    }

    private var question: Binding<String> {
        Binding(get: { ChatInput(text).question }, set: { value in
            var draft = ChatInput(text)
            draft.question = value
            text = draft.text
        })
    }

    private var field: some View {
        HStack(alignment: .top, spacing: 0) {
            TextField(placeholder, text: question, axis: .vertical)
                .lineLimit(1...maximumLines)
                .font(.system(size: fontSize))
                .foregroundStyle(.primary)
                .focused(focused)
                .padding(.vertical, 8)
                .frame(minHeight: 42)
            if question.wrappedValue.count > 100 || question.wrappedValue.filter(\.isNewline).count >= 3 {
                ChatIconButton(title: "展开输入框", symbol: "arrow.up.left.and.arrow.down.right") {
                    focused.wrappedValue = false
                    expanded = true
                }
                .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $expanded) {
            NavigationStack {
                TextEditor(text: question)
                    .padding(12)
                    .navigationTitle("编辑消息")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Text("\(text.count) / 8,000").font(.caption).foregroundStyle(.secondary)
                        }
                        ToolbarItem(placement: .confirmationAction) { Button("完成") { expanded = false } }
                    }
            }
        }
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
