import MapKit

struct AtlasCoordinate: Codable, Hashable {
    let latitude: Double
    let longitude: Double

    init(_ value: CLLocationCoordinate2D) {
        latitude = value.latitude
        longitude = value.longitude
    }

    var value: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    var isValid: Bool { CLLocationCoordinate2DIsValid(value) }
    var label: String { String(format: "%.5f°, %.5f°", latitude, longitude) }

    func distance(to other: Self) -> CLLocationDistance {
        CLLocation(latitude: latitude, longitude: longitude)
            .distance(from: CLLocation(latitude: other.latitude, longitude: other.longitude))
    }
}

struct AtlasPlace: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var address: String = ""
    var coordinate: AtlasCoordinate

    static let initial = AtlasPlace(name: "外滩", address: "上海市黄浦区",
                                    coordinate: AtlasCoordinate(.init(latitude: 31.2402, longitude: 121.4895)))

    var subtitle: String { address.isEmpty ? coordinate.label : address }
    var searchQuery: String {
        if address.isEmpty { return name }
        return address.contains(name) ? address : "\(name) \(address)"
    }

    func isSamePlace(as other: Self) -> Bool {
        (id == other.id && coordinate == other.coordinate) ||
            (coordinate.distance(to: other.coordinate) < 30 &&
             (name == other.name || name == "地图落点" || other.name == "地图落点"))
    }

    var mapItem: MKMapItem {
        let item: MKMapItem
        if #available(iOS 26.0, *) {
            let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            item = MKMapItem(location: location, address: MKAddress(fullAddress: address, shortAddress: nil))
        } else {
            item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate.value))
        }
        item.name = name
        return item
    }
}

enum AtlasTransit: String, Codable, CaseIterable, Identifiable {
    case driving, walking, cycling, transit

    var id: String { rawValue }
    var label: String {
        switch self {
        case .driving: "驾车"
        case .walking: "步行"
        case .cycling: "骑行"
        case .transit: "公交"
        }
    }
    var symbol: String {
        switch self {
        case .driving: "car.fill"
        case .walking: "figure.walk"
        case .cycling: "bicycle"
        case .transit: "bus.fill"
        }
    }
    var transport: MKDirectionsTransportType {
        switch self {
        case .driving: .automobile
        case .walking: .walking
        case .cycling: .cycling
        case .transit: .transit
        }
    }
}

struct AtlasTransitStage: Codable, Equatable {
    enum Kind: String, Codable {
        case walking, bus, subway, rail, ferry

        var symbol: String {
            switch self {
            case .walking: "figure.walk"
            case .bus: "bus.fill"
            case .subway: "tram.tunnel.fill"
            case .rail: "train.side.front.car"
            case .ferry: "ferry.fill"
            }
        }
    }

    struct Station: Codable, Equatable {
        let name: String
        var coordinate: AtlasCoordinate?
    }

    let kind: Kind
    let title: String
    var boarding: Station?
    var alighting: Station?
    var viaStops: [Station] = []
    var points: [AtlasCoordinate] = []
    var distance: Double = 0
    var travelTime: TimeInterval = 0
    var maneuvers: [AtlasRoute.Leg.Maneuver] = []
}

enum AtlasRoutingError: LocalizedError {
    case transitNeedsKey
    case noRoute(AtlasTransit)

    var errorDescription: String? {
        switch self {
        case .transitNeedsKey: "配置高德 Web 服务 Key 后即可在四隅规划公交和换乘。"
        case .noRoute(let mode): "暂时没有可用的\(mode.label)路线，请重试或更换出行方式。"
        }
    }
}

struct AtlasRoute: Identifiable, Codable, Equatable {
    enum Source: String, Codable {
        case mapKit, amap
        var label: String { self == .amap ? "高德路线" : "Apple 路线" }
    }

    struct Leg: Codable, Equatable {
        struct Maneuver: Codable, Equatable {
            let instruction: String
            let afterMeters: Double
            var action: String?
            var roadAfterTurn: String?
            var roadName: String?

            var prompt: String {
                guard let action, !action.isEmpty else { return instruction }
                if let roadAfterTurn, !roadAfterTurn.isEmpty { return "\(action)，进入\(roadAfterTurn)" }
                return action
            }

            var symbol: String {
                let text = (action ?? instruction).lowercased()
                if text.contains("到达目的地") || text.contains("destination") && text.contains("arriv") { return "flag.checkered" }
                if text.contains("掉头") || text.contains("调头") || text.contains("u-turn") || text.contains("uturn") { return "arrow.uturn.down" }
                if text.contains("环岛") || text.contains("roundabout") { return "arrow.trianglehead.clockwise" }
                if ["靠左", "左前", "稍向左", "keep left", "bear left", "slight left", "slightly left"].contains(where: text.contains) { return "arrow.up.left" }
                if ["靠右", "右前", "稍向右", "keep right", "bear right", "slight right", "slightly right"].contains(where: text.contains) { return "arrow.up.right" }
                if text.contains("左转") || text.contains("turn left") { return "arrow.turn.up.left" }
                if text.contains("右转") || text.contains("turn right") { return "arrow.turn.up.right" }
                return "arrow.up"
            }
        }
        struct TrafficSection: Codable, Equatable {
            enum Status: String, Codable { case unknown, clear, slow, congested, severe }
            let status: Status
            var distance: Double
        }
        var points: [AtlasCoordinate]
        var distance: Double
        var travelTime: TimeInterval
        var maneuvers: [Maneuver]?
        var transitStages: [AtlasTransitStage]?
        var source: Source?
        var traffic: [TrafficSection]?
        var trafficLights: Int?
    }

    var id = UUID()
    var createdAt = Date()
    var title: String
    var mode: AtlasTransit
    var stops: [AtlasPlace]
    var legs: [Leg?]
    var note: String?

    var isComplete: Bool { legs.count == stops.count - 1 && !legs.contains(nil) }
    var canGuide: Bool {
        guard isComplete, !legs.isEmpty else { return false }
        if mode == .transit { return legs.allSatisfy { $0?.transitStages?.isEmpty == false } }
        return legs.allSatisfy { ($0?.points.count ?? 0) > 1 && ($0?.distance ?? 0) > 0 }
    }
    var distance: Double { legs.compactMap { $0?.distance }.reduce(0, +) }
    var travelTime: TimeInterval { legs.compactMap { $0?.travelTime }.reduce(0, +) }
    var trafficLights: Int? {
        let counts = legs.compactMap { $0?.trafficLights }
        return !counts.isEmpty && counts.count == legs.count ? counts.reduce(0, +) : nil
    }
    var trafficSections: [Leg.TrafficSection] {
        let legs = legs.compactMap { $0 }
        guard legs.contains(where: { $0.traffic?.contains { $0.status != .unknown } == true }) else { return [] }
        return legs.flatMap { leg -> [Leg.TrafficSection] in
            let sections = leg.traffic ?? []
            let length = sections.reduce(0) { $0 + $1.distance }
            guard length > 0 else { return [.init(status: .unknown, distance: leg.distance)] }
            return sections.map { .init(status: $0.status, distance: $0.distance * leg.distance / length) }
        }
    }
    var points: [AtlasCoordinate] {
        stops.map(\.coordinate) + legs.compactMap { $0 }.flatMap { leg in
            leg.points + (leg.transitStages ?? []).flatMap(\.points)
        }
    }
    var sourceLabel: String {
        var labels: [String] = []
        for leg in legs.compactMap({ $0 }) {
            let label = (leg.source ?? .mapKit).label
            if !labels.contains(label) { labels.append(label) }
        }
        return labels.joined(separator: " · ")
    }
    var metrics: String {
        isComplete ? "\(mode.label) · \(AtlasFormat.distance(distance)) · \(AtlasFormat.duration(travelTime))" :
            "\(mode.label) · \(stops.count) 站 · 路段未全部生成"
    }
}

struct AtlasTaskTarget: Identifiable {
    let place: AtlasPlace
    var route: AtlasRoute?

    var id: UUID { route?.id ?? place.id }
    var title: String { route?.title ?? place.name }
    var symbol: String { route == nil ? "mappin.circle" : "point.topleft.down.to.point.bottomright.curvepath" }
    var link: TaskMapLink {
        TaskMapLink(placeID: place.id, name: place.name, address: place.address, latitude: place.coordinate.latitude,
                    longitude: place.coordinate.longitude, routeID: route?.id)
    }

    func matches(_ other: TaskMapLink?) -> Bool {
        guard let other else { return false }
        if let route { return other.routeID == route.id }
        return other.routeID == nil && place.isSamePlace(as: other.atlasPlace)
    }
}

extension TaskMapLink {
    var atlasPlace: AtlasPlace {
        AtlasPlace(id: placeID, name: name, address: address,
                   coordinate: AtlasCoordinate(.init(latitude: latitude, longitude: longitude)))
    }
}

struct AtlasVisit: Identifiable, Codable {
    var id = UUID()
    let place: AtlasPlace
    var visitedAt = Date()
}

struct AtlasTrail: Identifiable, Codable {
    struct Point: Codable {
        let coordinate: AtlasCoordinate
        let at: Date
    }

    var id = UUID()
    var startedAt = Date()
    var segments: [[Point]] = []
    var distance: Double = 0
    var duration: TimeInterval = 0
    var lastPoint: Point? { segments.last?.last }
    var lines: [[AtlasCoordinate]] { segments.map { $0.map(\.coordinate) } }
    var metrics: String { "\(AtlasFormat.distance(distance)) · \(AtlasFormat.duration(duration))" }
}

enum AtlasFormat {
    static func distance(_ meters: Double) -> String {
        if meters < 1000 {
            return "\(meters.formatted(.number.precision(.fractionLength(0)))) m"
        }
        return "\((meters / 1000).formatted(.number.precision(.fractionLength(0...1)))) km"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return seconds > 0 ? "不足 1 分钟" : "0 分钟" }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .short
        formatter.zeroFormattingBehavior = .dropAll
        return formatter.string(from: seconds) ?? "—"
    }
}
