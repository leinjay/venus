import QuickLook
import SwiftUI
import CryptoKit

struct RecordingDocumentsView: View {
    @ObservedObject var store: RecordingStore
    let item: VoiceRecording
    let isVisible: Bool
    @Binding var meetingExtraction: MeetingExtraction?
    let onOpenSource: (RecordingDocumentPart) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected: Set<RecordingDocumentPart> = []
    @State private var format = RecordingDocumentFormat.pdf
    @State private var previousTranscriptParts: Set<RecordingDocumentPart> = []
    @State private var documents: [RecordingGeneratedDocument] = []
    @State private var previewURL: URL?
    @State private var latestDocumentID: UUID?
    @State private var isGenerating = false
    @State private var error: String?
    @State private var showsDialogue = false
    @State private var dialogueSelection: RecordingDocumentSelection?
    @State private var dialogue = RecordingGenerationDialogue<RecordingDocumentDraft>()

    private let rowInsets = EdgeInsets(top: 6, leading: 18, bottom: 6, trailing: 18)
    private var recordingID: UUID { item.id }

    private var source: RecordingDocumentSource? {
        guard let recording = store.recording(recordingID) else { return nil }
        let analysis = store.analysisHistory.first { $0.recordingID == recordingID }
        return RecordingDocumentSource(recording: recording, analysis: analysis, meeting: meetingExtraction)
    }

    private var exportSelection: RecordingDocumentSelection? {
        source.flatMap { RecordingDocumentSelection(source: $0, parts: selected) }
    }

    var body: some View {
        let source = isVisible ? self.source : nil
        let cachedParts = source?.cachedParts ?? []
        let selectedCount = selected.intersection(cachedParts).count
        ScrollViewReader { scroll in
            List {
                header(for: item)
                    .listRowInsets(rowInsets)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                contentPicker(cachedParts: cachedParts)
                    .listRowInsets(rowInsets)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                exportControls(selectedCount: selectedCount)
                    .listRowInsets(rowInsets)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                history
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onChange(of: latestDocumentID) { _, id in
                guard let id, isVisible else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    scroll.scrollTo(id, anchor: .center)
                }
            }
        }
        .quickLookPreview($previewURL)
        .sheet(isPresented: $showsDialogue) {
            if let dialogueSelection { generationDrawer(for: dialogueSelection) }
        }
        .onChange(of: isVisible, initial: true) { _, visible in
            if visible { loadHistory() }
        }
        .onChange(of: source, initial: true) { _, source in
            guard let source else { return }
            let parts = source.cachedParts
            previousTranscriptParts = source.previousTranscriptParts(in: parts)
            selected.formIntersection(parts)
        }
        .alert("文件操作失败", isPresented: Binding(get: { isVisible && error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func header(for recording: VoiceRecording) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(recording.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(3)
                    .accessibilityAddTraits(.isHeader)
                Text("\(recording.createdAt.formatted(date: .abbreviated, time: .omitted))  ·  \(playerTimeText(recording.duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.86))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "doc.on.doc")
                .font(.title3.weight(.medium))
                .frame(width: 46, height: 46)
                .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 13))
                .accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .padding(15)
        .background {
            RoundedRectangle(cornerRadius: 23)
                .fill(LinearGradient(colors: [AppTheme.pineDark, AppTheme.pine], startPoint: .leading, endPoint: .bottomTrailing))
        }
    }

    private func contentPicker(cachedParts: Set<RecordingDocumentPart>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("选择内容")
                .font(.headline)
                .foregroundStyle(AppTheme.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 7)
            ForEach(RecordingDocumentPart.allCases, id: \.self) { part in
                if part != .transcript { Divider().overlay(AppTheme.line).padding(.leading, 50) }
                sourceRow(part, cached: cachedParts.contains(part))
            }
        }
        .surfaceCard(padding: 15)
    }

    private func sourceRow(_ part: RecordingDocumentPart, cached: Bool) -> some View {
        let checked = cached && selected.contains(part)
        let description = previousTranscriptParts.contains(part) ? "来自上一次转写" : part.summary
        return Button {
            guard cached else { onOpenSource(part); return }
            if selected.contains(part) { selected.remove(part) } else { selected.insert(part) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: part.icon)
                    .font(.body.weight(.medium))
                    .foregroundStyle(AppTheme.pine)
                    .frame(width: 38, height: 38)
                    .background(cached ? AppTheme.sage : AppTheme.canvas, in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(part.title).font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                    Text(cached ? "已缓存 · \(description)" : part.openTitle)
                        .font(.caption).foregroundStyle(cached ? AppTheme.secondary : AppTheme.pine)
                }
                Spacer(minLength: 4)
                Image(systemName: cached ? (checked ? "checkmark.circle.fill" : "circle") : "chevron.forward")
                    .font(cached ? .title3 : .subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.pine)
                    .frame(width: 25)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityHint(cached ? (checked ? "取消勾选" : "加入文档") : "前往\(part.title)页签")
    }

    private var history: some View {
        Section {
            if documents.isEmpty {
                Label("生成的文件会保存在这里", systemImage: "tray")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .surfaceCard(padding: 10)
                    .listRowInsets(rowInsets)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(documents) { document in
                    documentRow(document)
                        .id(document.id)
                        .listRowInsets(rowInsets)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { delete(document) } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }
            }
        } header: {
            HStack {
                Text("生成历史").font(.headline).foregroundStyle(AppTheme.ink)
                Spacer()
                if !documents.isEmpty {
                    Text("\(documents.count) 份").font(.caption.monospacedDigit()).foregroundStyle(AppTheme.secondary)
                }
            }
            .textCase(nil)
            .padding(.top, 7)
        }
    }

    private func documentRow(_ document: RecordingGeneratedDocument) -> some View {
        let url = RecordingDocumentLibrary.url(for: document, recordingID: recordingID)
        return HStack(spacing: 6) {
            Button { previewURL = url } label: {
                HStack(spacing: 11) {
                    Image(systemName: "doc.text")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.pine)
                        .frame(width: 38, height: 44)
                        .background(AppTheme.sage, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(document.title).font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                            .lineLimit(2)
                        Text(document.parts.map(\.title).joined(separator: " · "))
                            .font(.caption.weight(.medium)).foregroundStyle(AppTheme.pine)
                        Text("\(document.format.title) · \(document.createdAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(AppTheme.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("预览 \(document.format.title)")
            ShareLink(item: url, preview: SharePreview(document.fileName)) {
                Image(systemName: "square.and.arrow.up")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppTheme.pine)
                    .frame(width: 44, height: 44)
                    .background(AppTheme.canvas, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("共享 \(document.format.title)")
        }
        .surfaceCard(padding: 12)
    }

    private func exportControls(selectedCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    exportStatus(selectedCount: selectedCount)
                    Spacer(minLength: 0)
                    formatPicker.frame(width: 148)
                }
                VStack(alignment: .leading, spacing: 8) {
                    exportStatus(selectedCount: selectedCount)
                    formatPicker
                }
            }
            RecordingGenerationActions {
                generateButton(selectedCount: selectedCount)
                Button(action: openDialogue) {
                    Label("AI 对话", systemImage: "bubble.left.and.bubble.right")
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.bordered)
                .disabled(selectedCount == 0 || isGenerating)
                .accessibilityHint("打开文档生成对话")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(padding: 15)
    }

    private func exportStatus(selectedCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("文件格式")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.ink)
                .accessibilityHidden(true)
            Text(selectedCount == 0 ? "先勾选一项可用内容" : "已选择 \(selectedCount) 项内容")
                .font(.caption.monospacedDigit())
                .foregroundStyle(AppTheme.secondary)
        }
    }

    private var formatPicker: some View {
        Picker("文件格式", selection: $format) {
            ForEach(RecordingDocumentFormat.allCases, id: \.self) { format in
                Text(format.title).tag(format)
            }
        }
        .pickerStyle(.segmented)
        .disabled(isGenerating)
    }

    private func generateButton(selectedCount: Int) -> some View {
        Button { Task { await generate() } } label: {
            HStack(spacing: 8) {
                if isGenerating {
                    ProgressView().tint(.white)
                    Text("正在生成…")
                } else {
                    Label("生成 \(format.title)", systemImage: "square.and.arrow.down")
                }
            }
            .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.borderedProminent)
        .disabled(selectedCount == 0 || isGenerating)
    }

    private func loadHistory() {
        do { documents = try RecordingDocumentLibrary.list(for: recordingID) }
        catch { self.error = error.localizedDescription }
    }

    private func generate() async {
        guard !isGenerating, let selection = exportSelection else { return }
        do { try await export(selection) }
        catch { self.error = error.localizedDescription }
    }

    private func openDialogue() {
        guard !isGenerating, let selection = exportSelection else { return }
        if selection != dialogueSelection {
            dialogue = .init()
            dialogueSelection = selection
        }
        showsDialogue = true
    }

    private func generationDrawer(for selection: RecordingDocumentSelection) -> some View {
        let content = selection.sections.map(\.part.title).joined(separator: "、")
        return RecordingGenerationDrawer(title: "文档对话",
                                         sourceDescription: "AI 会读取已勾选的\(content)。确认草稿后可导出 \(format.title)。",
                                         example: "写一份可以发给参会人的简明纪要，单列决定和后续行动。",
                                         applyTitle: "导出此版本 · \(format.title)",
                                         modelConversation: .recordingDocument(recordingID),
                                         selectionKey: recordingID.uuidString + "-" + SHA256.hash(data: Data((content + selection.modelMaterials).utf8)).map { String(format: "%02x", $0) }.joined(),
                                         dialogue: $dialogue,
                                         planningMaterial: {
                                             try validate(selection)
                                             return "\(selection.title)\n\(selection.modelMaterials)"
                                         },
                                         generate: { guidance, run in
                                             try validate(selection)
                                             let reply = try await RecordingDocumentDraft.generate(for: selection, guidance: guidance,
                                                                                                    run: run)
                                             try validate(selection)
                                             return reply
                                         }, onApply: { draft in
                                             try validate(selection)
                                             try await export(selection, draft: draft)
                                         }) { draft in
            VStack(alignment: .leading, spacing: 8) {
                Text(draft.title).font(.headline).foregroundStyle(AppTheme.ink)
                ChatMarkdownText(text: draft.markdown)
                if draft.includeMindMap {
                    Label("导出时附上思维导图", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.caption).foregroundStyle(AppTheme.secondary)
                }
            }
        }
    }

    private func validate(_ selection: RecordingDocumentSelection) throws {
        guard selection == exportSelection else {
            throw ModelFailure("所选资料已更新，请重新打开文档对话。")
        }
    }

    private func export(_ selection: RecordingDocumentSelection, draft: RecordingDocumentDraft? = nil) async throws {
        guard !isGenerating else { throw ModelFailure("正在生成另一份文件。") }
        isGenerating = true
        let document = RecordingGeneratedDocument(title: draft?.title ?? selection.title,
                                                  parts: selection.sections.map(\.part), format: format)
        let staging = AppCacheMaintenance.recordingExportDirectory(for: document.id)
        defer {
            isGenerating = false
            try? FileManager.default.removeItem(at: staging)
        }
        let writer = Task.detached(priority: .userInitiated) {
            try RecordingDocumentLibrary.prepare(document, recordedAt: selection.recordedAt, duration: selection.duration,
                                                 sections: selection.sections, draft: draft, staging: staging)
        }
        try await withTaskCancellationHandler { try await writer.value } onCancel: { writer.cancel() }
        try Task.checkCancellation()
        guard store.recording(recordingID) != nil else { throw ModelFailure("录音已删除。") }
        try RecordingDocumentLibrary.savePrepared(document, staging: staging, recordingID: recordingID)
        documents.insert(document, at: 0)
        latestDocumentID = document.id
    }

    private func delete(_ document: RecordingGeneratedDocument) {
        do {
            try RecordingDocumentLibrary.delete(document, recordingID: recordingID)
            documents.removeAll { $0.id == document.id }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private extension RecordingDocumentPart {
    var icon: String {
        switch self {
        case .transcript: return "text.alignleft"
        case .analysis: return "text.bubble"
        case .meeting: return "checklist"
        }
    }

    var summary: String {
        switch self {
        case .transcript: return "全文、时间戳和说话人"
        case .analysis: return "已保存的分析对话"
        case .meeting: return "会议要点和建议任务"
        }
    }

    var openTitle: String {
        switch self {
        case .transcript: return "前往转写"
        case .analysis: return "前往生成分析"
        case .meeting: return "前往生成会议成果"
        }
    }
}
