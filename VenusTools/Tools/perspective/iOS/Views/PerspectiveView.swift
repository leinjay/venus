import SwiftUI

struct PerspectiveView: View {
    let isSelected: Bool
    let api: RemoteAPI?
    let owner: RemoteProfile?

    @EnvironmentObject private var account: RemoteAccount
    @StateObject private var store: PerspectiveStore
    @State private var opened = false
    @State private var phase = PerspectiveWebPhase.loading
    @State private var attempt = 0
    @State private var showOffline = false

    init(isSelected: Bool, api: RemoteAPI?, owner: RemoteProfile?) {
        self.isSelected = isSelected
        self.api = api
        self.owner = owner
        _store = StateObject(wrappedValue: PerspectiveStore(api: api, owner: owner))
    }

    var body: some View {
        if store.usesGateway, let api, let owner {
            ZStack {
                AppTheme.canvas.ignoresSafeArea()
                if opened {
                    PerspectiveWebView(api: api, owner: owner, phase: $phase,
                                       onOffline: { showOffline = true }, onReading: store.remember,
                                       onWithdrawal: store.forget)
                        .id(attempt)
                        .opacity(phase == .ready ? 1 : 0)
                        .allowsHitTesting(phase == .ready)
                        .accessibilityHidden(phase != .ready)
                }
                switch phase {
                case .ready:
                    EmptyView()
                case .loading:
                    ProgressView("正在打开视角")
                case .failed(let message):
                    ContentUnavailableView {
                        Label("暂时无法打开视角", systemImage: "book.closed")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("重试") { phase = .loading; attempt += 1 }
                            .buttonStyle(.borderedProminent)
                        Button("离线阅读") { showOffline = true }
                    }
                case .expired:
                    ProgressView("正在更新登录状态")
                        .onAppear {
                            guard account.api?.cookie == api.cookie else { return }
                            account.signOut(expired: true)
                        }
                }
            }
            .onChange(of: isSelected, initial: true) { _, selected in
                if selected { opened = true }
            }
            .sheet(isPresented: $showOffline) {
                PerspectiveLibraryView(isSelected: true, store: store)
                    .presentationDragIndicator(.visible)
            }
        } else {
            PerspectiveLibraryView(isSelected: isSelected, store: store)
        }
    }
}

private struct PerspectiveLibraryView: View {
    let isSelected: Bool
    @ObservedObject var store: PerspectiveStore
    @EnvironmentObject private var account: RemoteAccount
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = 40.0
    @State private var category: PerspectiveKind?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if store.needsLogin {
                        Text("登录后可浏览完整期刊、练习英语、阅读和听书、查看资源，并使用页面中的 AI 助手。")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.pineDark)
                        Button {
                            if account.api != nil { account.signOut(expired: true) }
                            account.showLogin = true
                        } label: {
                            Label("登录 Venus Remotes", systemImage: "person.crop.circle")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if store.isOfflineLibrary {
                        offlineLibrary
                    } else if let feed = store.feed {
                        filters
                        if store.refreshFailed {
                            Label("暂时无法更新，显示已缓存的一期", systemImage: "wifi.slash")
                                .font(.footnote)
                                .foregroundStyle(AppTheme.pineDark)
                        }
                        edition(feed)
                    } else {
                        feedStatus
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 28)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .modifier(PerspectiveRefresh(store: store))
            .toolbar(.hidden, for: .navigationBar)
        }
        .task(id: isSelected && scenePhase == .active) {
            if !store.usesGateway, isSelected, scenePhase == .active { await store.refreshIfNeeded() }
        }
    }

    @ViewBuilder private var offlineLibrary: some View {
        if store.recent.isEmpty {
            ContentUnavailableView("还没有离线文章", systemImage: "book.closed",
                                   description: Text("在期刊里打开文章后，可以在这里离线阅读。"))
        } else {
            LazyVStack(spacing: 0) {
                ForEach(store.recent) { item in
                    NavigationLink {
                        PerspectiveReaderView(item: item, store: store)
                    } label: {
                        recommendationRow(item)
                    }
                    .buttonStyle(.plain)
                    Divider().overlay(AppTheme.line)
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                if !store.isOfflineLibrary {
                    let date = store.feed?.editionDate ?? PerspectiveDate.edition()
                    Text(PerspectiveDate.heading(for: date))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.pine)
                }
                Text(store.isOfflineLibrary ? "离线阅读" : "视角")
                    .font(.system(size: titleSize, weight: .bold))
                    .foregroundStyle(AppTheme.ink)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            if store.isOfflineLibrary && !store.needsLogin {
                Button("完成") { dismiss() }
            } else if store.isPreview {
                Text("内容预览")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.pineDark)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(AppTheme.sage, in: Capsule())
            } else if store.isConfigured && !store.needsLogin {
                Button {
                    Task { await store.refresh() }
                } label: {
                    Group {
                        if store.isRefreshing {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.body.weight(.semibold))
                        }
                    }
                    .frame(width: 44, height: 44)
                    .foregroundStyle(AppTheme.pine)
                    .background(AppTheme.surface, in: Circle())
                    .overlay { Circle().strokeBorder(AppTheme.line) }
                }
                .buttonStyle(.plain)
                .disabled(store.isRefreshing)
                .accessibilityLabel(store.isRefreshing ? "正在更新视角" : "刷新视角")
            }
        }
    }

    private var filters: some View {
        ViewThatFits(in: .horizontal) {
            filterRow
            ScrollView(.horizontal) { filterRow.fixedSize(horizontal: true, vertical: false) }
                .scrollIndicators(.hidden)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("内容分类")
    }

    private var filterRow: some View {
        HStack(spacing: 8) {
            filter(nil, title: "全部")
            ForEach(PerspectiveKind.allCases, id: \.self) { kind in
                filter(kind, title: kind.title)
            }
        }
    }

    private func filter(_ kind: PerspectiveKind?, title: String) -> some View {
        let selected = category == kind
        return Button {
            category = kind
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? .white : AppTheme.ink)
                .background(selected ? AppTheme.pineDark : AppTheme.surface, in: Capsule())
                .overlay { Capsule().strokeBorder(selected ? .clear : AppTheme.line) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func edition(_ feed: PerspectiveFeed) -> some View {
        let featured = category == nil ? feed.featured : nil
        let items = feed.items.filter { item in
            (category == nil || item.kind == category) && item.id != featured?.id
        }
        return VStack(alignment: .leading, spacing: 21) {
            if let featured {
                NavigationLink {
                    PerspectiveReaderView(item: featured, store: store)
                } label: {
                    featuredCard(featured, heading: feed.isToday ? "今日精选" : "本期精选")
                }
                .buttonStyle(.plain)
            }
            if !items.isEmpty {
                recommendationList(items, feed: feed)
            } else if featured == nil {
                ContentUnavailableView(
                    category.map { "本期暂无\($0.title)" } ?? "本期内容待发布",
                    systemImage: category?.symbol ?? "newspaper"
                )
                .padding(.vertical, 20)
            }
        }
    }

    private func featuredCard(_ item: PerspectiveItem, heading: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(heading)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.black.opacity(0.55), in: Capsule())

            Spacer(minLength: 54)

            Text(item.title)
                .font(.title2.weight(.bold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .bottom, spacing: 12) {
                Text(item.summary)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(.white.opacity(0.18), in: Circle())
                    .overlay { Circle().strokeBorder(.white.opacity(0.28)) }
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 232, alignment: .leading)
        .background {
            cover(item)
                .overlay {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0.05),
                        .init(color: .black.opacity(0.12), location: 0.42),
                        .init(color: .black.opacity(0.78), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
        }
        .clipShape(.rect(cornerRadius: 22))
    }

    private func recommendationList(_ items: [PerspectiveItem], feed: PerspectiveFeed) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(category?.title ?? (feed.isToday ? "今日推荐" : "本期推荐"))
                    .font(.title3.weight(.bold))
                    .foregroundStyle(AppTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if !store.isPreview {
                    Text("\(PerspectiveDate.time(feed.updatedAt)) 更新")
                        .font(.caption)
                        .foregroundStyle(AppTheme.pine)
                }
            }
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    NavigationLink {
                        PerspectiveReaderView(item: item, store: store)
                    } label: {
                        recommendationRow(item)
                    }
                    .buttonStyle(.plain)
                    if item.id != items.last?.id {
                        Divider().overlay(AppTheme.line)
                    }
                }
            }
        }
    }

    private func recommendationRow(_ item: PerspectiveItem) -> some View {
        HStack(spacing: 13) {
            if !dynamicTypeSize.isAccessibilitySize {
                cover(item)
                    .frame(width: 66, height: 66)
                    .clipShape(.rect(cornerRadius: 13))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.section ?? item.kind.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.pine)
                Text(item.title)
                    .font(.headline)
                    .foregroundStyle(AppTheme.ink)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(item.metadata)
                    .font(.caption)
                    .foregroundStyle(AppTheme.pineDark.opacity(0.85))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.pine)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func cover(_ item: PerspectiveItem) -> PerspectiveCover {
        PerspectiveCover(item: item, assetName: store.previewCover(for: item), store: store)
    }

    @ViewBuilder private var feedStatus: some View {
        if store.needsLogin {
            ContentUnavailableView("还没有缓存的期刊", systemImage: "book.closed")
        } else if !store.isConfigured {
            ContentUnavailableView("内容源地址无效", systemImage: "newspaper",
                                   description: Text("请检查配置的 HTTPS 服务器地址。"))
                .padding(.vertical, 22)
        } else if store.refreshFailed && !store.isRefreshing {
            ContentUnavailableView {
                Label("暂时无法加载视角", systemImage: "wifi.slash")
            } actions: {
                Button("重试") { Task { await store.refresh() } }
                    .buttonStyle(.bordered)
            }
            .padding(.vertical, 22)
        } else {
            ProgressView("正在加载视角")
                .frame(maxWidth: .infinity, minHeight: 160)
        }
    }
}

private struct PerspectiveRefresh: ViewModifier {
    let store: PerspectiveStore

    @ViewBuilder func body(content: Content) -> some View {
        if store.usesGateway { content }
        else { content.refreshable { await store.refresh() } }
    }
}

struct PerspectiveCover: View {
    let item: PerspectiveItem
    let assetName: String?
    let store: PerspectiveStore
    @State private var localCover: UIImage?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                background
                if let assetName {
                    fitted(Image(assetName), in: size)
                } else if let localCover {
                    fitted(Image(uiImage: localCover), in: size)
                } else if !store.isOfflineLibrary, item.coverFile == nil, let url = PerspectiveService.httpsURL(item.coverUrl) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image { fitted(image, in: size) }
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .accessibilityHidden(true)
        .task(id: item.id + (item.coverFile ?? "")) {
            localCover = await store.cover(for: item)
        }
    }

    private var background: some View {
        let color = switch item.kind {
        case .news: Color(hex: 0xEEDFCC)
        case .article: AppTheme.sage
        case .poem: Color(hex: 0xE7EBDC)
        }
        return color.overlay {
            Image(systemName: item.kind.symbol)
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(AppTheme.pine)
        }
    }

    private func fitted(_ image: Image, in size: CGSize) -> some View {
        image.resizable().scaledToFill().frame(width: size.width, height: size.height)
    }
}
