import MapKit

@MainActor
final class AtlasNavigationMapCamera: NSObject {
    struct Frame: Equatable {
        let pose: AtlasGuidance.Pose
        let distance: Double
        let pitch: CGFloat
        let driving: Bool
        var heading: Double { pitch > 0 ? pose.heading : 0 }
    }

    private final class Vehicle: NSObject, MKAnnotation {
        @objc dynamic var coordinate: CLLocationCoordinate2D
        let driving: Bool
        init(at coordinate: CLLocationCoordinate2D, driving: Bool) { self.coordinate = coordinate; self.driving = driving }
    }

    private struct Camera {
        var center: MKMapPoint
        var distance: Double
        var heading: Double
        var pitch: CGFloat

        init(_ camera: MKMapCamera) {
            center = MKMapPoint(camera.centerCoordinate)
            distance = max(1, camera.centerCoordinateDistance)
            heading = camera.heading
            pitch = camera.pitch
        }
    }

    private weak var map: MKMapView?
    private var vehicle: Vehicle?
    private var heading = 0.0
    private var lastFrame: Frame?
    private var follows = false
    private var anchor = CGPoint.zero
    private var startPoint = MKMapPoint()
    private var endPoint = MKMapPoint()
    private var startHeading = 0.0
    private var startCamera: Camera?
    private var endCamera: Camera?
    private var cameraStartFraction = 0.0
    private var fixCadence: CFTimeInterval = 1
    private var started: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0
    private var easesTransition = false
    private var displayLink: CADisplayLink?
    var onInterpolation: ((Double, MKMapView) -> Void)?
    var isAnimating: Bool { displayLink != nil }

    func reset(in map: MKMapView) {
        displayLink?.invalidate()
        displayLink = nil
        if let vehicle { map.removeAnnotation(vehicle) }
        vehicle = nil
        lastFrame = nil
        fixCadence = 1
        follows = false
        map.view(for: map.userLocation)?.alpha = 1
    }

    func releaseCamera() {
        follows = false
        startCamera = nil
        endCamera = nil
    }

    func update(_ frame: Frame?, follows: Bool, top: CGFloat, bottom: CGFloat, in map: MKMapView) {
        guard let frame else {
            if vehicle != nil { reset(in: map) }
            return
        }
        guard map.bounds.height > 0, map.bounds.width > 0 else { return }
        self.map = map
        let height = map.bounds.height
        let upper = min(top, height * 0.4)
        let lower = min(bottom, height * 0.35)
        let fraction = height < 200 ? 0.52 : frame.driving && frame.pitch > 0 ? 0.81 : 0.70
        let anchor = CGPoint(x: map.bounds.midX, y: upper + max(0, height - upper - lower) * fraction)
        let previous = lastFrame
        if let previous, previous.pose.coordinate == frame.pose.coordinate, previous.pose.heading == frame.pose.heading,
           previous.distance == frame.distance, previous.pitch == frame.pitch, previous.driving == frame.driving,
           self.follows == follows, self.anchor == anchor { lastFrame = frame; return }
        // A new instruction can resize the banner between fixes. Retarget only the camera
        // so the vehicle and its route trim keep advancing on the original GPS interval.
        if let previous, displayLink != nil, previous.pose == frame.pose, self.follows == follows,
           previous.driving == frame.driving, (previous.pitch == 0) == (frame.pitch == 0) {
            self.anchor = anchor
            lastFrame = frame
            if follows {
                startCamera = Camera(map.camera)
                endCamera = targetCamera(frame, in: map)
                cameraStartFraction = progress(at: CACurrentMediaTime())
            }
            return
        }
        let first = vehicle == nil
        let recentering = !self.follows && follows
        self.follows = follows
        self.anchor = anchor
        if first {
            let vehicle = Vehicle(at: frame.pose.coordinate.value, driving: frame.driving)
            self.vehicle = vehicle
            heading = frame.pose.heading
            map.addAnnotation(vehicle)
        }
        map.view(for: map.userLocation)?.alpha = 0
        guard let vehicle else { return }
        startPoint = MKMapPoint(vehicle.coordinate)
        endPoint = MKMapPoint(frame.pose.coordinate.value)
        startHeading = heading
        lastFrame = frame
        startCamera = follows ? Camera(map.camera) : nil
        endCamera = follows ? targetCamera(frame, in: map) : nil
        cameraStartFraction = 0
        let jump = startPoint.distance(to: endPoint) > 400
        let interval = previous.map { frame.pose.timestamp.timeIntervalSince($0.pose.timestamp) } ?? 1
        if interval >= 0.4 { fixCadence = min(1.4, interval) }
        easesTransition = recentering || (previous?.pitch == 0) != (frame.pitch == 0)
        let moving = startPoint.distance(to: endPoint) > 0.25
        duration = first || jump || UIAccessibility.isReduceMotionEnabled ? 0 :
            easesTransition ? 0.48 : moving ? fixCadence + 0.05 : 0.32
        started = CACurrentMediaTime()
        if duration == 0 {
            displayLink?.invalidate()
            displayLink = nil
            render(1)
            return
        }
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        let rate = Float(min(60, map.window?.windowScene?.screen.maximumFramesPerSecond ?? 60))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, rate), maximum: rate, preferred: rate)
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    private func targetCamera(_ frame: Frame, in map: MKMapView) -> Camera {
        let current = Camera(map.camera)
        var result = current
        result.distance = frame.distance
        result.pitch = frame.pitch
        result.heading = frame.heading
        let metersPerPoint = MKMetersPerMapPointAtLatitude(frame.pose.coordinate.latitude)
        let verticalOffset = (anchor.y / map.bounds.height - 0.5) * frame.distance * 0.72 / metersPerPoint
        let radians = frame.heading * .pi / 180
        result.center = MKMapPoint(x: endPoint.x + sin(radians) * verticalOffset,
                                   y: endPoint.y - cos(radians) * verticalOffset)
        // Reuse the map's actual perspective projection at the anchor as zoom and bearing change.
        if abs(current.pitch - frame.pitch) < 4, current.distance < frame.distance * 3,
           current.distance > frame.distance / 3 {
            let atAnchor = MKMapPoint(map.convert(anchor, toCoordinateFrom: map))
            let scale = frame.distance / current.distance
            let dx = (current.center.x - atAnchor.x).remainder(dividingBy: MKMapRect.world.width) * scale
            let dy = (current.center.y - atAnchor.y) * scale
            let turn = (frame.heading - current.heading) * .pi / 180
            if hypot(dx, dy) * metersPerPoint < frame.distance {
                result.center = MKMapPoint(x: endPoint.x + dx * cos(turn) - dy * sin(turn),
                                           y: endPoint.y + dx * sin(turn) + dy * cos(turn))
            }
        }
        return result
    }

    private func progress(at time: CFTimeInterval) -> Double {
        let t = min(1, max(0, (time - started) / duration))
        return easesTransition ? t * t * (3 - 2 * t) : t
    }

    @objc private func tick(_ link: CADisplayLink) {
        let t = progress(at: link.targetTimestamp)
        render(t)
        if t >= 1 {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    private func render(_ t: Double) {
        guard let frame = lastFrame, let map, let vehicle else { return }
        vehicle.coordinate = interpolate(startPoint, endPoint, t).coordinate
        onInterpolation?(t, map)
        heading = startHeading + (frame.pose.heading - startHeading).remainder(dividingBy: 360) * t
        if let from = startCamera, let to = endCamera {
            let f = t >= 1 ? 1 : max(0, (t - cameraStartFraction) / max(0.001, 1 - cameraStartFraction))
            let distance = from.distance * pow(to.distance / from.distance, f)
            let bearing = from.heading + (to.heading - from.heading).remainder(dividingBy: 360) * f
            let camera = MKMapCamera(lookingAtCenter: interpolate(from.center, to.center, f).coordinate,
                                     fromDistance: distance, pitch: from.pitch + (to.pitch - from.pitch) * f, heading: bearing)
            map.setCamera(camera, animated: false)
            if t == 1 {
                let actual = map.convert(vehicle.coordinate, toPointTo: map)
                if hypot(actual.x - anchor.x, actual.y - anchor.y) > 2 {
                    let underAnchor = MKMapPoint(map.convert(anchor, toCoordinateFrom: map))
                    let center = MKMapPoint(camera.centerCoordinate)
                    camera.centerCoordinate = MKMapPoint(x: center.x + (endPoint.x - underAnchor.x).remainder(dividingBy: MKMapRect.world.width),
                                                         y: center.y + endPoint.y - underAnchor.y).coordinate
                    map.setCamera(camera, animated: false)
                }
            }
        }
        rotateVehicle(in: map)
    }

    private func interpolate(_ a: MKMapPoint, _ b: MKMapPoint, _ t: Double) -> MKMapPoint {
        let world = MKMapRect.world.width
        let x = (a.x + (b.x - a.x).remainder(dividingBy: world) * t).truncatingRemainder(dividingBy: world)
        return MKMapPoint(x: x < 0 ? x + world : x, y: a.y + (b.y - a.y) * t)
    }

    func rotateVehicle(in map: MKMapView) {
        guard let vehicle, let view = map.view(for: vehicle) else { return }
        view.transform = CGAffineTransform(rotationAngle: (heading - map.camera.heading) * .pi / 180)
    }

    func view(for annotation: MKAnnotation, in map: MKMapView) -> MKAnnotationView? {
        guard let vehicle = annotation as? Vehicle else { return nil }
        let id = "atlas-navigation-vehicle"
        let view = map.dequeueReusableAnnotationView(withIdentifier: id) ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
        view.annotation = annotation
        view.image = vehicle.driving ? Self.driveArrow : Self.arrow
        view.isEnabled = false
        view.displayPriority = .required
        view.zPriority = .max
        view.layer.shadowColor = (vehicle.driving ? UIColor.systemCyan : UIColor.black).cgColor
        view.layer.shadowOffset = CGSize(width: 0, height: 2)
        view.layer.shadowOpacity = vehicle.driving ? 0.7 : 0.24
        view.layer.shadowRadius = vehicle.driving ? 5 : 3
        view.accessibilityLabel = "当前位置"
        return view
    }

    private static let driveArrow = UIGraphicsImageRenderer(size: CGSize(width: 50, height: 54)).image { _ in
        let apex = CGPoint(x: 25, y: 3), left = CGPoint(x: 5, y: 46), right = CGPoint(x: 45, y: 46)
        let ridge = CGPoint(x: 25, y: 35)
        let hull = UIBezierPath()
        hull.move(to: apex); hull.addLine(to: left); hull.addLine(to: ridge); hull.addLine(to: right); hull.close()
        hull.lineJoinStyle = .round
        hull.lineWidth = 4
        UIColor.white.setStroke()
        hull.stroke()
        UIColor(red: 0.07, green: 0.44, blue: 0.96, alpha: 1).setFill()
        hull.fill()
        let facet = UIBezierPath()
        facet.move(to: apex); facet.addLine(to: left); facet.addLine(to: ridge); facet.close()
        UIColor(red: 0.24, green: 0.86, blue: 1, alpha: 1).setFill()
        facet.fill()
    }

    private static let arrow = UIGraphicsImageRenderer(size: CGSize(width: 42, height: 42)).image { _ in
        UIColor.white.setFill()
        UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 40, height: 40)).fill()
        let left = UIBezierPath()
        left.move(to: CGPoint(x: 21, y: 4))
        left.addLine(to: CGPoint(x: 6, y: 33))
        left.addLine(to: CGPoint(x: 21, y: 27))
        left.close()
        UIColor(red: 0.23, green: 0.64, blue: 1, alpha: 1).setFill()
        left.fill()
        let right = UIBezierPath()
        right.move(to: CGPoint(x: 21, y: 4))
        right.addLine(to: CGPoint(x: 36, y: 33))
        right.addLine(to: CGPoint(x: 21, y: 27))
        right.close()
        UIColor(red: 0.05, green: 0.32, blue: 0.83, alpha: 1).setFill()
        right.fill()
    }
}
