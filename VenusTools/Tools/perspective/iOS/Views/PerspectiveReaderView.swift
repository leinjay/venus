import SwiftUI

struct PerspectiveReaderView: View {
    let item: PerspectiveItem
    let store: PerspectiveStore

    private enum ReaderState {
        case loading
        case loaded(PerspectiveDetail)
        case unavailable
        case failed
    }

    @State private var state = ReaderState.loading
    @State private var retryCount = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(item.title)
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(AppTheme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(item.metadata)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.pine)
                }
                let asset = store.previewCover(for: item)
                if asset != nil || item.coverFile != nil || PerspectiveService.httpsURL(item.coverUrl) != nil {
                    PerspectiveCover(item: item, assetName: asset, store: store)
                        .frame(height: 210)
                        .clipShape(.rect(cornerRadius: 17))
                }
                if !item.summary.isEmpty && (item.kind != .poem || !hasBody) {
                    Text(verbatim: item.summary)
                        .font(.body)
                        .foregroundStyle(AppTheme.pineDark)
                        .lineSpacing(5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(15)
                        .background(AppTheme.sage, in: .rect(cornerRadius: 13))
                }
                readerContent
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .navigationTitle(store.isOfflineLibrary ? "离线阅读" : (store.isPreview ? "\(item.kind.title) · 预览" : item.kind.title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task(id: retryCount) { await load() }
    }

    private var hasBody: Bool {
        guard case .loaded(let detail) = state else { return false }
        return detail.body != nil
    }

    @ViewBuilder private var readerContent: some View {
        switch state {
        case .loading:
            ProgressView("正在加载详情")
                .frame(maxWidth: .infinity, minHeight: 78)
        case .loaded(let detail):
            if let body = detail.body {
                Text(verbatim: body)
                    .font(item.kind == .poem ? .title3 : .body)
                    .foregroundStyle(AppTheme.ink)
                    .lineSpacing(item.kind == .poem ? 10 : 7)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let sourceUrl = detail.sourceUrl {
                Link(destination: sourceUrl) {
                    Label("查看原文", systemImage: "arrow.up.right")
                        .padding(.vertical, 5)
                }
                .buttonStyle(.bordered)
            }
        case .unavailable:
            Label("本篇暂不可用", systemImage: "doc")
                .font(.subheadline)
                .foregroundStyle(AppTheme.pine)
        case .failed:
            Label("暂时无法加载详情", systemImage: "wifi.slash")
                .font(.subheadline)
                .foregroundStyle(AppTheme.pine)
            Button("重试") { retryCount += 1 }
                .buttonStyle(.bordered)
        }
    }

    private func load() async {
        state = .loading
        do {
            let detail = try await store.detail(for: item)
            if !Task.isCancelled { state = .loaded(detail) }
        } catch PerspectiveServiceError.unavailable {
            if !Task.isCancelled { state = .unavailable }
        } catch {
            if !Task.isCancelled { state = .failed }
        }
    }
}
