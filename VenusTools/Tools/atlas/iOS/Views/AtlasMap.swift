import MapKit
import SwiftUI

enum AtlasMapLayer: CaseIterable {
    case standard, satellite, clouds

    var title: String {
        switch self {
        case .standard: return "标准地图"
        case .satellite: return "卫星底图"
        case .clouds: return "天气云图"
        }
    }

    var symbol: String {
        switch self {
        case .standard: return "map"
        case .satellite: return "globe.asia.australia"
        case .clouds: return "cloud"
        }
    }
}

struct AtlasMapFocus {
    enum Position {
        case point(AtlasCoordinate, distance: Double)
        case bounds([AtlasCoordinate])
        case userLocation
        case following, browsing
    }

    let id = UUID()
    var position: Position
}

struct AtlasMapMarker: Equatable {
    enum Kind: Equatable {
        case selected, favorite, stop(Int), trailStart, trailEnd

        var color: UIColor {
            switch self {
            case .selected, .stop: return UIColor(AppTheme.pineDark)
            case .favorite: return UIColor(AppTheme.amber)
            case .trailStart, .trailEnd: return UIColor(AppTheme.terracotta)
            }
        }

        var symbol: String {
            switch self {
            case .selected, .stop: return "mappin"
            case .favorite: return "star.fill"
            case .trailStart: return "figure.walk"
            case .trailEnd: return "flag.fill"
            }
        }
    }

    let place: AtlasPlace
    let kind: Kind
}

struct AtlasMapLine: Equatable {
    enum Style: Equatable {
        case route, transitWalk, context, remaining, remainingWalk, turn, trail

        var color: UIColor {
            switch self {
            case .route: UIColor(AppTheme.pine)
            case .remaining, .remainingWalk: UIColor { traits in
                traits.userInterfaceStyle == .dark ? UIColor(red: 0.04, green: 0.77, blue: 1, alpha: 1) :
                    UIColor(red: 0.12, green: 0.47, blue: 0.98, alpha: 1)
            }
            case .turn: .white
            case .transitWalk: UIColor(AppTheme.pine).withAlphaComponent(0.76)
            case .context: UIColor.systemGray3.withAlphaComponent(0.88)
            case .trail: UIColor(AppTheme.terracotta)
            }
        }
        var width: CGFloat { self == .remaining || self == .remainingWalk ? 8 : 4.5 }
        var dashed: Bool { self == .transitWalk || self == .remainingWalk }
    }

    let points: [AtlasCoordinate]
    var style: Style = .route
    var startOffset: Double = 0
}

struct AtlasMap: UIViewRepresentable {
    let focus: AtlasMapFocus
    let layer: AtlasMapLayer
    let cloud: AtlasCloudFrame?
    let markers: [AtlasMapMarker]
    let lines: [AtlasMapLine]
    let showsUserLocation: Bool
    let bottomInset: CGFloat
    let topInset: CGFloat
    let navigationFrame: AtlasNavigationMapCamera.Frame?
    let showsTerrain: Bool
    let drivingMap: Bool
    let showsTraffic: Bool
    let laneGround: AtlasLaneGround?
    let onLocation: (CLLocation) -> Void
    let onDrop: (AtlasCoordinate) -> Void
    let onSelect: (AtlasPlace) -> Void
    let onMove: (AtlasCoordinate) -> Void
    let onGesture: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        coordinator.navigationCamera.reset(in: map)
        map.delegate = nil
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = false
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        map.insetsLayoutMarginsFromSafeArea = false
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: "atlas-marker")
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.dropPin(_:)))
        press.minimumPressDuration = 0.42
        map.addGestureRecognizer(press)
        let gestures: [UIGestureRecognizer] = [
            UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.explore(_:))),
            UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.explore(_:))),
            UIRotationGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.explore(_:)))
        ]
        for gesture in gestures {
            gesture.delegate = context.coordinator
            gesture.cancelsTouchesInView = false
            map.addGestureRecognizer(gesture)
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        let margins = UIEdgeInsets(top: 54, left: 14, bottom: bottomInset, right: 14)
        if map.layoutMargins != margins { map.layoutMargins = margins }
        if coordinator.layer != layer || coordinator.showsTerrain != showsTerrain ||
            coordinator.drivingMap != drivingMap || coordinator.showsTraffic != showsTraffic {
            coordinator.layer = layer
            coordinator.showsTerrain = showsTerrain
            coordinator.drivingMap = drivingMap
            coordinator.showsTraffic = showsTraffic
            let elevation: MKMapConfiguration.ElevationStyle = showsTerrain ? .realistic : .flat
            if layer == .satellite {
                map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: elevation)
            } else {
                let config = MKStandardMapConfiguration(elevationStyle: elevation, emphasisStyle: showsTerrain ? .default : .muted)
                config.showsTraffic = showsTraffic
                if drivingMap {
                    config.pointOfInterestFilter = MKPointOfInterestFilter(including: [.gasStation, .evCharger, .parking, .hospital, .restroom])
                }
                map.preferredConfiguration = config
            }
            map.isPitchEnabled = showsTerrain
        }
        map.isRotateEnabled = showsTerrain || navigationFrame != nil
        if coordinator.cloud != cloud {
            if let overlay = coordinator.cloudOverlay { map.removeOverlay(overlay) }
            coordinator.cloud = cloud
            coordinator.cloudOverlay = cloud.map {
                let overlay = MKTileOverlay(urlTemplate: $0.template)
                overlay.maximumZ = $0.product.maxZoom
                overlay.canReplaceMapContent = false
                return overlay
            }
            if let overlay = coordinator.cloudOverlay { map.addOverlay(overlay, level: .aboveRoads) }
        }
        if coordinator.markers != markers {
            coordinator.markers = markers
            map.removeAnnotations(map.annotations.compactMap { $0 as? Annotation })
            map.addAnnotations(markers.map(Annotation.init))
        }
        coordinator.updateLines(lines, in: map)
        coordinator.updateLaneGround(laneGround, in: map)
        if map.showsUserLocation != showsUserLocation { map.showsUserLocation = showsUserLocation }
        if coordinator.focusID != focus.id {
            let animate = coordinator.focusID != nil && !UIAccessibility.isReduceMotionEnabled
            coordinator.focusID = focus.id
            switch focus.position {
            case .point(let point, let distance):
                if map.userTrackingMode != .none { map.setUserTrackingMode(.none, animated: false) }
                map.setCamera(MKMapCamera(lookingAtCenter: point.value, fromDistance: distance, pitch: 0, heading: 0),
                              animated: animate)
            case .bounds(let coordinates):
                if map.userTrackingMode != .none { map.setUserTrackingMode(.none, animated: false) }
                coordinator.fit(coordinates, in: map, animated: animate)
            case .userLocation:
                if showsUserLocation { map.setUserTrackingMode(.follow, animated: animate) }
            case .following, .browsing:
                if map.userTrackingMode != .none { map.setUserTrackingMode(.none, animated: false) }
            }
        }
        let follows: Bool
        if case .following = focus.position { follows = true } else { follows = false }
        coordinator.navigationCamera.update(navigationFrame, follows: follows, top: topInset, bottom: bottomInset, in: map)
        if !coordinator.navigationCamera.isAnimating { coordinator.advanceTrims(1, in: map) }
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: AtlasMap
        let navigationCamera = AtlasNavigationMapCamera()
        var layer: AtlasMapLayer?
        var showsTerrain = false
        var drivingMap = false
        var showsTraffic = false
        var cloud: AtlasCloudFrame?
        var cloudOverlay: MKTileOverlay?
        var markers: [AtlasMapMarker] = []
        var focusID: UUID?
        private var lines: [AtlasMapLine] = []
        private var lineOverlays: [[MKOverlay]] = []
        private var laneGround: AtlasLaneGround?
        private var pavement: [AtlasLaneGround.Paint] = []
        private var trims: [(line: Line, from: CGFloat, to: CGFloat)] = []

        init(_ parent: AtlasMap) {
            self.parent = parent
            super.init()
            navigationCamera.onInterpolation = { [weak self] fraction, map in self?.advanceTrims(fraction, in: map) }
        }

        @objc func dropPin(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let map = gesture.view as? MKMapView else { return }
            let point = AtlasCoordinate(map.convert(gesture.location(in: map), toCoordinateFrom: map))
            if point.isValid { parent.onDrop(point) }
        }

        @objc func explore(_ gesture: UIGestureRecognizer) {
            if gesture.state == .began, let map = gesture.view as? MKMapView {
                navigationCamera.releaseCamera()
                if map.userTrackingMode != .none { map.setUserTrackingMode(.none, animated: false) }
                parent.onGesture()
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            guard parent.navigationFrame == nil else { return }
            let center = AtlasCoordinate(mapView.centerCoordinate)
            Task { @MainActor [weak self] in
                if center.isValid { self?.parent.onMove(center) }
            }
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let vehicle = navigationCamera.view(for: annotation, in: mapView) { return vehicle }
            guard let annotation = annotation as? Annotation,
                  let view = mapView.dequeueReusableAnnotationView(withIdentifier: "atlas-marker", for: annotation) as? MKMarkerAnnotationView else { return nil }
            let kind = annotation.marker.kind
            view.markerTintColor = kind.color
            view.glyphTintColor = .white
            view.titleVisibility = .hidden
            view.subtitleVisibility = .hidden
            view.displayPriority = kind == .selected ? .required : .defaultHigh
            view.canShowCallout = false
            view.glyphText = nil
            view.glyphImage = nil
            if case .stop(let number) = kind { view.glyphText = String(number) }
            else { view.glyphImage = UIImage(systemName: kind.symbol) }
            view.accessibilityLabel = annotation.title
            return view
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            for view in views where view.annotation is MKUserLocation {
                view.alpha = parent.navigationFrame == nil ? 1 : 0
            }
            navigationCamera.rotateVehicle(in: mapView)
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            navigationCamera.rotateVehicle(in: mapView)
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            guard let annotation = view.annotation as? Annotation else { return }
            mapView.deselectAnnotation(annotation, animated: false)
            parent.onSelect(annotation.marker.place)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let paint = overlay as? AtlasLaneGround.Paint {
                let renderer = MKMultiPolygonRenderer(multiPolygon: paint)
                renderer.fillColor = paint.color
                return renderer
            }
            if let tile = overlay as? MKTileOverlay {
                let renderer = MKTileOverlayRenderer(tileOverlay: tile)
                renderer.alpha = 0.73
                return renderer
            }
            if let tip = overlay as? TurnTip {
                let renderer = MKPolygonRenderer(polygon: tip)
                renderer.fillColor = .white
                renderer.strokeColor = .systemBlue
                renderer.lineWidth = 1.3
                renderer.lineJoin = .round
                return renderer
            }
            if let line = overlay as? Line {
                let renderer = MKPolylineRenderer(polyline: line)
                let border: UIColor = line.style == .turn ? .systemBlue : .white.withAlphaComponent(0.92)
                renderer.strokeColor = line.casing ? border : line.style.color
                renderer.lineWidth = line.style.width + (line.casing ? 3 : 0)
                renderer.strokeStart = line.strokeStart
                if line.style.dashed { renderer.lineDashPattern = [4, 9] }
                renderer.lineCap = .round
                renderer.lineJoin = .round
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func updateLines(_ newLines: [AtlasMapLine], in map: MKMapView) {
            guard lines != newLines else { return }
            // Keep the route on screen between GPS fixes. MapKit can trim a polyline in place.
            let unchanged = zip(lines, newLines).prefix { $0.style == $1.style && $0.points == $1.points }.count
            var nextTrims: [(line: Line, from: CGFloat, to: CGFloat)] = []
            for index in 0..<unchanged where lines[index].startOffset != newLines[index].startOffset {
                for case let line as Line in lineOverlays[index] {
                    nextTrims.append((line, line.strokeStart, line.fraction(at: newLines[index].startOffset)))
                }
            }
            if !nextTrims.isEmpty { trims = nextTrims }
            map.removeOverlays(lineOverlays.dropFirst(unchanged).flatMap { $0 })
            lineOverlays = Array(lineOverlays.prefix(unchanged))
            lines = newLines
            for line in newLines.dropFirst(unchanged) {
                let coordinates = line.points.filter(\.isValid).map(\.value)
                guard coordinates.count > 1 else { lineOverlays.append([]); continue }
                var overlays: [MKOverlay] = [true, false].map { casing in
                    let overlay = Line(coordinates: coordinates, count: coordinates.count)
                    overlay.style = line.style
                    overlay.casing = casing
                    overlay.strokeStart = overlay.fraction(at: line.startOffset)
                    return overlay
                }
                if line.style == .turn, let tip = TurnTip.atEnd(of: coordinates) { overlays.append(tip) }
                if let ground = pavement.first {
                    for overlay in overlays { map.insertOverlay(overlay, below: ground) }
                } else {
                    map.addOverlays(overlays, level: .aboveLabels)
                }
                lineOverlays.append(overlays)
            }
        }

        func updateLaneGround(_ ground: AtlasLaneGround?, in map: MKMapView) {
            guard ground != laneGround else { return }
            map.removeOverlays(pavement)
            laneGround = ground
            pavement = ground?.overlays() ?? []
            map.addOverlays(pavement, level: .aboveLabels)
        }

        func advanceTrims(_ fraction: Double, in map: MKMapView) {
            guard !trims.isEmpty else { return }
            for (line, start, end) in trims {
                let value = start + (end - start) * fraction
                line.strokeStart = end >= start ? max(line.strokeStart, value) : value
                (map.renderer(for: line) as? MKPolylineRenderer)?.strokeStart = line.strokeStart
            }
            if fraction >= 1 { trims.removeAll(keepingCapacity: true) }
        }

        func mapView(_ mapView: MKMapView, didUpdate userLocation: MKUserLocation) {
            guard let location = userLocation.location else { return }
            Task { @MainActor [weak self] in self?.parent.onLocation(location) }
        }

        func fit(_ coordinates: [AtlasCoordinate], in map: MKMapView, animated: Bool) {
            let points = coordinates.filter(\.isValid).map { MKMapPoint($0.value) }
            guard let first = points.first else { return }
            let worldWidth = MKMapRect.world.width
            let rect = points.reduce(MKMapRect.null) { rect, point in
                let wrapped = first.x + (point.x - first.x).remainder(dividingBy: worldWidth)
                return rect.union(MKMapRect(x: wrapped, y: point.y, width: 1, height: 1))
            }
            let minSpan = MKMapPointsPerMeterAtLatitude(first.coordinate.latitude) * 400
            let expanded = rect.insetBy(dx: -max(0, minSpan - rect.width) / 2, dy: -max(0, minSpan - rect.height) / 2)
            let bottom = min(max(62, parent.bottomInset + 18), max(62, map.bounds.height * 0.4))
            let top = min(max(80, parent.topInset + 8), max(80, map.bounds.height * 0.4))
            map.setVisibleMapRect(expanded, edgePadding: UIEdgeInsets(top: top, left: 46, bottom: bottom, right: 54), animated: animated)
        }
    }

    private final class Annotation: NSObject, MKAnnotation {
        let marker: AtlasMapMarker
        var coordinate: CLLocationCoordinate2D { marker.place.coordinate.value }
        var title: String? { marker.place.name }
        init(_ marker: AtlasMapMarker) { self.marker = marker }
    }

    private final class Line: MKPolyline {
        var style = AtlasMapLine.Style.route
        var casing = false
        var strokeStart: CGFloat = 0

        func fraction(at offset: Double) -> CGFloat {
            guard offset > 0 else { return 0 }
            let segment = min(Int(offset), pointCount - 1)
            let start = location(atPointIndex: segment)
            let end = location(atPointIndex: min(segment + 1, pointCount - 1))
            return start + (end - start) * (offset - Double(segment))
        }
    }

    private final class TurnTip: MKPolygon {
        static func atEnd(of coordinates: [CLLocationCoordinate2D]) -> TurnTip? {
            guard let end = coordinates.last else { return nil }
            let tip = MKMapPoint(end)
            guard let approach = coordinates.dropLast().reversed().lazy.map(MKMapPoint.init).first(where: { $0.distance(to: tip) > 2 }) else { return nil }
            let dx = (tip.x - approach.x).remainder(dividingBy: MKMapRect.world.width)
            let dy = tip.y - approach.y
            let scale = MKMapPointsPerMeterAtLatitude(end.latitude) / hypot(dx, dy)
            let x = dx * scale, y = dy * scale
            let vertices = [MKMapPoint(x: tip.x + 5 * x, y: tip.y + 5 * y),
                            MKMapPoint(x: tip.x - 4 * x + 5 * y, y: tip.y - 4 * y - 5 * x),
                            MKMapPoint(x: tip.x - 4 * x - 5 * y, y: tip.y - 4 * y + 5 * x)]
            return TurnTip(points: vertices, count: vertices.count)
        }
    }
}
