import MarkdownEditorKit
import SwiftUI
import UIKit

struct RecordingMarkdownEditor: View {
    @Binding var source: String
    @StateObject private var editor = MarkdownEditorController()
    @State private var mode = Mode.live

    private enum Mode: String, CaseIterable {
        case live = "实时", source = "源码", preview = "预览"
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("编辑模式", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            Divider()
            if mode != .preview {
                toolbar
                Divider()
            }
            ZStack(alignment: .topLeading) {
                // Keep the native selection and undo history when switching modes.
                MarkdownTextInput(source: $source, live: mode == .live, controller: editor)
                    .opacity(mode == .preview ? 0 : 1)
                    .accessibilityHidden(mode == .preview)
                    .allowsHitTesting(mode != .preview)
                if mode == .preview {
                    ScrollView {
                        ChatMarkdownText(text: source, allowsLinks: false)
                            .padding(18)
                    }
                }
                if source.isEmpty {
                    Text("输入 Markdown 分析要求")
                        .foregroundStyle(.secondary)
                        .padding(18)
                        .allowsHitTesting(false)
                }
            }
        }
        .onChange(of: mode) { _, newMode in
            if newMode == .preview { editor.view?.resignFirstResponder() }
        }
    }

    private var toolbar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                toolbarButton("撤销", "arrow.uturn.backward") { editor.view?.undoManager?.undo() }
                    .disabled(!editor.canUndo)
                toolbarButton("重做", "arrow.uturn.forward") { editor.view?.undoManager?.redo() }
                    .disabled(!editor.canRedo)
                Divider().frame(height: 20)
                Menu {
                    ForEach(1...6, id: \.self) { level in
                        Button("\(level) 级标题") { editor.apply(.heading(level: level)) }
                    }
                } label: {
                    Image(systemName: "textformat.size").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("标题")
                button("粗体", "bold", .bold)
                button("斜体", "italic", .italic)
                button("删除线", "strikethrough", .strikethrough)
                Divider().frame(height: 20)
                button("无序列表", "list.bullet", .bulletList)
                button("有序列表", "list.number", .numberedList)
                button("待办列表", "checklist", .taskList)
                button("引用", "text.quote", .quote)
                Divider().frame(height: 20)
                button("链接", "link", .link)
                button("图片链接", "photo", .image)
                toolbarButton("表格", "tablecells", action: editor.insertTable)
                button("行内代码", "chevron.left.forwardslash.chevron.right", .inlineCode)
                button("代码块", "curlybraces.square", .codeBlock)
            }
            .padding(.horizontal, 6)
        }
        .scrollIndicators(.hidden)
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.system(size: 17, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(height: 46)
    }

    private func button(_ title: String, _ symbol: String, _ action: MarkdownAction) -> some View {
        toolbarButton(title, symbol) { editor.apply(action) }
    }

    private func toolbarButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }
}

private final class MarkdownEditorController: NSObject, ObservableObject, UITextViewDelegate {
    weak var view: MarkdownTextView?
    var source: Binding<String>?
    @Published var canUndo = false
    @Published var canRedo = false

    func apply(_ action: MarkdownAction) {
        guard let view else { return }
        view.becomeFirstResponder()
        view.unmarkText()
        let selection = view.selectedRange
        let original = view.text as NSString
        let result = MarkdownFormatter.apply(action, to: view.text, in: selection)
        let lines = original.lineRange(for: selection)
        let updated = result.text as NSString
        let range = NSRange(location: lines.location, length: lines.length + updated.length - original.length)
        let replacement = updated.substring(with: range)
        view.selectedRange = lines
        view.insertText(replacement)
        view.selectedRange = result.selection
        view.scrollRangeToVisible(result.selection)
    }

    func insertTable() {
        guard let view else { return }
        view.becomeFirstResponder()
        view.unmarkText()
        let selection = view.selectedRange
        let text = view.text as NSString
        let opening = (selection.location == 0 ? "" : "\n\n") + "| 项目 | 内容 |\n| --- | --- |\n| "
        let closing = " |  |" + (NSMaxRange(selection) == text.length ? "" : "\n\n")
        view.insertText(opening + text.substring(with: selection) + closing)
        view.selectedRange = NSRange(location: selection.location + opening.utf16.count, length: selection.length)
        view.scrollRangeToVisible(view.selectedRange)
    }

    func textViewDidChange(_ textView: UITextView) {
        source?.wrappedValue = textView.text
        view?.refresh()
        let undo = textView.undoManager?.canUndo == true
        let redo = textView.undoManager?.canRedo == true
        if canUndo != undo { canUndo = undo }
        if canRedo != redo { canRedo = redo }
    }

    func textViewDidChangeSelection(_ textView: UITextView) { view?.refresh() }
    func textViewDidBeginEditing(_ textView: UITextView) { view?.refresh() }
    func textViewDidEndEditing(_ textView: UITextView) { view?.refresh() }
}

private struct MarkdownTextInput: UIViewRepresentable {
    @Binding var source: String
    let live: Bool
    let controller: MarkdownEditorController

    func makeUIView(context: Context) -> MarkdownTextView {
        let view = MarkdownTextView()
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 16, left: 18, bottom: 36, right: 18)
        view.textContainer.lineFragmentPadding = 0
        view.keyboardDismissMode = .interactive
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.accessibilityLabel = "Markdown 分析要求"
        view.delegate = controller
        controller.view = view
        return view
    }

    func updateUIView(_ view: MarkdownTextView, context: Context) {
        controller.source = $source
        view.live = live
        if view.text != source {
            view.text = source
            view.undoManager?.removeAllActions()
        }
        view.refresh()
    }
}

private final class MarkdownTextView: UITextView {
    var live = true
    private var lastSource: String?
    private var lastLine: NSRange?
    private var lastMode = false
    private var highlighted: NSAttributedString?

    func refresh() {
        // Let the input method finish composing Chinese characters before changing attributes.
        guard markedTextRange == nil, let source = text else { return }
        let string = source as NSString
        let activeLine = isFirstResponder && NSMaxRange(selectedRange) <= string.length
            ? string.lineRange(for: selectedRange) : nil
        guard lastSource != source || lastLine != activeLine || lastMode != live else { return }
        if lastSource != source || lastMode != live { highlighted = nil }
        lastSource = source
        lastLine = activeLine
        lastMode = live

        let font = UIFont.preferredFont(forTextStyle: .body)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph
        ]
        var style = MarkdownSyntaxHighlighter.Style(
            bodyFont: font, monospacedFont: .monospacedSystemFont(ofSize: font.pointSize, weight: .regular),
            textColor: .label, syntaxColor: .secondaryLabel, hidesMarkers: live
        )
        if highlighted == nil { highlighted = MarkdownSyntaxHighlighter(style: style).highlight(source) }
        guard let highlighted else { return }
        let display = NSMutableAttributedString(attributedString: highlighted)
        if live, let activeLine, activeLine.length > 0 {
            style.hidesMarkers = false
            let active = MarkdownSyntaxHighlighter(style: style).highlight(string.substring(with: activeLine))
            display.replaceCharacters(in: activeLine, with: active)
        }
        // Update presentation only. The native selection, undo stack and saved source share the same offsets.
        let full = NSRange(location: 0, length: string.length)
        display.removeAttribute(.link, range: full)
        display.addAttribute(.paragraphStyle, value: paragraph, range: full)
        textStorage.beginEditing()
        display.enumerateAttributes(in: full) { attributes, range, _ in
            textStorage.setAttributes(attributes, range: range)
        }
        textStorage.endEditing()
        typingAttributes = attributes
    }
}
