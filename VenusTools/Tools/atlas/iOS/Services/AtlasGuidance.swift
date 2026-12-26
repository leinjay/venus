import AVFoundation
import Combine
import MapKit

@MainActor
final class AtlasGuidance: ObservableObject {
    struct Pose: Equatable {
        let coordinate: AtlasCoordinate
        let heading: CLLocationDirection
        let speed: CLLocationSpeed
        let timestamp: Date
    }

    struct Update {
        var instruction = "正在获取精确定位"
        var nextDistance: Double?
        var remainingDistance: Double
        var remainingTime: TimeInterval
        var followingTurn: AtlasRoute.Leg.Maneuver?
    }

    struct TransitProgress: Equatable {
        let stage: AtlasTransitStage
        let stageNumber: Int
        let stageCount: Int
        let instruction: String
        let actionTitle: String
        let nextStop: String?
    }

    struct Junction: Equatable {
        let center: AtlasCoordinate
        let heading: Double
        let points: [AtlasCoordinate]
        let approach: AtlasCoordinate
        let departure: AtlasCoordinate
        let symbol: String
    }

    @Published private(set) var route: AtlasRoute? {
        didSet { resetTraffic() }
    }
    @Published private(set) var trafficSections: [AtlasTrafficSection] = []
    @Published private(set) var trafficLabel = ""
    @Published private(set) var fasterRoute: FasterRoute?
    private var trafficReadings: [Int: TrafficReading] = [:]
    private var nextTrafficRequest = Date.distantPast
    private var refreshTask: Task<Void, Never>?
    private var trafficFailure: String?
    private var declinedUntil = Date.distantPast
    private var trafficGeneration = UUID()
    @Published private(set) var update: Update?
    @Published private(set) var pose: Pose?
    @Published private(set) var arrived = false
    @Published private(set) var transit: TransitProgress?
    @Published var spoken = true {
        didSet { if !spoken { speaker.stopSpeaking(at: .immediate) } }
    }

    fileprivate struct Segment {
        let index: Int
        let start: MKMapPoint
        let dx: Double
        let dy: Double
        let width: Double
        let totalBefore: Double
        let scale: Double

        var heading: Double { atan2(dx, -dy) * 180 / .pi }

        func project(_ point: MKMapPoint) -> Projection {
            let x = (point.x - start.x).remainder(dividingBy: MKMapRect.world.width)
            let y = point.y - start.y
            let fraction = min(1, max(0, (x * dx + y * dy) / (dx * dx + dy * dy)))
            let position = totalBefore + width * fraction
            return (hypot(x - fraction * dx, y - fraction * dy) * scale, position, heading, coordinate(at: position))
        }

        func coordinate(at distance: Double) -> AtlasCoordinate {
            let fraction = min(1, max(0, (distance - totalBefore) / width))
            let world = MKMapRect.world.width
            let x = (start.x + dx * fraction).truncatingRemainder(dividingBy: world)
            return AtlasCoordinate(MKMapPoint(x: x < 0 ? x + world : x, y: start.y + dy * fraction).coordinate)
        }
    }

    fileprivate typealias Projection = (distance: Double, ahead: Double, heading: Double, coordinate: AtlasCoordinate)

    private struct TransitStep {
        let leg: Int
        let stage: AtlasTransitStage
        let plannedTime: TimeInterval
        let waitTime: TimeInterval
    }

    private var line: [AtlasCoordinate] = []
    private var segments: [Segment] = []
    private var totalLength = 0.0
    private var legIndex = 0
    private var traveled = 0.0
    private var lastOnRoute: Date?
    private var offRouteSince: Date?
    private var lastReroute = Date.distantPast
    private var lastSpoken: Int?
    private var spokeFinalCue = false
    private var lastCueTime = Date.distantPast
    private var rerouting: Task<Void, Never>?
    private var transitSteps: [TransitStep] = []
    private var transitIndex = 0
    private var aboard = false
    private var nearAlighting = false
    private var stationMarks: [(station: AtlasTransitStage.Station, position: Double)] = []
    private lazy var speaker: AVSpeechSynthesizer = {
        let speaker = AVSpeechSynthesizer()
        speaker.usesApplicationAudioSession = false
        return speaker
    }()

    var destinations: [AtlasPlace] {
        route.map { Array($0.stops.dropFirst(legIndex + 1)) } ?? []
    }
    var activeLine: [AtlasCoordinate] { line }
    var activeLegIndex: Int { legIndex }
    var activeLineOffset: Double {
        guard traveled > 0 else { return 0 }
        guard let segment = segments.first(where: { $0.totalBefore + $0.width > traveled }) else {
            return Double(max(0, line.count - 1))
        }
        return Double(segment.index) + (traveled - segment.totalBefore) / segment.width
    }
    var remainingLine: [AtlasCoordinate] {
        guard !arrived else { return [] }
        return traveled > 0 && !segments.isEmpty ? geometry(from: traveled, through: totalLength) : activeLine
    }
    var nextManeuver: AtlasRoute.Leg.Maneuver? { arrived ? nil : upcomingManeuver()?.element }
    // Locally rebase each window in metres. No geographic coordinates enter WebKit.
    private var streetMatched = false
    struct StreetWindow {
        let key: String
        let origin: MKMapPoint
        let scale: Double
        let base, progress, turn: Double
        let points: [[Double]]
    }

    var canRenderStreet: Bool {
        streetMatched && isOnRoute && !arrived && route?.mode == .driving &&
        (currentLeg?.distance ?? 0) > 0 && traveled < totalLength && update != nil
    }

    var streetWindow: StreetWindow? {
        guard canRenderStreet, let route, let leg = currentLeg else { return nil }
        let base = floor(traveled / 80) * 80
        let nearby = segments.drop { $0.totalBefore + $0.width < base - 85 }
        guard let first = nearby.first else { return nil }
        var x = 0.0, z = 0.0
        var samples = [[first.totalBefore, x, z]]
        for segment in nearby.prefix(while: { $0.totalBefore < base + 435 }) {
            x += segment.dx * segment.scale
            z += segment.dy * segment.scale
            samples.append([segment.totalBefore + segment.width, x, z])
        }
        let turn = nextManeuver.map { totalLength * $0.afterMeters / leg.distance } ?? -1000
        return StreetWindow(key: "\(route.id)-\(legIndex)", origin: first.start, scale: first.scale,
                            base: base, progress: traveled,
                            turn: turn, points: samples)
    }

    var isOnRoute: Bool { lastOnRoute != nil && offRouteSince == nil }
    var turnLine: [AtlasCoordinate] {
        guard isOnRoute, let distance = update?.nextDistance, distance < 210, let leg = currentLeg,
              currentTransit == nil, leg.distance > 0, let turn = nextManeuver,
              turn.symbol != "arrow.up", turn.symbol != "flag.checkered" else { return [] }
        let at = totalLength * turn.afterMeters / leg.distance
        return geometry(from: max(traveled, at - 22), through: min(totalLength, at + 26))
    }

    var junction: Junction? {
        upcomingJunction(within: min(180, max(95, (pose?.speed ?? 0) * 8)), includeStraight: false)
    }

    var laneJunction: Junction? {
        upcomingJunction(within: min(550, max(200, (pose?.speed ?? 0) * 18)), includeStraight: true)
    }

    private func upcomingJunction(within threshold: Double, includeStraight: Bool) -> Junction? {
        guard isOnRoute, route?.mode == .driving, let distance = update?.nextDistance, distance <= threshold,
              let turn = nextManeuver, includeStraight || turn.symbol != "arrow.up", turn.symbol != "flag.checkered",
              let leg = currentLeg, leg.distance > 0 else { return nil }
        let at = totalLength * turn.afterMeters / leg.distance
        guard let segment = segments.first(where: { $0.totalBefore + $0.width >= at }),
              at > 12, totalLength - at > 12 else { return nil }
        let samples = geometry(from: max(0, at - 24), through: min(totalLength, at + 24))
        guard let approach = samples.first, let departure = samples.last else { return nil }
        let center = segment.coordinate(at: at)
        let start = MKMapPoint(approach.value), end = MKMapPoint(center.value)
        let heading = atan2((end.x - start.x).remainder(dividingBy: MKMapRect.world.width), start.y - end.y) * 180 / .pi
        return Junction(center: center, heading: heading,
                        points: geometry(from: max(0, at - 55), through: min(totalLength, at + 55)),
                        approach: approach, departure: departure, symbol: turn.symbol)
    }

    var cameraDistance: Double {
        let speed = pose?.speed ?? 0
        let driving = route?.mode == .driving
        let cruise = driving ? 365 + min(520, speed * 16) : 245 + min(155, speed * 13)
        guard isOnRoute, let meters = update?.nextDistance, let turn = nextManeuver, turn.symbol != "arrow.up" else { return cruise }
        let near = driving ? 185.0 : 180.0
        let blend = min(1, max(0, (meters - 18) / (driving ? max(170, speed * 13) : 85)))
        return near + (cruise - near) * blend
    }
    var cameraPitch: CGFloat {
        guard route?.mode == .driving else { return 52 }
        let distance = update?.nextDistance ?? 300
        return 61 + min(12, max(0, distance) / 20)
    }
    var canUseCamera: Bool {
        guard let route, !arrived, !segments.isEmpty else { return false }
        return route.mode != .transit || currentTransit?.stage.kind == .walking
    }
    var cameraRoute: [AtlasCoordinate] {
        guard canUseCamera else { return [] }
        return geometry(from: traveled, through: min(totalLength, traveled + 120))
    }

    private var currentTransit: TransitStep? {
        guard transitSteps.indices.contains(transitIndex) else { return nil }
        return transitSteps[transitIndex]
    }
    private var currentLeg: AtlasRoute.Leg? {
        guard let route, route.legs.indices.contains(legIndex) else { return nil }
        return route.legs[legIndex]
    }
    private var fraction: Double { min(1, traveled / max(1, totalLength)) }

    private func geometry(from start: Double, through limit: Double) -> [AtlasCoordinate] {
        guard start < limit else { return [] }
        let upcoming = segments.drop { $0.totalBefore + $0.width <= start }
            .prefix { $0.totalBefore < limit }
        guard let first = upcoming.first, let last = upcoming.last else { return [] }
        return [first.coordinate(at: start)] + upcoming.dropFirst().map { $0.coordinate(at: $0.totalBefore) } +
            [last.coordinate(at: limit)]
    }

    func start(_ route: AtlasRoute) {
        guard route.canGuide else { return }
        stop()
        self.route = route
        lastReroute = .distantPast
        if route.mode == .transit {
            transitSteps = Self.transitSteps(for: route)
            prepareTransitStage(0)
        } else {
            prepareLeg(0)
            update = Update(remainingDistance: route.distance, remainingTime: route.travelTime)
        }
    }

    func pause() {
        suspendTraffic()
        rerouting?.cancel()
        rerouting = nil
        if spoken { speaker.stopSpeaking(at: .immediate) }
        offRouteSince = nil
    }

    func stop() {
        pause()
        route = nil
        update = nil
        pose = nil
        arrived = false
        transit = nil
        transitSteps.removeAll()
        stationMarks.removeAll()
        prepareGeometry([])
    }

    func consume(_ fix: CLLocation) {
        guard let route, !arrived,
              (0...65).contains(fix.horizontalAccuracy),
              CLLocationCoordinate2DIsValid(fix.coordinate) else { return }
        if route.mode == .transit {
            consumeTransit(fix)
            return
        }
        guard let leg = currentLeg else { return }
        let coordinate = AtlasCoordinate(fix.coordinate)
        let timestamp = fix.timestamp
        let elapsed = max(1, timestamp.timeIntervalSince(lastOnRoute ?? timestamp))
        let accuracy = max(12, fix.horizontalAccuracy)
        let furthest = traveled + max(85, min(850, elapsed * 55 + accuracy))
        let match = project(coordinate, through: furthest)
        updatePose(fix, coordinate: coordinate, match: match)
        streetMatched = match.map {
            fix.horizontalAccuracy <= 35 && $0.distance <= min(18, max(9, fix.horizontalAccuracy)) &&
            $0.ahead >= traveled - 15 &&
            (fix.speed < 3 || fix.course < 0 || abs((fix.course - $0.heading).remainder(dividingBy: 360)) < 75)
        } ?? false
        guard rerouting == nil else { streetMatched = false; return }
        guard let match, match.distance <= max(40, accuracy * 1.5) else {
            if offRouteSince == nil { suspendTraffic() }
            let since = offRouteSince ?? timestamp
            offRouteSince = since
            if timestamp.timeIntervalSince(since) > 3 {
                update?.nextDistance = nil
                update?.followingTurn = nil
                update?.instruction = "已偏离路线"
            } else if lastOnRoute == nil, let first = line.first {
                update?.instruction = "前往路线起点"
                update?.nextDistance = coordinate.distance(to: first)
                update?.followingTurn = nil
            }
            if timestamp.timeIntervalSince(since) > 7, timestamp.timeIntervalSince(lastReroute) > 25 {
                recalculate(from: coordinate, mode: route.mode, title: route.title, at: timestamp)
            }
            return
        }
        offRouteSince = nil
        lastOnRoute = timestamp
        traveled = max(traveled, match.ahead)
        let remaining = (1 - fraction) * leg.distance
        let stop = route.stops[legIndex + 1]

        let arrivalPoint = leg.points.last ?? stop.coordinate
        if remaining < 28, coordinate.distance(to: arrivalPoint) < max(25, accuracy) {
            let nextLeg = legIndex + 1
            if nextLeg == route.legs.count {
                arrived = true
                update = Update(instruction: "已到达\(stop.name)", remainingDistance: 0, remainingTime: 0)
                announce("已到达\(stop.name)")
            } else {
                prepareLeg(nextLeg)
                let remainder = route.legs.dropFirst(nextLeg).compactMap { $0 }
                update = Update(instruction: "已到达\(stop.name)，继续前往下一站",
                                remainingDistance: remainder.reduce(0) { $0 + $1.distance },
                                remainingTime: remainder.reduce(0) { $0 + $1.travelTime })
                announce("已到达\(stop.name)，继续前往下一站")
            }
            return
        }

        if let offer = fasterRoute, !canJoin(offer) { fasterRoute = nil }
        let progress = fraction * leg.distance
        let upcoming = upcomingManeuver()
        let maneuverDistance = upcoming.map { max(0, $0.element.afterMeters - progress) } ?? remaining
        let instruction = upcoming?.element.prompt ?? "继续前往\(stop.name)"
        var followingTurn: AtlasRoute.Leg.Maneuver?
        if let upcoming {
            let interval = route.mode == .driving ? min(140, max(55, max(0, fix.speed) * 8)) : 35
            if maneuverDistance <= interval * 1.8, let steps = leg.maneuvers,
               steps.indices.contains(upcoming.offset + 1) {
                let following = steps[upcoming.offset + 1]
                let separation = following.afterMeters - upcoming.element.afterMeters
                if separation > 4, separation <= interval { followingTurn = following }
            }
            speakTurn(index: upcoming.offset, instruction: instruction, meters: maneuverDistance,
                      mode: route.mode, fix: fix, following: followingTurn)
        }
        let future = route.legs.dropFirst(legIndex + 1).compactMap { $0 }
        update = Update(instruction: instruction, nextDistance: maneuverDistance,
                        remainingDistance: remaining + future.reduce(0) { $0 + $1.distance },
                        remainingTime: remainingDuration(route),
                        followingTurn: followingTurn)
    }

    private func speakTurn(index: Int, instruction: String, meters: Double, mode: AtlasTransit,
                           fix: CLLocation, following: AtlasRoute.Leg.Maneuver?) {
        guard spoken else { return }
        let speed = max(0, fix.speed)
        let advance: Double
        let immediate: Double
        switch mode {
        case .driving: (advance, immediate) = (min(600, max(130, speed * 18)), min(100, max(20, speed * 4)))
        case .cycling: (advance, immediate) = (min(160, max(55, speed * 12)), min(35, max(14, speed * 3)))
        case .walking, .transit: (advance, immediate) = (45, 12)
        }
        guard meters <= advance else { return }
        let final = meters <= immediate
        if lastSpoken == index {
            guard final, !spokeFinalCue, fix.timestamp.timeIntervalSince(lastCueTime) >= 5 else { return }
        }
        lastSpoken = index
        spokeFinalCue = final
        lastCueTime = fix.timestamp
        let rounded = max(10, Int((meters / 10).rounded()) * 10)
        let lead = meters > 12 ? "前方\(rounded)米，" : ""
        let after = final ? following.map { "，随后\($0.prompt)" } ?? "" : ""
        announce(lead + instruction + after)
    }

    func advanceTransit() {
        guard let step = currentTransit, !arrived else { return }
        if step.stage.kind != .walking, !aboard {
            aboard = true
            lastOnRoute = Date()
            publishTransit()
            if let instruction = transit?.instruction { announce(instruction) }
        } else {
            finishTransitStage()
        }
    }

    private static func transitSteps(for route: AtlasRoute) -> [TransitStep] {
        route.legs.enumerated().flatMap { legIndex, leg -> [TransitStep] in
            guard let leg, let stages = leg.transitStages, !stages.isEmpty else { return [] }
            let ridingCount = stages.count - stages.filter { $0.kind == .walking }.count
            let scheduled = stages.reduce(0) { $0 + $1.travelTime }
            let extra = max(0, leg.travelTime - scheduled)
            return stages.map { stage in
                let extraWalkingTime = ridingCount == 0 ? extra / Double(stages.count) : 0
                let wait = stage.kind != .walking && ridingCount > 0 ? extra / Double(ridingCount) : 0
                return TransitStep(leg: legIndex, stage: stage, plannedTime: stage.travelTime + extraWalkingTime, waitTime: wait)
            }
        }
    }

    private func prepareTransitStage(_ index: Int) {
        transitIndex = index
        guard let step = currentTransit else { return }
        aboard = false
        nearAlighting = false
        legIndex = step.leg
        prepareGeometry(step.stage.points)
        lastOnRoute = Date()
        stationMarks = markStations(in: step.stage)
        publishTransit()
    }

    private func finishTransitStage() {
        let next = transitIndex + 1
        if transitSteps.indices.contains(next) {
            prepareTransitStage(next)
            if let instruction = transit?.instruction { announce(instruction) }
        } else if let name = route?.stops.last?.name {
            arrived = true
            transit = nil
            prepareGeometry([])
            let instruction = "已到达\(name)"
            update = Update(instruction: instruction, remainingDistance: 0, remainingTime: 0)
            announce(instruction)
        }
    }

    private func consumeTransit(_ fix: CLLocation) {
        guard let step = currentTransit else { return }
        let stage = step.stage
        let walking = stage.kind == .walking
        let coordinate = AtlasCoordinate(fix.coordinate)
        let elapsed = max(1, fix.timestamp.timeIntervalSince(lastOnRoute ?? fix.timestamp))
        let speedLimit = walking ? 6.0 : 95.0
        let furthest = traveled + max(walking ? 60 : 180, elapsed * speedLimit + fix.horizontalAccuracy)
        let match = walking || aboard ? project(coordinate, through: furthest) : nil
        updatePose(fix, coordinate: coordinate, match: match)
        let acceptableOffset = walking ? max(30, fix.horizontalAccuracy * 1.3) : max(65, fix.horizontalAccuracy * 1.5)
        guard let match, match.distance <= acceptableOffset else { return }

        traveled = max(traveled, match.ahead)
        lastOnRoute = fix.timestamp
        let remainingOnLine = totalLength - traveled
        if walking, remainingOnLine <= 18, fix.horizontalAccuracy <= 30, let end = line.last,
           coordinate.distance(to: end) <= max(20, fix.horizontalAccuracy) {
            finishTransitStage()
            return
        }
        if walking, let maneuver = upcomingManeuver(), maneuver.offset != lastSpoken {
            let meters = maneuver.element.afterMeters - fraction * stage.distance
            if meters < 45 {
                lastSpoken = maneuver.offset
                let lead = meters > 12 ? "前方\(Int(meters.rounded()))米，" : ""
                announce(lead + maneuver.element.instruction)
            }
        }
        if !walking, !nearAlighting, remainingOnLine <= min(180, totalLength * 0.18),
           fix.horizontalAccuracy <= 35, let end = stage.alighting?.coordinate ?? line.last,
           coordinate.distance(to: end) <= 180, let name = stage.alighting?.name {
            nearAlighting = true
            announce("准备在\(name)下车")
        }
        publishTransit()
    }

    private func publishTransit() {
        guard let step = currentTransit else { return }
        let stage = step.stage
        let walking = stage.kind == .walking
        let instruction: String
        let actionTitle: String
        let nextStop: String?
        let nextDistance: Double?
        if walking {
            let maneuver = nextManeuver
            instruction = maneuver?.instruction ?? stage.title
            actionTitle = "完成步行"
            nextStop = nil
            nextDistance = stage.distance > 0 ? max(0, (maneuver?.afterMeters ?? stage.distance) - fraction * stage.distance) : nil
        } else if !aboard {
            instruction = stage.boarding.map { "在\($0.name)乘坐\(stage.title)" } ?? "乘坐\(stage.title)"
            actionTitle = stage.kind == .ferry ? "已登船" : "已上车"
            nextStop = nil
            nextDistance = nil
        } else {
            if let name = stage.alighting?.name {
                instruction = nearAlighting ? "准备在\(name)下车" : "乘坐\(stage.title)，在\(name)下车"
            } else {
                instruction = "乘坐\(stage.title)"
            }
            actionTitle = stage.kind == .ferry ? "已下船" : "已下车"
            nextStop = stationMarks.first { $0.position > traveled + 15 }?.station.name
            nextDistance = nil
        }
        let value = TransitProgress(stage: stage, stageNumber: transitIndex + 1, stageCount: transitSteps.count,
                                    instruction: instruction, actionTitle: actionTitle, nextStop: nextStop)
        if transit != value { transit = value }
        let future = transitSteps.dropFirst(transitIndex + 1)
        let remainingTime = (1 - fraction) * step.plannedTime + (aboard ? 0 : step.waitTime)
        update = Update(instruction: instruction, nextDistance: nextDistance,
                        remainingDistance: (1 - fraction) * stage.distance + future.reduce(0) { $0 + $1.stage.distance },
                        remainingTime: remainingTime + future.reduce(0) { $0 + $1.plannedTime + $1.waitTime })
    }

    private func markStations(in stage: AtlasTransitStage) -> [(station: AtlasTransitStage.Station, position: Double)] {
        guard stage.kind != .walking, !segments.isEmpty else { return [] }
        let stations = stage.viaStops + [stage.alighting].compactMap { $0 }
        var earliest = 0.0
        return stations.compactMap { station in
            guard let coordinate = station.coordinate, coordinate.isValid else { return nil }
            let point = MKMapPoint(coordinate.value)
            let projection = segments.lazy.filter { $0.totalBefore + $0.width >= earliest }
                .map { $0.project(point) }.filter { $0.ahead >= earliest }.min { $0.distance < $1.distance }
            guard let projection, projection.distance <= 120 else { return nil }
            earliest = projection.ahead
            return (station, projection.ahead)
        }
    }

    private func upcomingManeuver() -> (offset: Int, element: AtlasRoute.Leg.Maneuver)? {
        if let step = currentTransit {
            guard step.stage.kind == .walking else { return nil }
            return step.stage.maneuvers.enumerated().first { $0.element.afterMeters >= fraction * step.stage.distance - 8 }
        }
        guard let leg = currentLeg else { return nil }
        return (leg.maneuvers ?? []).enumerated().first { $0.element.afterMeters >= fraction * leg.distance - 8 }
    }

    private func project(_ coordinate: AtlasCoordinate, through furthest: Double) -> Projection? {
        let point = MKMapPoint(coordinate.value)
        return segments.lazy.filter {
            $0.totalBefore <= furthest && $0.totalBefore + $0.width >= self.traveled - 70
        }.map { $0.project(point) }.filter { $0.ahead <= furthest }.min {
            ($0.distance + abs($0.ahead - traveled) * 0.045) < ($1.distance + abs($1.ahead - traveled) * 0.045)
        }
    }

    private func updatePose(_ fix: CLLocation, coordinate: AtlasCoordinate, match: Projection?) {
        let close = match.flatMap { $0.distance <= min(24, max(9, fix.horizontalAccuracy)) ? $0 : nil }
        let measuredCourse = fix.speed > 1.4 && (0..<360).contains(fix.course) && (0..<45).contains(fix.courseAccuracy)
        let heading = measuredCourse ? fix.course : close?.heading ?? pose?.heading ?? segments.first?.heading ?? 0
        let previousHeading = pose?.heading ?? heading
        let smoothed = previousHeading + (heading - previousHeading).remainder(dividingBy: 360) * 0.52
        pose = Pose(coordinate: close?.coordinate ?? coordinate, heading: (smoothed.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360),
                    speed: fix.speed.isFinite ? max(0, fix.speed) : 0, timestamp: fix.timestamp)
    }

    private func prepareLeg(_ index: Int) {
        suspendTraffic()
        legIndex = index
        prepareGeometry(currentLeg?.points ?? [])
        if let route, route.mode == .driving {
            trafficFailure = nil
            nextTrafficRequest = trafficReadings[index]?.date.addingTimeInterval(AtlasTraffic.interval) ?? .distantPast
            publishTraffic(route)
        }
    }

    private func prepareGeometry(_ coordinates: [AtlasCoordinate]) {
        streetMatched = false
        traveled = 0
        lastOnRoute = nil
        offRouteSince = nil
        lastSpoken = nil
        spokeFinalCue = false
        lastCueTime = .distantPast
        line = coordinates.filter(\.isValid)
        segments = Self.makeSegments(line)
        totalLength = segments.last.map { $0.totalBefore + $0.width } ?? 0
    }

    private static func makeSegments(_ line: [AtlasCoordinate]) -> [Segment] {
        var totalLength = 0.0
        let points = line.map { MKMapPoint($0.value) }
        return zip(points, points.dropFirst()).enumerated().compactMap { index, pair in
            let (start, end) = pair
            let dx = (end.x - start.x).remainder(dividingBy: MKMapRect.world.width)
            let dy = end.y - start.y
            let scale = MKMetersPerMapPointAtLatitude(start.coordinate.latitude)
            let length = hypot(dx, dy) * scale
            guard length > 0 else { return nil }
            defer { totalLength += length }
            return Segment(index: index, start: start, dx: dx, dy: dy, width: length, totalBefore: totalLength, scale: scale)
        }
    }

    private func recalculate(from coordinate: AtlasCoordinate, mode: AtlasTransit, title: String, at timestamp: Date) {
        let stops = [AtlasPlace(name: "当前位置", coordinate: coordinate)] + destinations
        lastReroute = timestamp
        update?.instruction = "已偏离路线，正在重新规划"
        update?.nextDistance = nil
        rerouting = Task { [weak self] in
            let result = try? await AtlasMaps.route(title: title, mode: mode, stops: stops, requireGuidance: true,
                                                    startsAtUser: true)
            guard let self, !Task.isCancelled else { return }
            self.rerouting = nil
            if let result, result.canGuide {
                self.route = result
                self.prepareLeg(0)
                self.update = Update(instruction: "已更新路线", remainingDistance: result.distance, remainingTime: result.travelTime)
                self.announce("已更新路线")
            } else {
                self.update?.instruction = "暂时无法重新规划"
            }
        }
    }

    private func announce(_ instruction: String) {
        guard spoken else { return }
        speaker.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: instruction)
        utterance.voice = AVSpeechSynthesisVoice(language: Locale.preferredLanguages.first ?? "zh-CN")
        speaker.speak(utterance)
    }
}

// Traffic is an overlay. Refreshes never replace the geometry used for voice cues,
// map matching or stop advancement unless the driver accepts a different route.
extension AtlasGuidance {
    struct FasterRoute {
        fileprivate let leg: AtlasRoute.Leg
        fileprivate let anchor: Double
        fileprivate let date: Date
        fileprivate let entry: [Segment]
        let minutes: Int
    }

    private struct TrafficReading {
        let sections: [AtlasTrafficSection]
        let date: Date
        let offset: Double
        let seconds: TimeInterval
        let refreshed: Bool
    }

    var trafficSession: String? {
        guard let route, route.mode == .driving, !arrived else { return nil }
        return "\(route.id)/\(legIndex)"
    }

    var trafficIsLive: Bool { trafficReadings[legIndex]?.refreshed == true }

    func traffic(for index: Int) -> [AtlasTrafficSection] {
        trafficReadings[index]?.sections ?? []
    }

    // The scene uses geometric metres, while the HUD and time estimates use provider metres.
    var streetTraffic: [[Any]] {
        guard let leg = currentLeg, leg.distance > 0 else { return [] }
        return traffic(for: legIndex).map { [$0.status.rawValue, $0.distance * totalLength / leg.distance] }
    }

    private func resetTraffic() {
        suspendTraffic()
        declinedUntil = .distantPast
        trafficFailure = nil
        trafficReadings.removeAll()
        trafficSections = []
        trafficLabel = ""
        guard let route, route.mode == .driving else { return }
        for (index, item) in route.legs.enumerated() {
            guard let leg = item, let raw = leg.traffic,
                  let sections = AtlasTraffic.aligned(raw, length: leg.distance, passed: 0) else { continue }
            trafficReadings[index] = TrafficReading(sections: sections, date: route.createdAt,
                offset: 0, seconds: leg.travelTime, refreshed: false)
        }
    }

    func suspendTraffic() {
        trafficGeneration = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        fasterRoute = nil
    }

    private func remainingDuration(_ route: AtlasRoute) -> TimeInterval {
        var seconds = 0.0
        for i in route.legs.indices where i >= legIndex {
            guard let leg = route.legs[i] else { continue }
            let left = i == legIndex ? 1 - fraction : 1
            if let sample = trafficReadings[i], sample.refreshed, leg.distance > sample.offset {
                seconds += sample.seconds * min(1, left * leg.distance / (leg.distance - sample.offset))
            } else {
                seconds += left * leg.travelTime
            }
        }
        return seconds
    }

    private func publishTraffic(_ route: AtlasRoute) {
        let now = Date()
        let expired = trafficReadings[legIndex].map { now.timeIntervalSince($0.date) >= AtlasTraffic.lifetime } ?? false
        trafficReadings = trafficReadings.filter { i, reading in
            i >= legIndex && now.timeIntervalSince(reading.date) < AtlasTraffic.lifetime
        }
        if expired { trafficFailure = "路况已过期"; fasterRoute = nil }
        var sections: [AtlasTrafficSection] = []
        if !trafficReadings.isEmpty {
            for (i, leg) in route.legs.enumerated() {
                guard let leg else { continue }
                sections += trafficReadings[i]?.sections ?? [.init(status: .unknown, distance: leg.distance)]
            }
        }
        trafficSections = sections
        if let sample = trafficReadings[legIndex] {
            let stamp = sample.date.formatted(date: .omitted, time: .shortened)
            trafficLabel = (trafficFailure ?? (sample.refreshed ? "路况更新" : "规划路况")) + " · " + stamp
        } else {
            trafficLabel = trafficFailure ?? (currentLeg?.source == .amap ? "暂无分段路况" : "")
        }
        if update != nil, !arrived { update?.remainingTime = remainingDuration(route) }
    }

    func checkTraffic(enabled: Bool) {
        guard let route, route.mode == .driving, !arrived else { return }
        let now = Date()
        if trafficReadings.values.contains(where: { now.timeIntervalSince($0.date) >= AtlasTraffic.lifetime }) {
            publishTraffic(route)
        }
        if let offer = fasterRoute, now.timeIntervalSince(offer.date) >= 45 || !isOnRoute {
            fasterRoute = nil
        }
        guard enabled, refreshTask == nil, now >= nextTrafficRequest, isOnRoute,
              rerouting == nil, currentLeg?.source == .amap, let pose,
              abs(now.timeIntervalSince(pose.timestamp)) < 90, totalLength - traveled > 35 else { return }
        nextTrafficRequest = now.addingTimeInterval(AtlasTraffic.interval)
        guard let key = try? AtlasRoutingSettings.key() else {
            trafficFailure = "实时路况暂停 · 高德 Key 不可用"
            publishTraffic(route)
            return
        }
        let token = trafficGeneration
        let index = legIndex
        let datum = AtlasMaps.mainlandDatum ?? .gps
        refreshTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.trafficGeneration == token { self.refreshTask = nil } }
            for i in route.legs.indices where i >= index {
                guard !Task.isCancelled, self.trafficGeneration == token, self.isOnRoute,
                      !self.arrived, Date() < self.nextTrafficRequest else { return }
                guard let leg = route.legs[i], leg.source == .amap else { continue }
                let current = i == index
                let points = current ? self.remainingLine : leg.points
                guard let origin = points.first else { continue }
                let anchor = current ? self.traveled : 0
                let passed = current ? self.fraction * leg.distance : 0
                let requestedAt = Date()
                do {
                    let choices = try await AtlasAmapRoutes.trafficChoices(
                        along: points, from: origin, to: route.stops[i + 1], key: key, datum: datum)
                    guard !Task.isCancelled, self.trafficGeneration == token, self.isOnRoute, !self.arrived else { return }
                    guard let same = choices.match,
                          let sections = AtlasTraffic.aligned(same.traffic ?? [], length: leg.distance, passed: passed) else {
                        if current {
                            self.trafficFailure = choices.match == nil ? "路线未匹配" : "暂无新路况"
                            self.fasterRoute = nil
                            self.publishTraffic(route)
                        }
                        continue
                    }
                    self.trafficReadings[i] = TrafficReading(sections: sections, date: requestedAt,
                        offset: passed, seconds: same.travelTime, refreshed: true)
                    if current {
                        self.trafficFailure = nil
                        self.fasterRoute = nil
                        if AtlasTraffic.hasSevereTraffic(sections, after: self.fraction * leg.distance),
                           Date() >= self.declinedUntil, self.traveled - anchor <= 60,
                           let other = choices.faster,
                           let minutes = AtlasTraffic.savings(current: same.travelTime, alternative: other.travelTime) {
                            let entry = Self.makeSegments(Array(other.points.prefix(80)))
                            let offer = FasterRoute(leg: other, anchor: anchor, date: requestedAt, entry: entry, minutes: minutes)
                            if self.canJoin(offer) { self.fasterRoute = offer }
                        }
                    }
                    self.publishTraffic(route)
                } catch {
                    guard !Task.isCancelled, self.trafficGeneration == token else { return }
                    let reason = error as? AtlasAmapRoutes.Failure
                    if reason == .quota || reason == .keyRejected {
                        self.nextTrafficRequest = Date().addingTimeInterval(300)
                    }
                    self.trafficFailure = reason == .quota ? "路况配额受限" :
                        reason == .keyRejected ? "高德未授权" : current ? "路况刷新失败" : "部分路况刷新失败"
                    self.publishTraffic(route)
                    return
                }
            }
        }
    }

    func declineFasterRoute() {
        fasterRoute = nil
        declinedUntil = Date().addingTimeInterval(300)
    }

    // Only switch while the car still matches the proposed approach before its fork.
    private func canJoin(_ offer: FasterRoute) -> Bool {
        guard let pose, traveled - offer.anchor <= 60, -offer.date.timeIntervalSinceNow < 45 else { return false }
        let point = MKMapPoint(pose.coordinate.value)
        return offer.entry.contains { segment in
            let match = segment.project(point)
            return match.distance <= 12 && match.ahead <= 75 &&
                abs(match.ahead - (traveled - offer.anchor)) <= 18 &&
                (pose.speed < 3 || abs((match.heading - pose.heading).remainder(dividingBy: 360)) < 65)
        }
    }

    func acceptFasterRoute(at fix: CLLocation?) {
        guard let offer = fasterRoute, let route, let fix, isOnRoute, !arrived, rerouting == nil,
              fix.timestamp == pose?.timestamp, abs(fix.timestamp.timeIntervalSinceNow) < 15,
              canJoin(offer), let first = offer.leg.points.first else { fasterRoute = nil; return }
        var legs = Array(route.legs.dropFirst(legIndex))
        legs[0] = offer.leg
        for i in legs.indices.dropFirst() { legs[i]?.traffic = nil }
        let stops = [AtlasPlace(name: "当前位置", coordinate: first)] + destinations
        let replacement = AtlasRoute(createdAt: offer.date, title: route.title, mode: .driving, stops: stops, legs: legs)
        guard replacement.canGuide else { return }
        start(replacement)
        consume(fix)
    }
}
