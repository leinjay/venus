#if os(iOS)
import SwiftUI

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
            Image(systemName: "sparkles")
                .font(.system(size: 30)).foregroundStyle(AppTheme.pine)
                .accessibilityHidden(true)
            Text(title).font(.title2.bold()).foregroundStyle(AppTheme.ink).accessibilityAddTraits(.isHeader)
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
                ConversationModelControl(purpose: purpose, conversation: conversation, onModelChanged: onModelChanged)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(generating || optionsDisabled)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .fixedSize(horizontal: false, vertical: true)
            Menu {
                actions()
                ChatFileImportButton(choosing: $choosingFile).disabled(generating)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .medium)).foregroundStyle(AppTheme.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("对话选项")
            .disabled(optionsDisabled)
            if showsSend {
                ChatSendButton(generating: generating, compact: true, action: onSend)
                    .disabled(!canSend || (!generating && (inputCount > ChatInput.limit || needsQuestion)))
            }
        }
        .chatFileImporter(isPresented: $choosingFile, input: $draftText, limit: ChatInput.limit, didImport: didImport)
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
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .padding(.vertical, 6)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(AppTheme.secondary.opacity(0.26))
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

struct ChatComposerField: View {
    let placeholder: String
    @Binding var text: String
    let focused: FocusState<Bool>.Binding
    var maximumLines = 6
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
        TextField(placeholder, text: Binding(get: { ChatInput(text).question }, set: { value in
            var draft = ChatInput(text)
            draft.question = value
            text = draft.text
        }), axis: .vertical)
            .lineLimit(1...maximumLines)
            .foregroundStyle(AppTheme.ink)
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
