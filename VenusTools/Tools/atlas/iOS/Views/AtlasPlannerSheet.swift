import SwiftUI

struct AtlasPlannerSheet: View {
    @ObservedObject var planner: AtlasPlanner
    @ObservedObject var store: AtlasStore
    let place: AtlasPlace?
    let mapCenter: AtlasCoordinate
    let onRoute: (AtlasRoute) -> Void
    let onPlace: (AtlasPlanner.Match) -> Void
    let onManageModels: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    @State private var follow = true
    @State private var includesLocation = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if planner.messages.isEmpty { introduction }
                        ForEach(planner.messages) { message in
                            ChatMessageCard(text: message.text, isUser: message.isUser, generating: message.state == .receiving,
                                            activity: planner.phase) {
                                if let web = message.web { AtlasWebSources(reply: web) }
                                if message.state == .receiving, let query = planner.mapQuery {
                                    Label(query, systemImage: "map").font(.footnote).foregroundStyle(AppTheme.pine)
                                }
                                if !message.places.isEmpty { placeMatches(message.places) }
                                if let route = message.route { routeCard(route) }
                            }
                            .id(message.id)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: 680)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(DragGesture().onChanged { _ in follow = false })
                .onChange(of: planner.messages.last?.id, initial: true) { _, id in
                    if follow, let id { proxy.scrollTo(id, anchor: .bottom) }
                }
                .onChange(of: planner.messages.last?.state) { _, state in
                    if follow, state != .receiving, let id = planner.messages.last?.id { proxy.scrollTo(id, anchor: .top) }
                }
                .overlay(alignment: .bottom) {
                    if !follow, let id = planner.messages.last?.id {
                        ChatJumpToLatestButton { follow = true; proxy.scrollTo(id, anchor: .top) }
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle("AI 地图助手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("模型设置", systemImage: "gearshape", action: onManageModels)
                        Button("新对话", systemImage: "square.and.pencil") { planner.reset(); follow = true }
                            .disabled(planner.messages.isEmpty && planner.input.isEmpty)
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("对话选项") }
                }
            }
            .atlasStorageError(store)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onDisappear {
            planner.stop()
            planner.webEnabled = false
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { planner.stop() } }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("下一站去哪儿？", systemImage: "sparkles")
                .font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Label(place?.name ?? (includesLocation ? "当前位置" : "地图视野中心"), systemImage: "mappin.circle")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppTheme.pineDark)
            let example = includesLocation ? "帮我找附近的咖啡馆。" :
                place == nil ? "查一下地图这片区域附近的咖啡馆。" : "找一下所选地点附近的咖啡馆和公园。"
            Button {
                planner.input = example
                focused = true
            } label: {
                Label(example, systemImage: "arrow.up.left")
                    .font(.subheadline)
                    .multilineTextAlignment(.leading)
                    .frame(minHeight: 44)
                    .foregroundStyle(AppTheme.pine)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard()
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            ConversationModelControl(purpose: .routePlanning, conversation: planner.conversation)
                .disabled(planner.isGenerating)
            locationControl
            HStack(alignment: .bottom, spacing: 5) {
                ChatWebSearchButton(enabled: $planner.webEnabled, purpose: .routePlanning, conversation: planner.conversation)
                    .disabled(planner.isGenerating)
                ChatComposerField(placeholder: "找地点、问地址，或规划路线…", text: $planner.input, focused: $focused)
                    .disabled(planner.isGenerating)
                ChatSendButton(generating: planner.isGenerating, compact: true, action: sendOrStop)
                    .disabled(!planner.isGenerating && (planner.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                                       planner.input.count > 2000 || (includesLocation && store.isLocating)))
            }
            .padding(3)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 25))
            .overlay { RoundedRectangle(cornerRadius: 25).strokeBorder(AppTheme.line).allowsHitTesting(false) }
            if planner.webEnabled || planner.input.count > 2000 {
                Text(planner.input.count > 2000 ? "每条消息最多 2,000 字" : "联网已开启 · 本轮会查询网页")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(AppTheme.pineDark)
                    .padding(.horizontal, 8)
            }
        }
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
        .chatComposerSurface()
    }

    private var locationControl: some View {
        Button {
            includesLocation.toggle()
            if includesLocation, store.recentMapLocation == nil { store.locate() }
        } label: {
            Label(locationLabel, systemImage: includesLocation ? "location.fill" : "location")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.pineDark)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(includesLocation ? AppTheme.sage : AppTheme.canvas, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint(includesLocation ? "点按取消附加设备定位" : "发送消息时将设备定位发给当前模型")
        .disabled(planner.isGenerating)
    }

    private var locationLabel: String {
        guard includesLocation else { return "使用当前位置" }
        if store.isLocating { return "正在定位…" }
        return store.recentMapLocation == nil ? "等待有效定位" : "已附加当前位置"
    }

    private func sendOrStop() {
        if planner.isGenerating {
            planner.stop()
        } else {
            let currentLocation = includesLocation ? store.recentMapLocation : nil
            if includesLocation, currentLocation == nil {
                store.locate()
                return
            }
            follow = true
            focused = false
            planner.send(context: AtlasPlannerContext(selected: place, current: currentLocation,
                                                      viewport: mapCenter))
        }
    }

    private func placeMatches(_ matches: [AtlasPlanner.Match]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(matches) { match in
                Button { onPlace(match) } label: {
                    let distance = match.distance.map { "直线 \(AtlasFormat.distance($0))" }
                    AtlasListRow(title: match.place.name, subtitle: [match.place.subtitle, distance].compactMap { $0 }.joined(separator: " · "),
                                 symbol: "mappin.circle")
                }
                .buttonStyle(.plain)
                .accessibilityHint("在地图上打开这个地点")
            }
        }
    }

    private func routeCard(_ route: AtlasRoute) -> some View {
        let saved = store.routes.contains(where: { $0.id == route.id })
        return VStack(alignment: .leading, spacing: 10) {
            Text(route.title).font(.headline)
            Label(route.metrics, systemImage: route.mode.symbol).font(.caption.weight(.medium)).foregroundStyle(AppTheme.pineDark)
            AtlasRouteStops(route: route, showsAddresses: false)
            ViewThatFits(in: .horizontal) {
                HStack { routeActions(route, saved: saved) }
                VStack(alignment: .leading) { routeActions(route, saved: saved) }
            }
            .font(.footnote.weight(.semibold))
        }
        .padding(12)
        .background(AppTheme.sage.opacity(0.6), in: RoundedRectangle(cornerRadius: 13))
    }

    @ViewBuilder private func routeActions(_ route: AtlasRoute, saved: Bool) -> some View {
        Button(saved ? "已保存" : "保存路线", systemImage: saved ? "checkmark" : "bookmark") { store.save(route) }
            .buttonStyle(.borderedProminent).disabled(saved)
        Button("在地图上查看", systemImage: "map") { onRoute(route) }.buttonStyle(.bordered)
    }
}

private struct AtlasWebSources: View {
    let reply: ModelWebReply

    var body: some View {
        let urls = reply.citations.map(\.url)
        let unique = Array(Set(urls)).sorted { (urls.firstIndex(of: $0) ?? 0) < (urls.firstIndex(of: $1) ?? 0) }
        VStack(alignment: .leading, spacing: 8) {
            Label("联网查证", systemImage: "globe").font(.caption.weight(.semibold)).foregroundStyle(AppTheme.pineDark)
            if !reply.text.isEmpty {
                DisclosureGroup("检索摘要") {
                    Text(annotated(sources: unique)).font(.subheadline)
                        .foregroundStyle(AppTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }.font(.caption.weight(.medium))
            }
            if unique.isEmpty {
                Text("本次搜索没有返回可引用网页。").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(unique.enumerated()), id: \.element) { index, url in
                Link("[\(index + 1)] \(reply.citations.first { $0.url == url }?.title ?? url.host ?? "网页来源")", destination: url)
                    .font(.caption)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(10)
        .background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 12))
    }

    private func annotated(sources: [URL]) -> AttributedString {
        let scalars = reply.text.unicodeScalars
        var result = AttributedString()
        var previous = scalars.startIndex
        var previousOffset = 0
        for citation in reply.citations {
            guard let number = sources.firstIndex(of: citation.url),
                  let boundary = scalars.index(previous, offsetBy: citation.endIndex - previousOffset, limitedBy: scalars.endIndex) else { continue }
            result += AttributedString(String(scalars[previous..<boundary]))
            var link = AttributedString(" [\(number + 1)]")
            link.link = citation.url
            result += link
            previous = boundary
            previousOffset = citation.endIndex
        }
        result += AttributedString(String(scalars[previous...]))
        return result
    }
}

struct AtlasRouteStops: View {
    let route: AtlasRoute
    let showsAddresses: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(route.stops.enumerated()), id: \.offset) { index, stop in
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Text("\(index + 1)").font(.caption2.bold().monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 21, height: 21)
                            .background(AppTheme.pineDark, in: Circle())
                            .accessibilityLabel("第 \(index + 1) 站")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(stop.name).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.ink)
                            if showsAddresses { Text(stop.subtitle).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 30)
                    if route.legs.indices.contains(index) {
                        HStack(spacing: 10) {
                            Rectangle().fill(AppTheme.pine.opacity(0.3)).frame(width: 1, height: 17)
                            Text(route.legs[index].map { "\(AtlasFormat.distance($0.distance)) · \(AtlasFormat.duration($0.travelTime))" } ??
                                 "暂未生成此段")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.ink.opacity(0.68))
                        }
                        .padding(.leading, 10)
                    }
                }
            }
        }
    }
}

struct AtlasRouteSheet: View {
    let route: AtlasRoute
    @ObservedObject var store: AtlasStore
    let onLinkTask: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(route.title).font(.title2.weight(.bold))
                        Label(route.metrics, systemImage: route.mode.symbol).font(.subheadline).foregroundStyle(AppTheme.pineDark)
                        if let note = route.note { ChatMarkdownText(text: note, compact: true) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .surfaceCard()
                    AtlasRouteStops(route: route, showsAddresses: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .surfaceCard()
                    Button("关联任务", systemImage: "checklist", action: onLinkTask).buttonStyle(.borderedProminent)
                }
                .padding(16)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle("路线详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if store.routes.contains(where: { $0.id == route.id }) { Text("已保存").font(.subheadline) }
                    else { Button("保存") { store.save(route) } }
                }
            }
            .atlasStorageError(store)
        }
    }
}
