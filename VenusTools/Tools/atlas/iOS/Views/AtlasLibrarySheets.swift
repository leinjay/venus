import MapKit
import SwiftUI

@MainActor
struct AtlasSearchDropdown: View {
    private enum Display {
        case suggestions, resolving, results([AtlasPlace]), failed(String)
    }

    private enum CoordinateInput {
        case place(AtlasPlace), invalid

        init?(_ query: String) {
            let parts = query.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "," || $0 == "，" })
            guard parts.count == 2, let latitude = Double(parts[0].trimmingCharacters(in: .whitespaces)),
                  let longitude = Double(parts[1].trimmingCharacters(in: .whitespaces)) else { return nil }
            let point = AtlasCoordinate(.init(latitude: latitude, longitude: longitude))
            self = point.isValid ? .place(AtlasPlace(name: "地图落点", coordinate: point)) : .invalid
        }
    }

    let near: AtlasCoordinate
    var title = "搜索地点"
    @Binding var isSearching: Bool
    let onSelect: (AtlasPlace) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var focused: Bool
    @StateObject private var suggestions = AtlasPlaceSuggestions()
    @State private var text = ""
    @State private var display = Display.suggestions
    @State private var request: Task<Void, Never>?

    private var query: String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(AppTheme.pine)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .onTapGesture { focused = true }
                    .accessibilityHidden(true)
                TextField(title, text: $text, prompt: Text(isSearching ? "地标、地址或经纬度" : title))
                    .font(.subheadline.weight(.semibold))
                    .focused($focused)
                    .submitLabel(.search)
                    .onSubmit(searchText)
                    .accessibilityIdentifier("atlas.searchField")
                if isSearching {
                    if !text.isEmpty {
                        Button { text = ""; focused = true } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除输入")
                    }
                    Button("取消", action: dismiss)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.pineDark)
                        .frame(minWidth: 44, minHeight: 44)
                        .buttonStyle(.plain)
                } else if !typeSize.isAccessibilitySize {
                    Text("长按地图选点")
                        .font(.caption)
                        .foregroundStyle(AppTheme.ink.opacity(0.68))
                        .onTapGesture { focused = true }
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.13), radius: 8, y: 3)

            if isSearching, !query.isEmpty {
                ViewThatFits(in: .vertical) {
                    results.fixedSize(horizontal: false, vertical: true)
                    ScrollView { results }
                        .scrollDismissesKeyboard(.never)
                }
                .frame(maxHeight: 296)
                .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(AppTheme.line).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.12), radius: 11, y: 5)
            }
        }
        .foregroundStyle(AppTheme.ink)
        .onChange(of: focused) { _, hasFocus in
            if hasFocus && !isSearching { isSearching = true }
        }
        .onChange(of: isSearching, initial: true) { _, active in
            if active { focused = true; refreshSuggestions() }
            else { reset() }
        }
        .onChange(of: query) { _, _ in
            if isSearching { refreshSuggestions() }
        }
        .onDisappear { reset() }
    }

    private var results: some View {
        VStack(spacing: 0) {
            switch display {
            case .suggestions:
                suggestionRows
            case .resolving:
                ProgressView("正在查找地点")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            case let .results(places):
                if places.isEmpty {
                    Text("没找到地点，试试加上城市或区名。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                } else {
                    ForEach(places) { place in
                        row(title: place.name, subtitle: place.subtitle) { choose(place) }
                        if place.id != places.last?.id { separator }
                    }
                }
            case let .failed(message):
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                row(title: "重试搜索", symbol: "arrow.clockwise", action: searchText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    @ViewBuilder private var suggestionRows: some View {
        switch CoordinateInput(query) {
        case let .place(place):
            row(title: "在地图上查看坐标", subtitle: place.coordinate.label, symbol: "scope") { choose(place) }
        case .invalid:
            Text("纬度应在 −90° 至 90°，经度应在 −180° 至 180°。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        case nil:
            if suggestions.isLoading {
                ProgressView("正在匹配地点")
                    .font(.caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
            ForEach(Array(suggestions.matches.enumerated()), id: \.offset) { _, completion in
                row(title: completion.title, subtitle: completion.subtitle,
                    titleHighlights: completion.titleHighlightRanges, subtitleHighlights: completion.subtitleHighlightRanges) {
                    resolve(completion)
                }
                separator
            }
            let label = query.count > 42 ? String(query.prefix(42)) + "…" : query
            row(title: "搜索「\(label)」", symbol: "magnifyingglass", action: searchText)
        }
    }

    private var separator: some View {
        Divider().padding(.leading, 61).padding(.trailing, 13)
    }

    private func row(title: String, subtitle: String = "", symbol: String = "mappin.circle",
                     titleHighlights: [NSValue] = [], subtitleHighlights: [NSValue] = [],
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            AtlasListRow(title: title, subtitle: subtitle, symbol: symbol, titleHighlights: titleHighlights,
                         subtitleHighlights: subtitleHighlights)
                .padding(.horizontal, 13)
                .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
    }

    private func refreshSuggestions() {
        request?.cancel()
        request = nil
        display = .suggestions
        if CoordinateInput(query) == nil { suggestions.update(query, near: near) }
        else { suggestions.cancel() }
    }

    private func searchText() {
        guard !query.isEmpty else { return }
        switch CoordinateInput(query) {
        case let .place(place): choose(place)
        case .invalid: break
        case nil:
            let query = query
            resolvePlaces { try await AtlasMaps.search(query, near: near) }
        }
    }

    private func resolve(_ completion: MKLocalSearchCompletion) {
        resolvePlaces(openSingleMatch: true) { try await AtlasMaps.resolve(completion, near: near) }
    }

    private func resolvePlaces(openSingleMatch: Bool = false, _ load: @escaping () async throws -> [AtlasPlace]) {
        focused = false
        request?.cancel()
        suggestions.cancel()
        display = .resolving
        request = Task { @MainActor in
            do {
                let matches = try await load()
                guard !Task.isCancelled, isSearching else { return }
                if openSingleMatch, matches.count == 1, let match = matches.first { choose(match) }
                else { display = .results(matches) }
            } catch {
                guard !Task.isCancelled, isSearching else { return }
                display = .failed("Apple 地图暂时无法完成搜索。")
            }
        }
    }

    private func choose(_ place: AtlasPlace) {
        dismiss()
        onSelect(place)
    }

    private func dismiss() {
        isSearching = false
        reset()
    }

    private func reset() {
        focused = false
        text = ""
        request?.cancel()
        request = nil
        suggestions.cancel()
        display = .suggestions
    }
}

@MainActor
private final class AtlasPlaceSuggestions: NSObject, ObservableObject, @preconcurrency MKLocalSearchCompleterDelegate {
    @Published private(set) var matches: [MKLocalSearchCompletion] = []
    @Published private(set) var isLoading = false
    private var pending: Task<Void, Never>?
    private var completer: MKLocalSearchCompleter?

    func update(_ query: String, near point: AtlasCoordinate) {
        cancel()
        guard !query.isEmpty else { return }
        isLoading = true
        pending = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            let search = MKLocalSearchCompleter()
            search.delegate = self
            search.resultTypes = [.address, .pointOfInterest]
            search.region = MKCoordinateRegion(center: point.value, latitudinalMeters: 40_000, longitudinalMeters: 40_000)
            self.completer = search
            search.queryFragment = query
        }
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        completer?.delegate = nil
        completer?.cancel()
        completer = nil
        matches = []
        isLoading = false
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        guard completer === self.completer else { return }
        matches = Array(completer.results.prefix(10))
        isLoading = false
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        guard completer === self.completer else { return }
        isLoading = false
    }
}

struct AtlasLibrarySheet: View {
    @ObservedObject var store: AtlasStore
    let onPlace: (AtlasPlace) -> Void
    let onRoute: (AtlasRoute) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var routes = false
    @State private var deletingRoute: AtlasRoute?

    var body: some View {
        NavigationStack {
            VStack(spacing: 4) {
                Picker("已保存资料", selection: $routes) {
                    Text("收藏").tag(false)
                    Text("路线").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                if routes && store.routes.isEmpty {
                    ContentUnavailableView("还没有保存的路线", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                                           description: Text("在 AI 规划里保存中意的行程。"))
                } else if !routes && store.favorites.isEmpty {
                    ContentUnavailableView("还没有收藏的地点", systemImage: "star",
                                           description: Text("选中地点后，点星号保存。"))
                } else {
                    List {
                        if routes {
                            ForEach(store.routes) { route in
                                Button { onRoute(route) } label: {
                                    AtlasListRow(title: route.title, subtitle: route.metrics, symbol: route.mode.symbol)
                                }
                                .swipeActions(allowsFullSwipe: false) {
                                    Button("删除", systemImage: "trash", role: .destructive) { deletingRoute = route }
                                }
                            }
                        } else {
                            ForEach(store.favorites) { place in
                                Button { onPlace(place) } label: {
                                    AtlasListRow(title: place.name, subtitle: place.subtitle, symbol: "star")
                                }
                                .swipeActions { Button("取消收藏", role: .destructive) { store.removeFavorite(place.id) } }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle("收藏与路线")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .confirmationDialog("删除这条路线？", isPresented: Binding(get: { deletingRoute != nil }, set: { if !$0 { deletingRoute = nil } }),
                                titleVisibility: .visible, presenting: deletingRoute) { route in
                Button("删除路线", role: .destructive) { store.removeRoute(route.id) }
            } message: { _ in
                Text("已关联的任务仍可打开目的地。")
            }
            .atlasStorageError(store)
        }
    }
}

struct AtlasFootprintsSheet: View {
    @ObservedObject var store: AtlasStore
    let place: AtlasPlace
    let onPlace: (AtlasPlace) -> Void
    let onTrail: (AtlasTrail) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var deletingTrail: AtlasTrail?
    @State private var recentlyCheckedIn = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        recentlyCheckedIn = store.recordVisit(to: place)
                    } label: {
                        AtlasListRow(title: recentlyCheckedIn ? "已记录到访" : "记录到访", subtitle: place.name,
                                     symbol: recentlyCheckedIn ? "checkmark.circle.fill" : "mappin.and.ellipse", showsChevron: false)
                    }
                    .disabled(recentlyCheckedIn)
                    if let trail = store.activeTrail {
                        HStack {
                            Image(systemName: store.isRecording ? "record.circle" : "pause.circle")
                                .foregroundStyle(AppTheme.terracotta)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(store.isRecording ? "正在记录轨迹" : "轨迹已暂停").font(.subheadline.weight(.semibold))
                                Text(trail.lastPoint == nil ? "等待可用定位" : trail.metrics).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Button(store.isRecording ? "暂停" : "继续记录", systemImage: store.isRecording ? "pause.fill" : "play.fill") {
                            if store.isRecording { store.pauseTrail() } else { store.startTrail() }
                        }
                        Button(trail.lastPoint == nil ? "结束记录" : "结束并保存", systemImage: "stop.circle") { store.finishTrail() }
                    } else {
                        Button("开始记录轨迹", systemImage: "record.circle") { store.startTrail() }
                    }
                } footer: { Text("轨迹在 Venus 前台记录，退到后台后暂停。") }

                if !store.visits.isEmpty {
                    Section("到访") {
                        ForEach(store.visits) { visit in
                            Button { onPlace(visit.place) } label: {
                                AtlasListRow(title: visit.place.name, subtitle: visit.visitedAt.formatted(date: .abbreviated, time: .shortened),
                                             symbol: "mappin.circle")
                            }
                            .swipeActions { Button("删除", role: .destructive) { store.removeVisit(visit.id) } }
                        }
                    }
                }
                if !store.trails.isEmpty {
                    Section("轨迹") {
                        ForEach(store.trails) { trail in
                            Button { onTrail(trail) } label: {
                                AtlasListRow(title: trail.startedAt.formatted(date: .abbreviated, time: .shortened),
                                             subtitle: trail.metrics, symbol: "shoeprints.fill")
                            }
                            .swipeActions(allowsFullSwipe: false) {
                                Button("删除", role: .destructive) { deletingTrail = trail }
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle("足迹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .confirmationDialog("删除这条轨迹？", isPresented: Binding(get: { deletingTrail != nil }, set: { if !$0 { deletingTrail = nil } }),
                                titleVisibility: .visible, presenting: deletingTrail) { trail in
                Button("删除轨迹", role: .destructive) { store.removeTrail(trail.id) }
            }
            .atlasStorageError(store)
        }
    }
}

struct AtlasWeatherSheet: View {
    let place: AtlasPlace
    let weather: AtlasWeather?
    let errorMessage: String?
    let onRetry: () -> Void
    let onClouds: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .largeTitle) private var temperatureSize = 46.0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(place.name).font(.title2.weight(.bold))
                        Text(place.subtitle).font(.footnote).foregroundStyle(AppTheme.ink.opacity(0.68))
                        if let current = weather?.current {
                            HStack(spacing: 12) {
                                Image(systemName: current.condition.symbol).font(.title).foregroundStyle(AppTheme.pine)
                                Text(AtlasWeather.number(current.temperature2m, unit: "°")).font(.system(size: temperatureSize, weight: .light))
                                Text(current.condition.title).font(.subheadline.weight(.semibold))
                            }
                            if let weather {
                                Text("\(weather.localTime) · \(weather.source.timeReference)")
                                    .font(.caption).foregroundStyle(AppTheme.ink.opacity(0.68))
                            }
                        } else if errorMessage == nil {
                            ProgressView("正在获取天气").padding(.vertical, 8)
                        }
                        if let errorMessage {
                            Label(errorMessage, systemImage: "wifi.slash")
                                .font(.footnote).foregroundStyle(AppTheme.ink.opacity(0.68))
                            if weather != nil {
                                Text("当前显示上次获取的数据。").font(.caption).foregroundStyle(AppTheme.ink.opacity(0.68))
                            }
                            Button("重试", systemImage: "arrow.clockwise", action: onRetry)
                                .font(.subheadline.weight(.semibold))
                        }
                        Button("查看天气云图", systemImage: "cloud", action: onClouds)
                            .font(.subheadline.weight(.semibold)).buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .surfaceCard()

                    if let days = weather?.daily?.days, !days.isEmpty { forecast(days) }
                    geography
                    if let source = weather?.source {
                        VStack(alignment: .leading, spacing: 5) {
                            Link("天气数据由 \(source.name) 提供", destination: source.attribution)
                            if source == .metNorway {
                                Text("预报由时段数据汇总，风速已换算单位。")
                                    .foregroundStyle(AppTheme.ink.opacity(0.68))
                            }
                            Link("CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                        }
                        .font(.footnote).padding(.horizontal, 4)
                    }
                }
                .padding(16)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle("天气与地理信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("刷新", systemImage: "arrow.clockwise", action: onRetry).labelStyle(.iconOnly)
                }
            }
        }
    }

    private func forecast(_ days: [AtlasWeather.Day]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("未来天气").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(days) { day in
                Divider()
                HStack(spacing: 8) {
                    Text(String(day.id.suffix(5)).replacingOccurrences(of: "-", with: "/"))
                        .font(.subheadline.monospacedDigit())
                    Image(systemName: day.condition.symbol).foregroundStyle(AppTheme.pine)
                        .accessibilityLabel(day.condition.title)
                    Spacer(minLength: 4)
                    if let rain = day.rainChance {
                        Text("降水 \(AtlasWeather.number(rain, unit: "%"))")
                            .font(.caption2).foregroundStyle(AppTheme.pineDark)
                    }
                    Text("\(AtlasWeather.number(day.low, unit: "°")) / \(AtlasWeather.number(day.high, unit: "°"))")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                }
            }
        }
        .surfaceCard()
    }

    private var geography: some View {
        let current = weather?.current
        return VStack(alignment: .leading, spacing: 10) {
            Text("地理信息").font(.headline).accessibilityAddTraits(.isHeader)
            LabeledContent("经纬度", value: place.coordinate.label).textSelection(.enabled)
            LabeledContent("地形海拔", value: AtlasWeather.number(weather?.elevation, unit: " m"))
            LabeledContent("地面气压", value: AtlasWeather.number(current?.surfacePressure, unit: " hPa", precision: 1))
            LabeledContent("海平面气压", value: AtlasWeather.number(current?.pressureMsl, unit: " hPa", precision: 1))
            LabeledContent("云量", value: AtlasWeather.number(current?.cloudCover, unit: "%"))
            LabeledContent("相对湿度", value: AtlasWeather.number(current?.relativeHumidity2m, unit: "%"))
            LabeledContent("风速", value: AtlasWeather.number(current?.windSpeed10m, unit: " km/h", precision: 1))
            Text("海拔取自地形模型，气压为天气模型估算。")
                .font(.caption).foregroundStyle(AppTheme.ink.opacity(0.68))
        }
        .font(.subheadline)
        .surfaceCard()
    }
}

struct AtlasListRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    var showsChevron = true
    var titleHighlights: [NSValue] = []
    var subtitleHighlights: [NSValue] = []

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.pine)
                .frame(width: 36, height: 36)
                .background(AppTheme.sage, in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                highlighted(title, ranges: titleHighlights).font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                if !subtitle.isEmpty {
                    highlighted(subtitle, ranges: subtitleHighlights).font(.caption).foregroundStyle(AppTheme.ink.opacity(0.68)).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if showsChevron { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(AppTheme.pine) }
        }
        .frame(minHeight: 44)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func highlighted(_ value: String, ranges: [NSValue]) -> Text {
        guard !ranges.isEmpty else { return Text(value) }
        var attributed = AttributedString(value)
        for range in ranges {
            guard let match = Range(range.rangeValue, in: value),
                  let start = AttributedString.Index(match.lowerBound, within: attributed),
                  let end = AttributedString.Index(match.upperBound, within: attributed) else { continue }
            attributed[start..<end].foregroundColor = AppTheme.pineDark
            attributed[start..<end].backgroundColor = AppTheme.sage
        }
        return Text(attributed)
    }
}

extension View {
    func atlasStorageError(_ store: AtlasStore) -> some View {
        alert("四隅", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("好") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}
