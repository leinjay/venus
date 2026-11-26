import SwiftUI

struct RecordingAnalysisHistoryView: View {
    @ObservedObject var store: RecordingStore
    var recordingID: UUID? = nil
    private var archives: [RecordingAnalysisArchive] {
        store.analysisHistory.filter { recordingID == nil || $0.recordingID == recordingID }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                BrandHeader(eyebrow: "VOICE LIBRARY", title: "分析历史", subtitle: "保存的转写与分析都在这里。")
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                if archives.isEmpty {
                    ContentUnavailableView("还没有分析历史", systemImage: "text.bubble", description: Text("在录音详情里完成分析并保存后，会出现在这里。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(archives) { archive in
                            NavigationLink {
                                RecordingAnalysisArchiveDetail(archive: archive)
                            } label: {
                                analysisHistoryRow(archive)
                            }
                            .listRowBackground(AppTheme.surface)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) { store.deleteAnalysisArchive(archive.id) } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 8)
                }
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle("分析历史")
            .navigationBarTitleDisplayMode(.inline)
        }
        .alert("录音提示", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("好", role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    private func analysisHistoryRow(_ archive: RecordingAnalysisArchive) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "text.bubble.fill").foregroundStyle(AppTheme.pine)
                Text(archive.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(AppTheme.ink).lineLimit(1)
                Spacer(minLength: 0)
                Text(archive.savedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2).foregroundStyle(AppTheme.secondary)
            }
            Text(archive.analysisPreview).font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(2)
            Text("转写 \(archive.transcript.count) 字 · \(RecordingView.timeText(Int(archive.duration)))")
                .font(.caption2).foregroundStyle(AppTheme.secondary)
        }
        .padding(.vertical, 7)
    }
}

private struct RecordingAnalysisArchiveDetail: View {
    let archive: RecordingAnalysisArchive

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    AccentLabel(title: "分析历史")
                    Text(archive.title)
                        .font(.system(size: 25, weight: .semibold, design: .serif)).foregroundStyle(AppTheme.ink)
                    Text("\(archive.recordingCreatedAt.formatted(date: .complete, time: .shortened)) · \(RecordingView.timeText(Int(archive.duration))) · 保存于 \(archive.savedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(AppTheme.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("转写内容").font(.system(size: 19, weight: .semibold, design: .serif)).foregroundStyle(AppTheme.ink)
                    Text(archive.transcript)
                        .font(.system(size: 15)).foregroundStyle(AppTheme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        .padding(14)
                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(AppTheme.line, lineWidth: 1) }
                }

                Divider().overlay(AppTheme.line)

                VStack(alignment: .leading, spacing: 12) {
                    Text("分析对话").font(.system(size: 19, weight: .semibold, design: .serif)).foregroundStyle(AppTheme.ink)
                    ForEach(archive.messages) { message in
                        ChatMessageCard(text: message.text, isUser: message.role == .user) { EmptyView() }
                    }
                }
            }
            .padding(20).padding(.bottom, 36)
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .navigationTitle("分析历史")
        .navigationBarTitleDisplayMode(.inline)
    }
}
