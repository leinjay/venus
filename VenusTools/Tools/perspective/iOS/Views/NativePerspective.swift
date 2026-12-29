import SwiftUI

enum ReaderSection: String, CaseIterable, Identifiable {
    case today = "今日期刊", english = "英语训练", books = "书架", resource = "资源", feedback = "反馈建议"
    var id: Self { self }

    func adjacentSection(for translation: CGSize) -> Self? {
        guard abs(translation.width) >= 80, abs(translation.width) > abs(translation.height) * 1.5,
              let index = Self.allCases.firstIndex(of: self) else { return nil }
        let next = index + (translation.width < 0 ? 1 : -1)
        return Self.allCases.indices.contains(next) ? Self.allCases[next] : nil
    }

    var icon: String {
        switch self {
        case .today: "newspaper"
        case .english: "headphones"
        case .books: "book"
        case .resource: "folder"
        case .feedback: "bubble.left"
        }
    }
}

struct NativePerspective: View {
    let client: ReaderClient
    @State private var visited: Set<ReaderSection> = []
    @Binding var offline: Bool

    var body: some View {
        @Bindable var client = client
        VStack(spacing: 0) {
            header.onPageSwipe(perform: switchSection)
            ZStack {
                ForEach(ReaderSection.allCases) { section in
                    if client.section == section || visited.contains(section) {
                        NavigationStack {
                            page(section)
                                .onPageSwipe(perform: switchSection)
                                .toolbar(.hidden, for: .navigationBar)
                        }
                        .opacity(client.section == section ? 1 : 0)
                        .allowsHitTesting(client.section == section)
                        .accessibilityHidden(client.section != section)
                        .environment(\.readerActive, client.section == section)
                    }
                }
            }
        }
        .tint(ReaderTheme.pine)
        .background(ReaderTheme.canvas)
        .environment(client)
        .environment(\.colorScheme, .light)
        .sheet(item: $client.lookup) { request in ReaderLookup(request: request).environment(client) }
        .onChange(of: client.section, initial: true) { _, section in visited.insert(section) }
        .fullScreenCover(item: $client.assistant) { context in
            ReaderAssistant(context: context).environment(client).preferredColorScheme(.light)
        }
        .sheet(isPresented: $client.wordsPresented) { VocabularyBook().environment(client) }
        .alert("视角", isPresented: Binding(get: { client.message != nil }, set: { if !$0 { client.message = nil } })) {
            Button("好") { client.message = nil }
        } message: { Text(client.message ?? "") }
    }

    private func switchSection(_ translation: CGSize) {
        guard let next = client.section.adjacentSection(for: translation) else { return }
        withAnimation(.easeOut(duration: 0.2)) { client.section = next }
    }

    @ViewBuilder private func page(_ section: ReaderSection) -> some View {
        switch section {
        case .today: JournalView(offline: $offline)
        case .english: EnglishTraining()
        case .books: ReaderBooks()
        case .resource: ReaderResources(ref: "")
        case .feedback: ReaderSuggestions()
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            TabHeader(tab: .perspective) {
                Button { client.refresh += 1 } label: { TabActionIcon(symbol: "arrow.clockwise") }
                    .buttonStyle(ScrollTapButtonStyle())
                    .accessibilityLabel("刷新当前内容")
            }
            ViewThatFits(in: .horizontal) {
                navigation(icons: true).fixedSize(horizontal: true, vertical: false).frame(minWidth: 540)
                navigation(icons: false)
                ScrollView(.horizontal) { navigation(icons: false) }.scrollIndicators(.hidden).pageSwipeExcluded()
            }.padding(.horizontal, 16)
            Divider()
        }.background(ReaderTheme.canvas)
    }

    private func navigation(icons: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(ReaderSection.allCases) { section in
                Button {
                    client.section = section
                } label: {
                    HStack(spacing: 4) {
                        if icons { Image(systemName: section.icon) }
                        Text(section.rawValue)
                    }
                    .font(.system(size: 14.5, weight: .semibold)).fixedSize()
                    .foregroundStyle(client.section == section ? ReaderTheme.pine : ReaderTheme.muted)
                    .padding(.horizontal, 3).frame(minHeight: 44)
                    .overlay(alignment: .bottom) {
                        if client.section == section { Capsule().fill(ReaderTheme.pine).frame(height: 3) }
                    }
                }.buttonStyle(ScrollTapButtonStyle())
                    .accessibilityAddTraits(client.section == section ? .isSelected : [])
                if section != .feedback { Spacer(minLength: 0) }
            }
        }
    }
}

private struct ReaderActive: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var readerActive: Bool {
        get { self[ReaderActive.self] }
        set { self[ReaderActive.self] = newValue }
    }
}

struct ReaderHeading: View {
    let title: String
    var date: String? = PerspectiveDate.edition()
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(ReaderTheme.title(28)).foregroundStyle(ReaderTheme.pineDark).accessibilityAddTraits(.isHeader)
            Spacer()
            if let date {
                Text(ReaderTheme.date(date)).font(.system(size: 14, weight: .medium)).foregroundStyle(ReaderTheme.muted)
            }
        }.padding(.top, 17).padding(.bottom, 14)
            .overlay(alignment: .bottom) { ReaderTheme.pine.frame(height: 2) }
    }
}

struct ReaderPage<Content: View>: View {
    @Environment(ReaderClient.self) private var client
    @Environment(\.readerActive) private var active
    let context: ReaderContext
    var reload: () async -> Void
    var scrollID: Binding<Int?>? = nil
    @State private var loadedGeneration: Int?
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                content()
            }.scrollTargetLayout(isEnabled: scrollID != nil)
                .padding(.horizontal, 20).padding(.bottom, 120).frame(maxWidth: 780)
                .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: scrollID ?? .constant(nil), anchor: .top)
        .background(ReaderTheme.canvas.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await reload() }
        .task(id: client.refresh) {
            guard active, loadedGeneration != client.refresh else { return }
            let generation = client.refresh
            await reload()
            if !Task.isCancelled { loadedGeneration = generation }
        }
        .overlay(alignment: .bottomTrailing) {
            if !context.route.hasPrefix("/books") { ReaderTools(context: context) }
        }
    }
}

struct ReaderRetry: View {
    let message: String
    let retry: () async -> Void
    var body: some View {
        VStack(spacing: 12) {
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("重试") { Task { await retry() } }.buttonStyle(.bordered)
        }.frame(maxWidth: .infinity).readerCard(30)
    }
}

struct ReaderPill: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 14.5, weight: .semibold)).fixedSize()
                .foregroundStyle(selected ? .white : ReaderTheme.muted)
                .padding(.horizontal, 12).frame(minHeight: 36)
                .background(selected ? ReaderTheme.pine : Color.clear, in: Capsule())

        }.buttonStyle(ScrollTapButtonStyle()).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
