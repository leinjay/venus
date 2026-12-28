import SwiftUI

struct AtlasView: View {
    private enum Panel: Identifiable {
        case library, weather, footprints, planner, route(AtlasRoute), trip, task(AtlasTaskTarget)

        var id: String {
            switch self {
            case .library: return "library"
            case .weather: return "weather"
            case .footprints: return "footprints"
            case .planner: return "planner"
            case .route: return "route"
            case .trip: return "trip"
            case .task: return "task"
            }
        }
    }

    private struct Request: Equatable {
        let point: AtlasCoordinate
        let refresh: Int
    }

    private struct DirectionsRequest: Equatable {
        let origin: AtlasCoordinate
        let stops: [AtlasPlace]
        let mode: AtlasTransit
    }

    private enum Preview {
        case ready([AtlasRoute]), nearby, failed(String, needsKey: Bool)
    }

    private enum NavigationCamera { case following, overview, exploring }

    let isSelected: Bool
    @ObservedObject var store: AtlasStore
    @ObservedObject var tasks: TaskStore
    @EnvironmentObject private var navigation: AppNavigation
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var planner = AtlasPlanner()
    @StateObject private var guidance = AtlasGuidance()
    @State private var place = AtlasPlace.initial
    @State private var placeIsCurrentLocation = false
    @State private var isSearching = false
    @State private var searchesForDestination = false
    @State private var mapCenter = AtlasPlace.initial.coordinate
    @State private var focus = AtlasMapFocus(position: .point(AtlasPlace.initial.coordinate, distance: 7_500))
    @State private var layer = AtlasMapLayer.standard
    @State private var routeOnMap: AtlasRoute?
    @State private var trailOnMap: AtlasTrail?
    @State private var panel: Panel?
    @State private var nextPanel: Panel?
    @State private var openTaskAfterDismiss: UUID?
    @State private var openModelsAfterDismiss = false
    @State private var weather: AtlasWeather?
    @State private var weatherAt: AtlasCoordinate?
    @State private var weatherUpdated = Date.distantPast
    @State private var weatherRefresh = 0
    @State private var weatherError: String?
    @State private var cloud: AtlasCloudFrame?
    @State private var cloudRefresh = 0
    @State private var cloudFailed = false
    @State private var directionsStops: [AtlasPlace]?
    @State private var origin: AtlasCoordinate?
    @State private var mode = AtlasTransit.driving
    @State private var preview: Preview?
    @State private var selectedRouteID: UUID?
    @State private var previewRequest: DirectionsRequest?
    @State private var navigationCamera = NavigationCamera.following
    @State private var showCamera = false
    @State private var showDriveDemo = false
    @ObservedObject private var cityDownloads = AtlasStreetDownloads.shared
    @AppStorage(AtlasStreetDownloads.preference) private var automaticAreas = true
    @State private var neighborhood: AtlasStreetMap.Area?
    @State private var completedStreetRequest: String?
    @State private var streetReady = false
    @State private var streetFailed = false
    @State private var expiredPose: Date?
    @AppStorage("atlas.navigation.city") private var cityEnabled = true
    @AppStorage("atlas.navigation.3d") private var use3D = true
    @AppStorage("atlas.navigation.lighting") private var lighting = AtlasDriveSkin.Mode.automatic
    @AppStorage("atlas.navigation.weatherSkin") private var weatherSkin = true
    @AppStorage("atlas.navigation.festivals") private var festivalSkin = true
    @State private var automaticSkin = AtlasDriveSkin.resolve(at: .now)
    @State private var observation: AtlasDriveObservation?
    @State private var lastWeatherAttempt: Date?
    @State private var driveWeatherSource: AtlasWeather.Source?
    @AppStorage(AtlasRoutingSettings.trafficKey) private var refreshTraffic = true
    @AppStorage(AtlasRoutingSettings.lanesKey) private var showsLanes = true
    @State private var laneMatch: (AtlasLaneGuidance.Query, AtlasLaneDiagram)?
    @State private var dockHeight: CGFloat = 0
    @State private var bannerHeight: CGFloat = 90
    @State private var confirmingExit = false
    @State private var canOpenAmap = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .title) private var turnIconSize = 43.0

    private var currentWeather: AtlasWeather? { weatherAt == place.coordinate ? weather : nil }
    private var isActive: Bool { isSelected && scenePhase == .active }
    private var cameraIsActive: Bool {
        showCamera && guidance.canUseCamera && !guidance.arrived && isSelected && scenePhase != .background
    }
    private var weatherRequest: Request? { isActive && guidance.route == nil ? Request(point: place.coordinate, refresh: weatherRefresh) : nil }
    private var cloudRequest: Request? {
        isActive && layer == .clouds ? Request(point: place.coordinate, refresh: cloudRefresh) : nil
    }
    private var directionsRequest: DirectionsRequest? {
        guard isActive, guidance.route == nil, let origin, let directionsStops else { return nil }
        return DirectionsRequest(origin: origin, stops: directionsStops, mode: mode)
    }
    private var displayedRoute: AtlasRoute? {
        if let route = guidance.route { return route }
        return directionsStops == nil ? routeOnMap : previewRoute
    }
    private var currentPreview: Preview? {
        if let previewRequest, previewRequest == directionsRequest { return preview }
        return nil
    }
    private enum SkinUpdates { case disabled, clock, localWeather }
    private var skinUpdates: SkinUpdates {
        guard isActive, use3D, guidance.route?.mode == .driving, !guidance.arrived, !showCamera else { return .disabled }
        return weatherSkin && store.isNavigating && store.navigationFix != nil ? .localWeather : .clock
    }
    private var driveSkin: AtlasDriveSkin {
        automaticSkin.applying(mode: lighting, weather: weatherSkin, festivals: festivalSkin)
    }
    private var driveScheme: ColorScheme? {
        guard isSelected, guidance.route?.mode == .driving, use3D, !showCamera else { return nil }
        return driveSkin.isNight ? .dark : .light
    }
    private var laneQuery: AtlasLaneGuidance.Query? {
        guard showsLanes, isActive, navigationCamera == .following, !showCamera,
              let junction = guidance.laneJunction else { return nil }
        return AtlasLaneGuidance.Query(junction: junction, datum: AtlasMaps.mainlandDatum)
    }
    private var previewRoutes: [AtlasRoute] {
        if case .ready(let routes) = currentPreview { return routes }
        return []
    }
    private var previewRoute: AtlasRoute? {
        previewRoutes.first { $0.id == selectedRouteID } ?? previewRoutes.first
    }
    private var planning: Bool { directionsStops != nil && guidance.route == nil && !isSearching }
    private var driving3D: Bool {
        guidance.route?.mode == .driving && use3D && !showCamera && navigationCamera == .following
    }
    private var streetEligible: Bool {
        guard driving3D, isActive, cityEnabled, !streetFailed, store.isNavigating,
              let fix = store.navigationFix, let pose = guidance.pose,
              pose.timestamp != expiredPose, abs(pose.timestamp.timeIntervalSinceNow) < 16,
              fix.timestamp == pose.timestamp, guidance.canRenderStreet else { return false }
        return true
    }
    private var streetRequest: String {
        guard let query = streetQuery else { return "" }
        return query.key + "/\(cityDownloads.generation)/\(automaticAreas)"
    }
    private var streetQuery: AtlasStreetMap.Query? {
        guard streetEligible, let pose = guidance.pose else { return nil }
        return AtlasStreetMap.Query(coordinate: pose.coordinate, datum: AtlasMaps.mainlandDatum)
    }
    private var streetArea: AtlasStreetMap.Area? {
        guard let query = streetQuery else { return nil }
        if let neighborhood, !neighborhood.features.isEmpty,
           query.shifted == neighborhood.query.shifted,
           abs(query.x - neighborhood.query.x) <= 1, abs(query.y - neighborhood.query.y) <= 1 {
            return neighborhood
        }
        // Keep the same live camera and HUD while the verified city data loads.
        // Once loading finishes, a missing map still falls back to MapKit.
        guard automaticAreas, completedStreetRequest != streetRequest else { return nil }
        return .routeOnly(query)
    }
    private var streetVisible: Bool { streetReady && streetArea != nil }

    @ViewBuilder private var streetOverlay: some View {
        if let area = streetArea,
           let source = AtlasStreetScene.live(guidance, skin: driveSkin, area: area, showsLanes: showsLanes,
               diagram: laneMatch.flatMap { $0.0 == laneQuery ? $0.1 : nil },
               speed: store.navigationFix?.speed ?? -1, symbol: guidanceSymbol) {
            AtlasStreetScene(source: source, onReady: { streetReady = true }, onFailure: { streetFailed = true })
                .ignoresSafeArea()
                .opacity(streetReady ? 1 : 0.01)
                .allowsHitTesting(streetReady)
                .onTapGesture { panel = .trip }
                .simultaneousGesture(DragGesture(minimumDistance: 28).onEnded { _ in showNavigationOverview() })
                .task(id: guidance.pose?.timestamp) {
                    guard let stamp = guidance.pose?.timestamp else { return }
                    try? await Task.sleep(for: .seconds(max(0, 16 + stamp.timeIntervalSinceNow)))
                    if !Task.isCancelled { expiredPose = stamp }
                }
                .task {
                    try? await Task.sleep(for: .seconds(12))
                    if !Task.isCancelled && !streetReady { streetFailed = true }
                }
        }
    }

    private var taskTarget: AtlasTaskTarget {
        if let route = routeOnMap, let destination = route.stops.last, place.isSamePlace(as: destination) {
            return AtlasTaskTarget(place: destination, route: route)
        }
        return AtlasTaskTarget(place: place)
    }

    private var mapContent: some View {
        GeometryReader { geometry in
            ZStack {
                mapCanvas(bottom: geometry.safeAreaInsets.bottom + dockHeight + 12,
                          top: guidance.route == nil && !planning ? 100 : geometry.safeAreaInsets.top + bannerHeight + 8)
                    .ignoresSafeArea()
                if driving3D && !streetVisible {
                    AtlasDriveSky(skin: driveSkin)
                        .frame(height: min(360, geometry.size.height * 0.45))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .ignoresSafeArea()
                }
                streetOverlay
                if cameraIsActive {
                    AtlasCameraNavigation(location: store.navigationFix, route: guidance.cameraRoute)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                VStack(spacing: 8) {
                    if guidance.route != nil {
                        if !streetVisible {
                            maneuverBanner
                                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { bannerHeight = $0 }
                        }
                    } else if planning {
                        directionsHeader
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { bannerHeight = $0 }
                    } else {
                        searchBar
                        if layer == .clouds && !isSearching { cloudStatus.frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    if guidance.route != nil && !cameraIsActive && !guidance.arrived && !streetVisible {
                        navigationReadouts
                    } else { Spacer(minLength: 0) }
                    if planning && !previewRoutes.isEmpty && geometry.size.height >= 470 {
                        HStack {
                            Spacer()
                            tool("全览候选路线", symbol: "scope") { fitPreview() }
                        }
                    } else if guidance.route == nil && !isSearching && !planning {
                        if geometry.size.height >= 570 {
                            VStack(spacing: 7) { floatingTools }
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        } else {
                            ScrollView(.horizontal) { HStack(spacing: 7) { floatingTools }.padding(2) }
                                .scrollIndicators(.hidden)
                        }
                    }
                    Group {
                        if isSearching { Color.clear.frame(height: 0).allowsHitTesting(false) }
                        else if guidance.route != nil { guidanceDock }
                        else if directionsStops != nil { directionsDock }
                        else { placeDock }
                    }
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { dockHeight = $0 }
                }
                .padding(.horizontal, guidance.route == nil && !planning ? 14 : 10)
                .padding(.vertical, 6)
                .frame(maxWidth: 720)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var navigationContent: some View {
        mapContent
        .safeAreaInset(edge: .top, spacing: 0) {
            if guidance.route == nil && !planning && !isSearching {
                TabHeader(tab: .atlas) {
                    Button { panel = .library } label: { TabActionIcon(symbol: "bookmark") }
                        .accessibilityLabel("收藏与路线")
                    Button { panel = .planner } label: { TabActionIcon(symbol: "sparkles") }
                        .accessibilityLabel("AI 地图助手")
                }
            }
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .toolbar(guidance.route == nil && directionsStops == nil ? .visible : .hidden, for: .tabBar)
        .toolbarBackground(.hidden, for: .tabBar)
        .fullScreenCover(isPresented: $showDriveDemo) { AtlasStreetDemo() }
        .onChange(of: streetArea != nil) { _, available in if !available { streetReady = false } }
        .task(id: store.isNavigating ? guidance.trafficSession : nil) {
            guard store.isNavigating, let session = guidance.trafficSession else { return }
            while !Task.isCancelled && session == guidance.trafficSession && store.isNavigating {
                guidance.checkTraffic(enabled: refreshTraffic)
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .onChange(of: refreshTraffic) { _, enabled in
            if !enabled { guidance.suspendTraffic() }
        }
        .task(id: streetRequest) {
            let request = streetRequest
            guard let query = streetQuery else {
                neighborhood = nil
                completedStreetRequest = nil
                return
            }
            let urls = await cityDownloads.packages(for: query, download: automaticAreas) { partial in
                let area = await AtlasStreetMap.shared.area(for: query, files: partial)
                if !Task.isCancelled, let area, !area.features.isEmpty { neighborhood = area }
            }
            guard !Task.isCancelled else { return }
            let result = await AtlasStreetMap.shared.area(for: query, files: urls)
            guard !Task.isCancelled else { return }
            neighborhood = result
            completedStreetRequest = request
        }
        .onChange(of: use3D) { _, _ in streetFailed = false }
        .onChange(of: cityEnabled) { _, _ in streetFailed = false }
    }

    private var loadedContent: some View {
        navigationContent
        .sheet(item: $panel, onDismiss: finishPresentation, content: sheet)
        .task(id: skinUpdates) { await updateDriveSkin(skinUpdates) }
        .task(id: weatherRequest) { if let request = weatherRequest { await loadWeather(request) } }
        .task(id: cloudRequest) { if let request = cloudRequest { await loadCloud(request) } }
        .task(id: directionsRequest) { if let request = directionsRequest { await planDirections(request) } }
        .task(id: laneQuery) {
            guard let query = laneQuery else { laneMatch = nil; return }
            let diagram = await AtlasLaneGuidance.shared.diagram(for: query)
            if !Task.isCancelled { laneMatch = diagram.map { (query, $0) } }
        }
    }

    var body: some View {
        loadedContent
        .onChange(of: navigation.requestedMapLink, initial: true) { _, link in
            if link != nil { openRequestedPlace() }
        }
        .onChange(of: store.locationFix?.id) { _, _ in
            guard let fix = store.locationFix else { return }
            if case .planner? = panel { return }
            if directionsStops != nil {
                origin = fix.coordinate
            } else {
                if routeOnMap == nil && trailOnMap == nil {
                    place = AtlasPlace(name: "当前位置", coordinate: fix.coordinate)
                    placeIsCurrentLocation = true
                }
                focus = layer == .clouds ? AtlasMapFocus(position: .point(fix.coordinate, distance: 1_700_000)) :
                    AtlasMapFocus(position: .userLocation)
            }
        }
        .onChange(of: isActive && store.isNavigating && !guidance.arrived) { _, navigating in
            UIApplication.shared.isIdleTimerDisabled = navigating
        }
        .onChange(of: guidance.canUseCamera) { _, available in if !available { showCamera = false } }
        .onChange(of: guidance.arrived) { _, arrived in if arrived { store.stopNavigation() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, isSelected, guidance.route != nil, !guidance.arrived { store.startNavigation(guidance) }
        }
        .onChange(of: isSelected) { _, selected in
            if !selected { isSearching = false; stopGuidance() }
        }
        .onChange(of: isSearching) { _, active in if !active { searchesForDestination = false } }
        .onChange(of: panel?.id) { _, id in if id != nil { isSearching = false } }
        .alert("四隅", isPresented: Binding(get: { store.error != nil && panel == nil }, set: { if !$0 { store.error = nil } })) {
            Button("好") { store.error = nil }
        } message: { Text(store.error ?? "") }
        .alert("结束本次导航？", isPresented: $confirmingExit) {
            Button("继续导航", role: .cancel) {}
            Button("结束导航", role: .destructive, action: stopGuidance)
        }
        .preference(key: AtlasDriveAppearance.self, value: driveScheme)
    }

    private func openRequestedPlace() {
        guard let (request, preview) = navigation.consumeMapRequest() else { return }
        if let route = preview ?? store.routes.first(where: { $0.id == request.routeID }) { show(route) }
        else if request.atlasPlace.coordinate.isValid { select(request.atlasPlace) }
    }

    private func mapCanvas(bottom: CGFloat, top: CGFloat = 0, providesLocation: Bool = true) -> some View {
        let ground: AtlasLaneGround?
        if use3D, let (query, diagram) = laneMatch, !diagram.carriageway.isEmpty, query == laneQuery,
           guidance.junction != nil, let datum = AtlasMaps.mainlandDatum {
            ground = AtlasLaneGround(diagram: diagram, datum: datum)
        } else { ground = nil }
        return AtlasMap(focus: focus, layer: layer, cloud: layer == .clouds ? cloud : nil,
                 markers: markers, lines: lines, showsUserLocation: store.showsUserLocation && isSelected, bottomInset: bottom,
                 topInset: top, navigationFrame: isActive && !streetVisible ? guidance.pose.map {
                     AtlasNavigationMapCamera.Frame(pose: $0, distance: driving3D ? guidance.cameraDistance * 0.64 : guidance.cameraDistance,
                                                    pitch: use3D && !showCamera ? guidance.cameraPitch : 0,
                                                    driving: guidance.route?.mode == .driving,
                                                    skin: driving3D ? driveSkin : nil)
                 } : nil,
                 showsTerrain: !streetVisible && guidance.route != nil && use3D && !showCamera && navigationCamera != .overview,
                 drivingMap: guidance.route?.mode == .driving,
                 showsTraffic: (planning && mode == .driving) ||
                    (guidance.route?.mode == .driving && (!use3D || navigationCamera != .following)),
                 laneGround: ground,
                 onChooseRoute: { selectedRouteID = $0 },
                 onLocation: { if providesLocation { store.updateMapLocation($0) } },
                 onDrop: { if guidance.route == nil { isSearching = false; drop($0) } },
                 onSelect: { if guidance.route == nil && directionsStops == nil { isSearching = false; select($0, keepOverlays: true) } },
                 onMove: { mapCenter = $0 },
                 onGesture: {
                     if isSearching { isSearching = false }
                     if guidance.route != nil && !cameraIsActive && navigationCamera != .exploring {
                         navigationCamera = .exploring
                         focus = AtlasMapFocus(position: .browsing)
                     }
                 })
    }

    private var searchBar: some View {
        AtlasSearchDropdown(near: mapCenter, title: searchesForDestination ? "选择目的地" : "搜索地点",
                            isSearching: $isSearching) { match in
            let plansRoute = searchesForDestination
            searchesForDestination = false
            select(match)
            if plansRoute { beginDirections(to: [match], mode: mode) }
        }
    }

    private func chooseDestination() {
        searchesForDestination = true
        isSearching = true
    }

    @ViewBuilder private var floatingTools: some View {
        Button { showDriveDemo = true } label: {
            VStack(spacing: 0) {
                Text("3D").font(.system(size: 17, weight: .heavy, design: .rounded))
                Text("模拟").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(.white).frame(width: 44, height: 44)
            .background(LinearGradient(colors: [AppTheme.pine, AppTheme.pineDark], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("3D 模拟驾驶")
        tool("天气与地理信息", symbol: currentWeather?.current.condition.symbol ?? "cloud") { panel = .weather }
        tool("足迹", symbol: store.isRecording ? "record.circle" : "shoeprints.fill") { panel = .footprints }
        Menu {
            ForEach(AtlasMapLayer.allCases, id: \.self) { option in
                Button { setLayer(option) } label: { Label(option.title, systemImage: layer == option ? "checkmark" : option.symbol) }
            }
            Divider()
            Button("选取地图中心", systemImage: "scope") { drop(mapCenter) }
        } label: {
            mapControl(layer == .clouds ? "cloud.fill" : "square.3.layers.3d")
        }
        .accessibilityLabel("地图图层")
        .accessibilityValue(layer.title)
        Button { store.locate() } label: {
            if store.isLocating {
                ProgressView().frame(width: 44, height: 44).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            } else {
                mapControl("location.fill")
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("定位到当前位置")
        .disabled(store.isLocating)
    }

    private func tool(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { mapControl(symbol) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
    }

    private var markers: [AtlasMapMarker] {
        var markers: [AtlasMapMarker] = []
        if let route = displayedRoute {
            for (index, stop) in route.stops.enumerated() where !markers.contains(where: { $0.place.id == stop.id }) {
                if index == 0 && (guidance.route != nil || directionsStops != nil) { continue }
                if guidance.route != nil || directionsStops != nil {
                    markers.append(.init(place: stop, kind: index == route.stops.count - 1 ? .destination : .stop(index)))
                } else {
                    markers.append(AtlasMapMarker(place: stop, kind: .stop(index + 1)))
                }
            }
        }
        if guidance.route != nil { return markers }
        if let stops = directionsStops {
            if displayedRoute == nil, let destination = stops.last { markers.append(.init(place: destination, kind: .destination)) }
            if let origin, let start = previewRoute?.stops.first {
                markers.append(.init(place: AtlasPlace(id: start.id, name: "我的位置", coordinate: origin), kind: .origin))
            }
            return markers
        }
        if let trail = trailOnMap {
            if let start = trail.segments.first?.first {
                markers.append(.init(place: AtlasPlace(id: trail.id, name: "轨迹起点", coordinate: start.coordinate), kind: .trailStart))
            }
            if let end = trail.lastPoint, end.coordinate != trail.segments.first?.first?.coordinate {
                markers.append(.init(place: AtlasPlace(id: trail.id, name: "轨迹终点", coordinate: end.coordinate), kind: .trailEnd))
            }
        }
        if !placeIsCurrentLocation && !markers.contains(where: { $0.place.isSamePlace(as: place) }) {
            markers.append(AtlasMapMarker(place: place, kind: .selected))
        }
        for favorite in store.favorites where !markers.contains(where: { $0.place.isSamePlace(as: favorite) }) {
            if placeIsCurrentLocation && favorite.coordinate.distance(to: place.coordinate) < 30 { continue }
            markers.append(AtlasMapMarker(place: favorite, kind: .favorite))
        }
        return markers
    }

    private var lines: [AtlasMapLine] {
        let trailLines = (trailOnMap ?? store.activeTrail)?.lines.map { AtlasMapLine(points: $0, style: .trail) } ?? []
        guard let route = displayedRoute else { return trailLines }
        let isGuiding = guidance.route != nil
        if !isGuiding, directionsStops != nil, route.mode != .transit {
            let others = previewRoutes.filter { $0.id != route.id }.flatMap { alternative in
                alternative.legs.compactMap { $0 }.map {
                    AtlasMapLine(points: $0.points, style: .alternative, routeID: alternative.id)
                }
            }
            let hasTraffic = !route.trafficSections.isEmpty
            return others + route.legs.compactMap { $0 }.map { leg in
                let missing: [AtlasRoute.Leg.TrafficSection] = hasTraffic ? [.init(status: .unknown, distance: leg.distance)] : []
                return AtlasMapLine(points: leg.points, style: .preview, routeID: route.id, traffic: leg.traffic ?? missing)
            }
        }
        let remaining: AtlasMapLine.Style = driving3D ? .drive(driveSkin) : .remaining
        let routeLines = route.legs.enumerated().flatMap { index, value -> [AtlasMapLine] in
            guard let leg = value else { return [] }
            if let stages = leg.transitStages {
                return stages.map {
                    AtlasMapLine(points: $0.points, style: isGuiding ? .context : $0.kind == .walking ? .transitWalk : .route)
                }
            }
            let upcoming = isGuiding && index > guidance.activeLegIndex
            let style: AtlasMapLine.Style = isGuiding ? (upcoming ? remaining : .context) : .route
            return [AtlasMapLine(points: leg.points, style: style, traffic: upcoming ? guidance.traffic(for: index) : [])]
        }
        guard isGuiding else { return trailLines + routeLines }
        guard !guidance.arrived else { return routeLines }
        let style: AtlasMapLine.Style = guidance.transit?.stage.kind == .walking ? .remainingWalk : remaining
        let turn = guidance.turnLine
        return routeLines + [AtlasMapLine(points: guidance.activeLine, style: style, startOffset: guidance.activeLineOffset,
                                        traffic: guidance.traffic(for: guidance.activeLegIndex))] +
            (turn.count > 1 ? [AtlasMapLine(points: turn, style: .turn)] : [])
    }

    private func mapControl(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.body.weight(.semibold))
            .foregroundStyle(driveScheme == .dark ? AtlasNavigationStyle.ice : AppTheme.pineDark)
            .frame(width: 44, height: 44)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
    }

    private var cloudStatus: some View {
        HStack(spacing: 8) {
            if let cloud {
                Link(destination: cloud.source) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(cloud.product.name, systemImage: "satellite").font(.caption.weight(.bold))
                        Text("\(cloud.timeLabel) · NASA GIBS").font(.caption2).foregroundStyle(AppTheme.ink.opacity(0.7))
                    }
                }
                .buttonStyle(.plain)
            } else {
                if !cloudFailed { ProgressView().controlSize(.small) }
                Text(cloudFailed ? "云图暂不可用" : "正在获取天气云图").font(.caption)
            }
            Button { cloudRefresh += 1 } label: {
                Image(systemName: "arrow.clockwise").font(.subheadline.weight(.medium)).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("刷新云图")
        }
        .padding(.leading, 10)
        .padding(.trailing, 2)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
    }

    private var placeDock: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let route = routeOnMap {
                HStack {
                    Button { panel = .route(route) } label: {
                        Label(route.title, systemImage: route.mode.symbol).font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    Spacer()
                    Button { routeOnMap = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("收起路线")
                }
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(place.name).font(.headline).lineLimit(1)
                    Text(trailOnMap?.metrics ?? (placeIsCurrentLocation ? "地图实时定位" : place.subtitle))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                let favorite = store.favorite(for: place) != nil
                Button { store.toggleFavorite(place) } label: {
                    Image(systemName: favorite ? "star.fill" : "star")
                        .foregroundStyle(favorite ? AppTheme.amber : AppTheme.pineDark)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(favorite ? "取消收藏" : "收藏地点")
                Menu {
                    Button("关联任务", systemImage: "checklist") { panel = .task(taskTarget) }
                    Button("查看天气与地理信息", systemImage: "cloud") { panel = .weather }
                    if trailOnMap != nil {
                        Button("收起轨迹", systemImage: "xmark") { trailOnMap = nil }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                }
                .accessibilityLabel("地点操作")
                Button {
                    if let route = routeOnMap {
                        beginDirections(to: route.stops, mode: route.mode)
                    } else if placeIsCurrentLocation {
                        chooseDestination()
                    } else {
                        beginDirections(to: [place], mode: mode)
                    }
                } label: {
                    Label(placeIsCurrentLocation && routeOnMap == nil ? "选目的地" : "路线", systemImage: "arrow.turn.up.right")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .foregroundStyle(.white)
                        .background(AppTheme.pineDark, in: Capsule())
                }
            }
        }
        .buttonStyle(.plain)
        .padding(12)
        .foregroundStyle(AppTheme.ink)
        .mapPanel()
    }

    private var directionsHeader: some View {
        AtlasDirectionsHeader(stops: directionsStops ?? [], mode: $mode, compact: verticalSizeClass == .compact,
                              cancel: cancelDirections, changeDestination: chooseDestination, refresh: refreshDirections)
    }

    private var directionsDock: some View {
        VStack(alignment: .leading, spacing: 9) {
            directionsStatus
        }
        .padding(verticalSizeClass == .compact ? 7 : 12)
        .foregroundStyle(.primary)
        .background(Color(uiColor: .systemBackground).opacity(0.96), in: RoundedRectangle(cornerRadius: 22))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 3)
    }

    @ViewBuilder private var directionsStatus: some View {
        switch currentPreview {
        case .ready(let routes):
            if let selected = previewRoute {
                AtlasRouteChoices(routes: routes, selected: selected, compact: verticalSizeClass == .compact,
                                  choose: { selectedRouteID = $0 }, start: { startGuidance(selected) })
            }
        case .nearby:
            HStack {
                Text("你已在目的地附近").font(.subheadline)
                Spacer()
                Button("换个目的地", action: chooseDestination).buttonStyle(.bordered)
            }
        case .failed(let reason, let needsKey):
            VStack(alignment: .leading, spacing: 6) {
                Text(reason).font(.subheadline)
                HStack {
                    Button("换个目的地", action: chooseDestination).buttonStyle(.bordered)
                    if needsKey {
                        Button("配置公交路线服务") {
                            navigation.openAtlasRoutingSettings(onReturn: refreshDirections)
                        }.buttonStyle(.borderedProminent)
                    } else {
                        Button("重试", action: refreshDirections).buttonStyle(.borderedProminent)
                    }
                }
            }
        case nil:
            if origin != nil {
                ProgressView("正在规划路线").frame(maxWidth: .infinity, alignment: .leading)
            } else if store.isLocating {
                ProgressView("正在定位").frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Button("重试定位") { store.locate() }.buttonStyle(.bordered)
            }
        }
    }

    private var maneuverBanner: some View {
        Button { panel = .trip } label: {
            HStack(spacing: 14) {
                Image(systemName: guidanceSymbol)
                    .font(.system(size: min(58, turnIconSize), weight: .bold))
                    .frame(width: min(65, turnIconSize + 10))
                    .foregroundStyle(driving3D ? Color(uiColor: driveSkin.glow) : .white)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    if let transit = guidance.transit, !guidance.arrived {
                        Text("第 \(transit.stageNumber) / \(transit.stageCount) 段")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
                    } else if let distance = guidance.update?.nextDistance, store.isNavigating {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(distance < 1000 ? "\(Int(max(0, distance).rounded()))" :
                                    (distance / 1000).formatted(.number.precision(.fractionLength(0...1))))
                                .font(.largeTitle.weight(.bold)).monospacedDigit()
                            Text(distance < 1000 ? "米" : "公里").font(.headline)
                        }
                    }
                    Text(!store.isNavigating && !guidance.arrived && guidance.transit == nil ?
                         "等待精确定位" : guidance.update?.instruction ?? "正在获取精确定位")
                        .font(.title3.weight(.semibold)).multilineTextAlignment(.leading).lineLimit(3)
                    if let next = guidance.transit?.nextStop, !guidance.arrived {
                        Text("下一站 \(next)").font(.subheadline)
                    } else if let turn = guidance.update?.followingTurn {
                        Label("随后\(turn.prompt)", systemImage: turn.symbol)
                            .font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.85))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.white.opacity(0.75))
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(minHeight: 78).foregroundStyle(.white)
            .background {
                RoundedRectangle(cornerRadius: 15)
                    .fill(LinearGradient(colors: [driving3D ? driveSkin.panel : AtlasNavigationStyle.banner,
                                                  AtlasNavigationStyle.banner], startPoint: .leading, endPoint: .trailing))
            }
            .overlay {
                if driveScheme == .dark {
                    RoundedRectangle(cornerRadius: 15).strokeBorder(Color(uiColor: driveSkin.glow).opacity(0.35), lineWidth: 0.8)
                }
            }
            .shadow(color: .black.opacity(0.20), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开路线步骤")
    }

    private var guidanceSymbol: String {
        if guidance.arrived { return "flag.checkered" }
        if let transit = guidance.transit, transit.stage.kind != .walking { return transit.stage.kind.symbol }
        if guidance.isOnRoute, guidance.update?.nextDistance != nil, let maneuver = guidance.nextManeuver { return maneuver.symbol }
        return "location.north.fill"
    }

    private var speedColors: [Color] {
        guard driving3D else { return [.mint, .cyan, .blue, .mint] }
        let accent = Color(uiColor: driveSkin.glow)
        return [accent, Color(uiColor: driveSkin.guide), .blue, accent]
    }

    private var navigationReadouts: some View {
        GeometryReader { bounds in
            HStack(alignment: .top) {
                TimelineView(.periodic(from: .now, by: 5)) { clock in
                    VStack(alignment: .leading, spacing: 6) {
                        if let fix = store.navigationFix {
                            let stale = clock.date.timeIntervalSince(fix.timestamp) > 18 && fix.speed > 1
                            if fix.horizontalAccuracy > 65 || stale {
                                Label(stale ? "定位待更新" : "GPS 信号弱", systemImage: "location.slash.fill")
                                    .font(.caption.bold()).padding(8)
                                    .background(.regularMaterial, in: Capsule())
                            } else if guidance.route?.mode == .driving || guidance.route?.mode == .cycling,
                                      fix.speed.isFinite, fix.speed >= 0, bounds.size.height > 64 {
                                let speed = Int((fix.speed * 3.6).rounded())
                                VStack(spacing: 0) {
                                    Text("\(speed)").font(.system(size: 24, weight: .semibold, design: .rounded))
                                        .monospacedDigit().minimumScaleFactor(0.7).lineLimit(1)
                                    Text("km/h").font(.caption2.weight(.medium))
                                }
                                .frame(width: 60, height: 60)
                                .foregroundStyle(driveScheme == .dark ? Color.white : AtlasNavigationStyle.blue)
                                .background(driveScheme == .dark ? AtlasNavigationStyle.banner : Color(uiColor: .systemBackground), in: Circle())
                                .overlay {
                                    Circle().trim(from: 0, to: 0.78)
                                        .stroke(AngularGradient(colors: speedColors, center: .center),
                                                style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                        .rotationEffect(.degrees(130))
                                }
                                .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("当前速度每小时 \(speed) 公里")
                            }
                        }
                    }
                }
                .overlay(alignment: .topLeading) {
                    if driving3D && bounds.size.height > 205 && bounds.size.width >= 300 {
                        AtlasDriveBadge(skin: driveSkin).offset(y: 72)
                    }
                }
                Spacer(minLength: 0)
                if navigationCamera == .following, bounds.size.height > 200, bounds.size.width >= 300 {
                    if let (query, diagram) = laneMatch, query == laneQuery {
                        let near = guidance.junction != nil
                        AtlasLanePanel(diagram: diagram, nearTurn: near, showsGround: near && use3D && !diagram.carriageway.isEmpty)
                            .frame(width: min(282, bounds.size.width - 124,
                                              max(near ? 244 : 206, CGFloat(diagram.lanes.count) * 33 + 28)))
                    } else if let junction = guidance.junction {
                        AtlasJunctionPreview(junction: junction)
                    }
                }
                if let route = guidance.route, route.mode == .driving, let update = guidance.update, bounds.size.height > 155 {
                    AtlasNavigationTrafficBar(sections: guidance.trafficSections, refreshed: guidance.trafficIsLive, total: route.distance, remaining: update.remainingDistance)
                        .frame(height: min(420, bounds.size.height * 0.9))
                }
            }
        }
        .allowsHitTesting(false)
    }

    // Match the city HUD without placing controls across the car or the road.
    private var cityTools: some View {
        let compact = verticalSizeClass == .compact
        let layout = compact ? AnyLayout(HStackLayout(spacing: 1)) : AnyLayout(VStackLayout(spacing: 1))
        return layout {
            Button { use3D = false; followNavigation() } label: {
                Text("2D").font(.headline.bold()).frame(width: 48, height: 46)
            }.accessibilityLabel("切换到 2D 正北朝上")
            Button { guidance.spoken.toggle() } label: {
                Image(systemName: guidance.spoken ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .frame(width: 48, height: 46)
            }.accessibilityLabel(guidance.spoken ? "静音" : "打开播报")
            Button(action: showNavigationOverview) {
                Image(systemName: "point.bottomleft.forward.to.point.topright.scurvepath")
                    .frame(width: 48, height: 46)
            }.accessibilityLabel("全览")
        }
        .buttonStyle(.plain).foregroundStyle(.white)
        .background(AtlasNavigationStyle.banner.opacity(0.95), in: RoundedRectangle(cornerRadius: 16))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cityStatusTitle: String {
        if !streetEligible { return "待定位匹配" }
        if cityDownloads.busy { return "地图 " + cityDownloads.progress.label }
        if streetQuery == nil || neighborhood?.features.isEmpty != false { return "系统 3D" }
        return "3D 加载中"
    }

    @ViewBuilder private var cityStatus: some View {
        if guidance.route?.mode == .driving, !showCamera, navigationCamera == .following, use3D {
            if cityEnabled && cityDownloads.failure != nil && !cityDownloads.busy && automaticAreas {
                Button("重试下载") { cityDownloads.retry() }
                    .font(.caption.bold()).buttonStyle(.borderedProminent)
            } else if !cityEnabled || streetFailed {
                Button(streetFailed ? "重试 3D" : "城市 3D") {
                    streetFailed = false
                    cityEnabled = true
                }
                .font(.caption.bold()).buttonStyle(.borderedProminent)
            } else {
                Text(cityStatusTitle)
                    .font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(7).background(.regularMaterial, in: Capsule())
            }
        }
    }

    @ViewBuilder private var trafficNotice: some View {
        if !guidance.arrived, store.isNavigating, !guidance.trafficLabel.isEmpty {
            if let offer = guidance.fasterRoute {
                HStack(spacing: 8) {
                    Label("前方严重拥堵", systemImage: "car.2.fill").font(.subheadline.bold())
                    Spacer(minLength: 0)
                    Button("换路省约\(offer.minutes)分钟") {
                        guidance.acceptFasterRoute(at: store.navigationFix)
                        followNavigation()
                    }
                    .buttonStyle(.borderedProminent)
                    Button(action: guidance.declineFasterRoute) {
                        Image(systemName: "xmark").frame(width: 36, height: 44)
                    }.accessibilityLabel("保持原路线")
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                .padding(.horizontal, 10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            } else {
                Text(guidance.trafficLabel)
                    .font(.caption2.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(.regularMaterial, in: Capsule())
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var guidanceDock: some View {
        VStack(spacing: 7) {
            if streetVisible {
                if cityDownloads.busy {
                    HStack(spacing: 6) {
                        ProgressView(value: cityDownloads.progress.fraction)
                            .frame(width: 58).tint(.mint)
                        Text("地图 " + cityDownloads.progress.label).monospacedDigit()
                    }
                    .font(.caption2.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(AtlasNavigationStyle.banner.opacity(0.95), in: Capsule())
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if cityDownloads.failure != nil && automaticAreas {
                    cityStatus.frame(maxWidth: .infinity, alignment: .leading)
                }
                cityTools
            } else if !guidance.arrived {
                HStack(spacing: 8) {
                    cityStatus
                    if cameraIsActive {
                        mapCanvas(bottom: 4, providesLocation: false)
                            .frame(width: 112, height: 82)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    if let transit = guidance.transit {
                        Button(transit.actionTitle, systemImage: transit.stage.kind.symbol) { guidance.advanceTransit() }
                            .buttonStyle(.borderedProminent).tint(AtlasNavigationStyle.blue)
                    }
                    Spacer(minLength: 0)
                    if !cameraIsActive && guidance.transit == nil {
                        Button {
                            use3D.toggle()
                            if use3D && guidance.route?.mode == .driving { cityEnabled = true }
                            followNavigation()
                        } label: {
                            Text(use3D ? "2D" : "3D")
                                .font(.headline.bold()).frame(width: 46, height: 44)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(use3D ? "切换到 2D 正北朝上" : "切换到 3D 行进方向朝上")
                    }
                    tool(guidance.spoken ? "静音" : "打开播报",
                         symbol: guidance.spoken ? "speaker.wave.2.fill" : "speaker.slash.fill") { guidance.spoken.toggle() }
                    if cameraIsActive {
                        tool("返回地图视角", symbol: "map.fill") { showCamera = false; followNavigation() }
                    } else {
                        AtlasNavigationCameraButton(state: cameraControl)
                    }
                }
            }
            trafficNotice
            if let update = guidance.update {
                AtlasTripProgressView(distance: update.remainingDistance, duration: update.remainingTime,
                                      arrived: guidance.arrived, onExit: {
                    if guidance.arrived { stopGuidance() } else { confirmingExit = true }
                }) {
                    Button("路线步骤", systemImage: "list.bullet") { panel = .trip }
                    if !showCamera {
                        Button(use3D ? "切换到 2D 正北朝上" : "切换到 3D 行进方向朝上",
                               systemImage: use3D ? "view.2d" : "view.3d") {
                            use3D.toggle()
                            if use3D && guidance.route?.mode == .driving { cityEnabled = true }
                            followNavigation()
                        }
                    }
                    if guidance.canUseCamera {
                        Button(showCamera ? "返回地图视角" : "相机导航", systemImage: showCamera ? "map" : "camera") {
                            showCamera.toggle()
                            followNavigation()
                        }
                    }
                    if driveScheme != nil {
                        Toggle("城市 3D 跟车", isOn: $cityEnabled)
                        skinMenu
                    }
                    if canOpenAmap, guidance.route?.mode == .driving, !guidance.destinations.isEmpty {
                        Button("用高德地图继续", systemImage: "arrow.up.forward.app") { openAmapNavigation() }
                    }
                }
            }
        }
    }

    private var skinMenu: some View {
        Menu {
            Picker("昼夜模式", selection: $lighting) {
                Text("自动昼夜").tag(AtlasDriveSkin.Mode.automatic)
                Text("固定日间").tag(AtlasDriveSkin.Mode.day)
                Text("固定夜间").tag(AtlasDriveSkin.Mode.night)
            }
            .pickerStyle(.inline)
            Toggle("跟随沿途天气", isOn: $weatherSkin)
            Toggle("节日装饰", isOn: $festivalSkin)
            if weatherSkin, let source = driveWeatherSource {
                Link("天气来源 · \(source.name)", destination: source.attribution)
            }
        } label: {
            Label("3D 皮肤 · \(driveSkin.caption)", systemImage: driveSkin.weatherSymbol)
        }
    }

    private var cameraControl: AtlasNavigationCameraControl {
        AtlasNavigationCameraControl.resolve(isNavigating: guidance.route != nil,
                                              isInOverview: navigationCamera == .overview,
                                              isFollowingUser: navigationCamera == .following,
                                              recenterToFollowMode: followNavigation,
                                              showRouteOverview: guidance.route == nil ? nil : showNavigationOverview)
    }

    private func followNavigation() {
        navigationCamera = .following
        focus = AtlasMapFocus(position: .following)
    }

    private func showNavigationOverview() {
        guard let route = guidance.route else { return }
        navigationCamera = .overview
        focus = AtlasMapFocus(position: .bounds(route.points))
    }

    @ViewBuilder private func sheet(_ panel: Panel) -> some View {
        switch panel {
        case .library:
            AtlasLibrarySheet(store: store, onPlace: { select($0); self.panel = nil }, onRoute: { show($0); self.panel = nil })
        case .weather:
            AtlasWeatherSheet(place: place, weather: currentWeather, errorMessage: weatherError,
                              onRetry: { weatherRefresh += 1 }, onClouds: { setLayer(.clouds); self.panel = nil })
        case .footprints:
            AtlasFootprintsSheet(store: store, place: place, onPlace: { select($0); self.panel = nil },
                                 onTrail: { show($0); self.panel = nil })
        case .planner:
            AtlasPlannerSheet(planner: planner, store: store, place: placeIsCurrentLocation ? nil : place,
                              mapCenter: mapCenter,
                              onRoute: { show($0); self.panel = nil },
                              onPlace: { match in
                                  self.panel = nil
                                  if match.isDeviceLocation {
                                      cancelDirections()
                                      routeOnMap = nil
                                      trailOnMap = nil
                                      placeIsCurrentLocation = true
                                      place = match.place
                                      focus = AtlasMapFocus(position: layer == .clouds ? .point(match.place.coordinate, distance: 1_700_000) : .userLocation)
                                      store.locate()
                                  } else {
                                      select(match.place)
                                  }
                              },
                              onManageModels: {
                                  openModelsAfterDismiss = true
                                  self.panel = nil
                              })
        case .route(let route):
            AtlasRouteSheet(route: route, store: store) {
                guard let destination = route.stops.last else { return }
                nextPanel = .task(AtlasTaskTarget(place: destination, route: route))
                self.panel = nil
            }
        case .trip:
            AtlasTripInstructions(guidance: guidance)
        case .task(let target):
            AtlasTaskSheet(target: target, store: store, tasks: tasks) { id in
                openTaskAfterDismiss = id
                self.panel = nil
            }
        }
    }

    private func finishPresentation() {
        if openModelsAfterDismiss {
            openModelsAfterDismiss = false
            navigation.openModels(onReturn: { panel = .planner })
        }
        if let pending = openTaskAfterDismiss {
            openTaskAfterDismiss = nil
            navigation.openTask(pending)
        }
        if let next = nextPanel {
            nextPanel = nil
            if isSelected { panel = next }
        }
    }

    private func select(_ place: AtlasPlace, keepOverlays: Bool = false) {
        if !keepOverlays { cancelDirections() }
        placeIsCurrentLocation = false
        self.place = store.favorite(for: place) ?? place
        if !keepOverlays {
            routeOnMap = nil
            trailOnMap = nil
        }
        focus = AtlasMapFocus(position: .point(place.coordinate, distance: layer == .clouds ? 1_700_000 : 4_000))
    }

    private func drop(_ point: AtlasCoordinate) {
        select(AtlasPlace(name: "地图落点", coordinate: point))
    }

    private func show(_ route: AtlasRoute) {
        guard let destination = route.stops.last else { return }
        cancelDirections()
        layer = .standard
        routeOnMap = route
        trailOnMap = nil
        placeIsCurrentLocation = false
        place = destination
        focus = AtlasMapFocus(position: .bounds(route.points))
    }

    private func show(_ trail: AtlasTrail) {
        guard let last = trail.lastPoint else { return }
        cancelDirections()
        layer = .standard
        routeOnMap = nil
        trailOnMap = trail
        placeIsCurrentLocation = false
        place = AtlasPlace(name: "轨迹终点", coordinate: last.coordinate)
        focus = AtlasMapFocus(position: .bounds(trail.lines.flatMap { $0 }))
    }

    private func setLayer(_ option: AtlasMapLayer) {
        guard option != layer else { return }
        layer = option
        if option == .clouds {
            focus = AtlasMapFocus(position: .point(place.coordinate, distance: 1_700_000))
        } else if let route = routeOnMap {
            focus = AtlasMapFocus(position: .bounds(route.points))
        } else if let trail = trailOnMap {
            focus = AtlasMapFocus(position: .bounds(trail.lines.flatMap { $0 }))
        } else {
            focus = AtlasMapFocus(position: .point(place.coordinate, distance: 5_000))
        }
    }

    // Poll the clock independently of GPS cadence. Read the live fix from the
    // store on each tick instead of restarting a weather request for each fix.
    @MainActor private func updateDriveSkin(_ updates: SkinUpdates) async {
        guard updates != .disabled else { return }
        while !Task.isCancelled {
            let now = Date()
            let location = updates == .localWeather ? driveWeatherPoint : nil
            let local = observation.flatMap { $0.usable(at: now, near: location) ? $0 : nil }
            let skin = AtlasDriveSkin.resolve(at: now, forecast: local?.forecast)
            if automaticSkin != skin { automaticSkin = skin }
            if driveWeatherSource != local?.source { driveWeatherSource = local?.source }
            if let location, local?.isFresh(at: now, near: location) != true,
               lastWeatherAttempt.map({ !(0..<120).contains(now.timeIntervalSince($0)) }) ?? true {
                lastWeatherAttempt = now
                do {
                    let weather = try await AtlasWeather.fetch(at: location)
                    try Task.checkCancellation()
                    observation = AtlasDriveObservation(point: location, weather: weather, received: .now)
                    continue
                } catch {
                    if Task.isCancelled { lastWeatherAttempt = nil; return }
                    // Retain a nearby recent sample. A weather outage must not interrupt guidance.
                }
            }
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
    }

    private var driveWeatherPoint: AtlasCoordinate? {
        guard let fix = store.navigationFix, (0...100).contains(fix.horizontalAccuracy),
              abs(fix.timestamp.timeIntervalSinceNow) < 180 else { return nil }
        // Round before comparing and sending. The weather services need only the vicinity.
        let point = AtlasCoordinate(.init(latitude: (fix.coordinate.latitude * 100).rounded() / 100,
                                          longitude: (fix.coordinate.longitude * 100).rounded() / 100))
        return point.isValid ? point : nil
    }

    private func loadWeather(_ request: Request) async {
        if request.refresh == 0, weatherAt == request.point, Date().timeIntervalSince(weatherUpdated) < 600 { return }
        weatherError = nil
        do {
            let result = try await AtlasWeather.fetch(at: request.point)
            try Task.checkCancellation()
            guard weatherRequest == request else { return }
            weather = result
            weatherAt = request.point
            weatherUpdated = Date()
        } catch {
            if !Task.isCancelled && weatherRequest == request { weatherError = error.localizedDescription }
        }
    }

    private func loadCloud(_ request: Request) async {
        cloudFailed = false
        if cloud?.product != AtlasCloudFrame.Product.covering(request.point) { cloud = nil }
        do {
            let result = try await AtlasCloudFrame.latest(at: request.point)
            try Task.checkCancellation()
            if cloudRequest == request { cloud = result }
        } catch {
            if !Task.isCancelled && cloudRequest == request { cloudFailed = true }
        }
    }

    private func beginDirections(to stops: [AtlasPlace], mode: AtlasTransit) {
        guard !stops.isEmpty else { return }
        setLayer(.standard)
        self.mode = mode
        directionsStops = stops
        refreshDirections()
    }

    private func refreshDirections() {
        guard directionsStops != nil else { return }
        origin = nil
        preview = nil
        selectedRouteID = nil
        previewRequest = nil
        store.locate()
    }

    private func cancelDirections() {
        directionsStops = nil
        preview = nil
        selectedRouteID = nil
        previewRequest = nil
        origin = nil
    }

    private func planDirections(_ request: DirectionsRequest) async {
        if previewRequest == request { return }
        let origin = AtlasPlace(name: "当前位置", coordinate: request.origin)
        let stops = Array(request.stops.drop(while: { $0.coordinate.distance(to: request.origin) < 30 }))
        guard let destination = stops.last else {
            preview = .nearby
            previewRequest = request
            return
        }
        do {
            let routes = try await AtlasMaps.routes(title: "前往\(destination.name)", mode: request.mode,
                                                    stops: [origin] + stops, requireGuidance: true,
                                                    startsAtUser: true, alternatives: request.mode != .transit)
            try Task.checkCancellation()
            guard directionsRequest == request else { return }
            selectedRouteID = routes.first?.id
            preview = .ready(routes)
            previewRequest = request
            fitPreview()
        } catch {
            guard !Task.isCancelled, directionsRequest == request else { return }
            let needsKey: Bool
            if case .transitNeedsKey? = error as? AtlasRoutingError { needsKey = true }
            else { needsKey = false }
            preview = .failed(error.localizedDescription, needsKey: needsKey)
            previewRequest = request
        }
    }

    private func fitPreview() {
        focus = AtlasMapFocus(position: .bounds(previewRoutes.flatMap(\.points)))
    }

    private func startGuidance(_ route: AtlasRoute) {
        setLayer(.standard)
        followNavigation()
        showCamera = false
        guidance.start(route)
        canOpenAmap = route.mode == .driving && UIApplication.shared.canOpenURL(URL(string: "iosamap://")!)
        store.startNavigation(guidance)
    }

    private func stopGuidance() {
        streetFailed = false
        streetReady = false
        guard let route = guidance.route else { return }
        let end = guidance.pose?.coordinate ?? route.stops.last?.coordinate
        store.stopNavigation()
        guidance.stop()
        observation = nil
        lastWeatherAttempt = nil
        driveWeatherSource = nil
        automaticSkin = .resolve(at: .now)
        showCamera = false
        cancelDirections()
        if let end { focus = AtlasMapFocus(position: .point(end, distance: 1_600)) }
    }

    private func openAmapNavigation() {
        guard let route = guidance.route,
              let url = AtlasAmapRoutes.drivingURL(stops: guidance.destinations, datum: AtlasMaps.mainlandDatum ?? .gps) else { return }
        UIApplication.shared.open(url) { opened in
            guard guidance.route?.id == route.id else { return }
            if opened { stopGuidance(); show(route) }
            else { store.error = "暂时无法打开高德地图，可以继续在四隅导航。" }
        }
    }
}

private extension View {
    func mapPanel() -> some View {
        background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
    }
}

private struct AtlasTripInstructions: View {
    @ObservedObject var guidance: AtlasGuidance
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let route = guidance.route {
                    Section {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(route.title).font(.headline)
                            Text(route.sourceLabel).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if route.mode == .transit {
                        transitSteps(route.legs.compactMap { $0 }.flatMap { $0.transitStages ?? [] })
                    } else {
                        roadSteps(route)
                    }
                }
            }
            .navigationTitle("路线步骤")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private func roadSteps(_ route: AtlasRoute) -> some View {
        ForEach(Array(route.legs.enumerated()), id: \.offset) { index, leg in
            if let leg, route.stops.indices.contains(index + 1) {
                let to = route.stops[index + 1]
                Section("前往\(to.name)") {
                    if let maneuvers = leg.maneuvers, !maneuvers.isEmpty {
                        ForEach(Array(maneuvers.enumerated()), id: \.offset) { _, maneuver in
                            Label(maneuver.instruction, systemImage: maneuver.symbol)
                                .foregroundStyle(index == guidance.activeLegIndex && maneuver == guidance.nextManeuver ?
                                                 AppTheme.pineDark : AppTheme.ink)
                                .accessibilityAddTraits(index == guidance.activeLegIndex && maneuver == guidance.nextManeuver ? .isSelected : [])
                        }
                    } else {
                        Label("沿地图路线前往\(to.name)", systemImage: "arrow.up")
                    }
                }
            }
        }
    }

    private func transitSteps(_ stages: [AtlasTransitStage]) -> some View {
        Section("公交与换乘") {
            ForEach(Array(stages.enumerated()), id: \.offset) { index, stage in
                let active = index + 1 == guidance.transit?.stageNumber
                VStack(alignment: .leading, spacing: 7) {
                    Label(stage.title, systemImage: stage.kind.symbol).font(.subheadline.weight(.semibold))
                    if let boarding = stage.boarding?.name, let alighting = stage.alighting?.name {
                        Text("\(boarding)上车 · \(alighting)下车").font(.caption)
                    }
                    if !stage.viaStops.isEmpty {
                        DisclosureGroup("途经 \(stage.viaStops.count) 站") {
                            Text(stage.viaStops.map(\.name).joined(separator: " · ")).font(.caption)
                        }
                        .font(.caption)
                    }
                }
                .padding(.vertical, 4)
                .foregroundStyle(active ? AppTheme.pineDark : AppTheme.ink)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}
