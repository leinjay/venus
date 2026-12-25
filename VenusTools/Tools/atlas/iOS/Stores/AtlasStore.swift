import Combine
import CoreLocation
import Foundation

@MainActor
final class AtlasStore: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    private struct Library: Codable {
        var favorites: [AtlasPlace] = []
        var routes: [AtlasRoute] = []
        var visits: [AtlasVisit] = []
        var trails: [AtlasTrail] = []
    }

    struct Fix {
        let id = UUID()
        let coordinate: AtlasCoordinate
    }

    @Published private var library = Library()
    @Published private(set) var activeTrail: AtlasTrail?
    @Published private(set) var isRecording = false
    @Published private(set) var isLocating = false
    @Published private(set) var locationFix: Fix?
    @Published private(set) var navigationFix: CLLocation?
    @Published private(set) var isNavigating = false
    @Published private(set) var showsUserLocation = false
    @Published var error: String?

    private let libraryURL: URL
    private let activeTrailURL: URL
    private var writable = true
    private var isStartingTrail = false
    private var wantsNavigation = false
    private weak var navigationGuidance: AtlasGuidance?
    private var startsNewSegment = true
    private var mapFix: CLLocation?
    private var deviceFix: CLLocation?
    private var locationTimeout: Task<Void, Never>?
    private lazy var manager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 12
        manager.activityType = .otherNavigation
        manager.delegate = self
        return manager
    }()

    var favorites: [AtlasPlace] { library.favorites }
    var routes: [AtlasRoute] { library.routes }
    var visits: [AtlasVisit] { library.visits }
    var trails: [AtlasTrail] { library.trails }
    var recentMapLocation: AtlasCoordinate? {
        guard showsUserLocation, let mapFix, abs(mapFix.timestamp.timeIntervalSinceNow) < 30 else { return nil }
        return AtlasCoordinate(mapFix.coordinate)
    }

    override init() {
        let directory = URL.applicationSupportDirectory.appendingPathComponent("Atlas", isDirectory: true)
        libraryURL = directory.appendingPathComponent("library-v1.json")
        activeTrailURL = directory.appendingPathComponent("active-trail-v1.json")
        super.init()
        let files = FileManager.default
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            let decoder = JSONDecoder()
            if files.fileExists(atPath: libraryURL.path) {
                library = try decoder.decode(Library.self, from: Data(contentsOf: libraryURL))
            }
            if files.fileExists(atPath: activeTrailURL.path) {
                let trail = try decoder.decode(AtlasTrail.self, from: Data(contentsOf: activeTrailURL))
                if !library.trails.contains(where: { $0.id == trail.id }) { activeTrail = trail }
            }
        } catch {
            writable = false
            self.error = "四隅资料读取失败，原文件已保留。"
        }
    }

    func favorite(for place: AtlasPlace) -> AtlasPlace? {
        favorites.first { $0.isSamePlace(as: place) }
    }

    func toggleFavorite(_ place: AtlasPlace) {
        let existing = favorite(for: place)
        update { library in
            if let existing { library.favorites.removeAll { $0.id == existing.id } }
            else { library.favorites.insert(place, at: 0) }
        }
    }

    func removeFavorite(_ id: UUID) { update { $0.favorites.removeAll { $0.id == id } } }
    func removeRoute(_ id: UUID) { update { $0.routes.removeAll { $0.id == id } } }
    func removeVisit(_ id: UUID) { update { $0.visits.removeAll { $0.id == id } } }
    func removeTrail(_ id: UUID) { update { $0.trails.removeAll { $0.id == id } } }

    func recordVisit(to place: AtlasPlace) -> Bool {
        update { $0.visits.insert(AtlasVisit(place: place), at: 0) }
    }

    @discardableResult
    func save(_ route: AtlasRoute) -> Bool {
        if routes.contains(where: { $0.id == route.id }) { return true }
        return update { $0.routes.insert(route, at: 0) }
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        guard writable else { throw CocoaError(.fileWriteNoPermission) }
        try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    @discardableResult
    private func update(_ change: (inout Library) -> Void) -> Bool {
        var next = library
        change(&next)
        do {
            try write(next, to: libraryURL)
            library = next
            return true
        } catch {
            self.error = "四隅资料保存失败，请检查设备存储后重试。"
            return false
        }
    }

    func locate() {
        guard !isLocating else { return }
        if let mapFix, abs(mapFix.timestamp.timeIntervalSinceNow) < 10 {
            if let gps = manager.location { observeDatum(map: mapFix, gps: gps) }
            locationFix = Fix(coordinate: AtlasCoordinate(mapFix.coordinate))
            return
        }
        isLocating = true
        authorizeLocation()
    }

    func startTrail() {
        guard !isRecording, !isStartingTrail else { return }
        isStartingTrail = true
        authorizeLocation()
    }

    func pauseTrail() {
        if isRecording && !isNavigating { manager.stopUpdatingLocation() }
        isStartingTrail = false
        isRecording = false
    }

    func startNavigation(_ guidance: AtlasGuidance) {
        navigationGuidance = guidance
        guard !wantsNavigation else { return }
        wantsNavigation = true
        authorizeLocation()
    }

    func stopNavigation() {
        navigationGuidance?.suspendTraffic()
        wantsNavigation = false
        if isNavigating {
            manager.allowsBackgroundLocationUpdates = false
            manager.showsBackgroundLocationIndicator = false
            manager.desiredAccuracy = kCLLocationAccuracyBest
            manager.activityType = .otherNavigation
            manager.distanceFilter = 12
            manager.pausesLocationUpdatesAutomatically = true
            if !isRecording { manager.stopUpdatingLocation() }
        }
        isNavigating = false
        navigationFix = nil
        navigationGuidance = nil
    }

    func enterBackground() {
        clearLocationRequest()
        pauseTrail()
    }

    func finishTrail() {
        pauseTrail()
        guard let activeTrail else { return }
        if activeTrail.lastPoint != nil {
            guard update({ $0.trails.insert(activeTrail, at: 0) }) else { return }
            // A saved ID also prevents restoring this draft if the file cannot be removed.
            try? FileManager.default.removeItem(at: activeTrailURL)
        } else {
            do {
                try FileManager.default.removeItem(at: activeTrailURL)
            } catch {
                self.error = "无法结束空轨迹，请检查设备存储后重试。"
                return
            }
        }
        self.activeTrail = nil
    }

    private func authorizeLocation() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        else { locationManagerDidChangeAuthorization(manager) }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        showsUserLocation = status == .authorizedWhenInUse || status == .authorizedAlways
        guard status != .notDetermined else { return }
        guard showsUserLocation else {
            let hadRequest = isLocating || isStartingTrail || isRecording || wantsNavigation
            mapFix = nil
            clearLocationRequest()
            stopNavigation()
            pauseTrail()
            manager.stopUpdatingLocation()
            if hadRequest { error = "请在系统设置中允许 Venus 在使用期间访问位置。" }
            return
        }
        if manager.accuracyAuthorization == .reducedAccuracy, isStartingTrail || isRecording {
            pauseTrail()
            error = "轨迹记录需要精确位置。请在系统设置中为 Venus 开启精确位置。"
        }
        if wantsNavigation {
            if manager.accuracyAuthorization == .reducedAccuracy {
                stopNavigation()
                error = "实时导航需要精确位置。请在系统设置中为 Venus 开启精确位置。"
            } else if !isNavigating {
                isNavigating = true
                manager.activityType = navigationGuidance?.route?.mode == .driving ? .automotiveNavigation : .otherNavigation
                manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
                manager.distanceFilter = 2
                manager.pausesLocationUpdatesAutomatically = false
                manager.showsBackgroundLocationIndicator = true
                manager.allowsBackgroundLocationUpdates = true
                manager.startUpdatingLocation()
                if let mapFix, abs(mapFix.timestamp.timeIntervalSinceNow) < 10 { acceptNavigation(mapFix) }
            }
        }
        if isStartingTrail {
            isStartingTrail = false
            do {
                let trail = activeTrail ?? AtlasTrail()
                try write(trail, to: activeTrailURL)
                activeTrail = trail
                startsNewSegment = true
                isRecording = true
                manager.startUpdatingLocation()
            } catch {
                self.error = "无法开始轨迹记录，请检查设备存储。"
            }
        }
        if isLocating, locationTimeout == nil {
            if !isRecording && !isNavigating { manager.requestLocation() }
            locationTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                guard let self, self.isLocating else { return }
                self.clearLocationRequest()
                self.error = "暂时无法取得当前位置，请在开阔处重试。"
            }
        }
    }

    private func clearLocationRequest() {
        isLocating = false
        locationTimeout?.cancel()
        locationTimeout = nil
    }

    func updateMapLocation(_ location: CLLocation) {
        guard showsUserLocation, location.horizontalAccuracy >= 0, abs(location.timestamp.timeIntervalSinceNow) < 30,
              CLLocationCoordinate2DIsValid(location.coordinate) else { return }
        if let mapFix, location.timestamp < mapFix.timestamp { return }
        mapFix = location
        if let gps = deviceFix ?? manager.location { observeDatum(map: location, gps: gps) }
        if isNavigating { acceptNavigation(location) }
        if isLocating {
            locationFix = Fix(coordinate: AtlasCoordinate(location.coordinate))
            clearLocationRequest()
        }
    }

    private func observeDatum(map: CLLocation, gps: CLLocation) {
        if let measured = AtlasMapDatum.matching(map: map, gps: gps) { AtlasMaps.mainlandDatum = measured }
    }

    private func acceptNavigation(_ fix: CLLocation) {
        guard isNavigating else { return }
        if let previous = navigationFix, previous.timestamp >= fix.timestamp { return }
        navigationFix = fix
        navigationGuidance?.consume(fix)
        if navigationGuidance?.arrived == true { stopNavigation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let usable = locations.filter {
            $0.horizontalAccuracy >= 0 && abs($0.timestamp.timeIntervalSinceNow) < 30 &&
            CLLocationCoordinate2DIsValid($0.coordinate)
        }
        for fix in usable {
            deviceFix = fix
            if let mapFix { observeDatum(map: mapFix, gps: fix) }
            if isNavigating {
                // MapKit delivers positions in the map's datum. Core Location keeps delivering
                // GPS positions with the screen locked. Keep both feeds in one coordinate space.
                if let datum = AtlasMaps.mainlandDatum { acceptNavigation(datum.fromGPS(fix)) }
                else if !AtlasGCJ02.isWithinBounds(AtlasCoordinate(fix.coordinate)) { acceptNavigation(fix) }
            }
        }
        guard isRecording, var trail = activeTrail else { return }
        let lastAccepted = trail.lastPoint?.at
        for location in usable where location.horizontalAccuracy <= 65 {
            let point = AtlasTrail.Point(coordinate: AtlasCoordinate(location.coordinate), at: location.timestamp)
            if let last = trail.lastPoint {
                let elapsed = point.at.timeIntervalSince(last.at)
                guard elapsed > 0 else { continue }
                if !startsNewSegment, elapsed <= 120 {
                    let distance = last.coordinate.distance(to: point.coordinate)
                    guard distance >= 10 else { continue }
                    trail.distance += distance
                    trail.duration += elapsed
                    trail.segments[trail.segments.count - 1].append(point)
                    continue
                }
            }
            startsNewSegment = false
            trail.segments.append([point])
        }
        guard trail.lastPoint?.at != lastAccepted else { return }
        do {
            try write(trail, to: activeTrailURL)
            activeTrail = trail
        } catch {
            pauseTrail()
            self.error = "无法保存新的轨迹点，记录已暂停。"
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let failure = error as? CLError, failure.code == .denied {
            if isNavigating { self.error = "定位访问已停止，导航已暂停。" }
            stopNavigation()
            pauseTrail()
        }
    }
}
