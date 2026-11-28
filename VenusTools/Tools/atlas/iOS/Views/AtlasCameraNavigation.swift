import ARKit
import AVFoundation
import MapKit
import RealityKit
import SwiftUI

struct AtlasCameraNavigation: View {
    let location: CLLocation?
    let route: [AtlasCoordinate]
    @Environment(\.scenePhase) private var scenePhase
    @State private var cameraAllowed: Bool?
    @State private var status = AtlasCameraStatus.starting

    var body: some View {
        ZStack {
            if cameraAllowed == true, ARWorldTrackingConfiguration.isSupported {
                AtlasCameraSurface(location: location, route: route, active: scenePhase == .active) { status = $0 }
                    .opacity(status == .unavailable ? 0 : 1)
            }
            if let label = statusLabel {
                HStack(spacing: 8) {
                    if case .turn(let degrees) = status {
                        Image(systemName: "location.north.fill").rotationEffect(.degrees(Double(degrees)))
                    } else {
                        Image(systemName: "viewfinder")
                    }
                    Text(label)
                }
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .padding(.horizontal, 15)
                .padding(.vertical, 10)
                .background(.black.opacity(0.76), in: Capsule())
                .padding(.horizontal, 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .task(id: scenePhase) {
            guard scenePhase == .active, ARWorldTrackingConfiguration.isSupported else { return }
            let authorization = AVCaptureDevice.authorizationStatus(for: .video)
            let allowed: Bool
            if authorization == .notDetermined {
                allowed = await AVCaptureDevice.requestAccess(for: .video)
            } else {
                allowed = authorization == .authorized
            }
            if !Task.isCancelled { cameraAllowed = allowed }
        }
    }

    private var statusLabel: String? {
        if !ARWorldTrackingConfiguration.isSupported { return "当前设备无法使用 AR，地图导航仍可用" }
        if cameraAllowed == false { return "请在系统设置中允许 Venus 使用相机" }
        switch status {
        case .starting: return "正在启动相机"
        case .location: return "正在等待精确定位"
        case .tracking: return "缓慢移动手机以校准方向"
        case .offRoute: return "靠近路线后显示 AR 指引"
        case .turn: return "朝箭头方向转动手机"
        case .end: return "前方即将到达本段终点"
        case .unavailable: return "相机暂不可用，地图导航仍可用"
        case .ready: return nil
        }
    }
}

private enum AtlasCameraStatus: Equatable {
    case starting, location, tracking, offRoute, turn(Int), end, unavailable, ready
}

private struct AtlasCameraSurface: UIViewRepresentable {
    let location: CLLocation?
    let route: [AtlasCoordinate]
    let active: Bool
    let onStatus: (AtlasCameraStatus) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onStatus: onStatus) }

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        view.session.delegateQueue = .main
        view.session.delegate = context.coordinator
        context.coordinator.view = view
        return view
    }

    func updateUIView(_ view: ARView, context: Context) {
        let coordinator = context.coordinator
        coordinator.location = location
        coordinator.route = route
        coordinator.onStatus = onStatus
        coordinator.setActive(active, session: view.session)
    }

    static func dismantleUIView(_ view: ARView, coordinator: Coordinator) {
        view.session.delegate = nil
        view.session.pause()
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency ARSessionDelegate {
        private struct Alignment {
            let reference: MKMapPoint
            let metersPerPoint: Double
            var worldOrigin: SIMD3<Float>

            func offset(_ coordinate: CLLocationCoordinate2D) -> SIMD2<Float> {
                let point = MKMapPoint(coordinate)
                let east = (point.x - reference.x).remainder(dividingBy: MKMapRect.world.width)
                return SIMD2(Float(east * metersPerPoint), Float((point.y - reference.y) * metersPerPoint))
            }
        }

        private struct Sample {
            let point: SIMD2<Float>
            let direction: SIMD2<Float>
        }

        var location: CLLocation?
        var route: [AtlasCoordinate] = []
        var onStatus: (AtlasCameraStatus) -> Void
        weak var view: ARView?
        private var routeAnchor: AnchorEntity?
        private let arrows = (0..<9).map { Coordinator.arrow(isNearest: $0 == 0) }
        private var isActive = false
        private var status = AtlasCameraStatus.starting
        private var processedTime = TimeInterval.zero
        private var lastFixTime: Date?
        private var lastFixAccuracy: CLLocationAccuracy = 0
        private var lastFixPosition: SIMD3<Float>?
        private var cameraHistory: [(timestamp: TimeInterval, position: SIMD3<Float>)] = []
        private var alignment: Alignment?

        init(onStatus: @escaping (AtlasCameraStatus) -> Void) {
            self.onStatus = onStatus
            super.init()
        }

        func setActive(_ value: Bool, session: ARSession) {
            guard value != isActive else { return }
            isActive = value
            if value { start(session) }
            else {
                session.pause()
                hideArrows()
            }
        }

        private func start(_ session: ARSession) {
            alignment = nil
            lastFixTime = nil
            lastFixPosition = nil
            processedTime = 0
            cameraHistory = []
            hideArrows()
            if let routeAnchor { view?.scene.removeAnchor(routeAnchor) }
            let config = ARWorldTrackingConfiguration()
            config.worldAlignment = .gravityAndHeading
            session.run(config, options: [.resetTracking, .removeExistingAnchors])
            let nextAnchor = AnchorEntity(world: SIMD3<Float>.zero)
            arrows.forEach { nextAnchor.addChild($0) }
            view?.scene.addAnchor(nextAnchor)
            routeAnchor = nextAnchor
        }

        func session(_ session: ARSession, didUpdate frame: ARFrame) {
            guard isActive, frame.timestamp - processedTime >= 0.12 else { return }
            processedTime = frame.timestamp
            guard case .normal = frame.camera.trackingState else { fail(.tracking); return }
            let matrix = frame.camera.transform
            let cameraPosition = SIMD3(matrix.columns.3.x, matrix.columns.3.y, matrix.columns.3.z)
            cameraHistory.append((frame.timestamp, cameraPosition))
            cameraHistory.removeAll { frame.timestamp - $0.timestamp > 6 }
            guard let location else { fail(.location); return }
            if (0...28).contains(location.horizontalAccuracy), CLLocationCoordinate2DIsValid(location.coordinate),
               lastFixTime != location.timestamp, abs(location.timestamp.timeIntervalSinceNow) <= 10 {
                let age = max(0, Date().timeIntervalSince(location.timestamp))
                let timestamp = frame.timestamp - age
                let measuredAt = cameraHistory.min(by: { abs($0.timestamp - timestamp) < abs($1.timestamp - timestamp) })?.position ?? cameraPosition
                updateAlignment(measuredAt: measuredAt, location: location)
                lastFixTime = location.timestamp
                lastFixAccuracy = location.horizontalAccuracy
                lastFixPosition = measuredAt
            }
            guard let alignment, let lastFixPosition, let lastFixTime,
                  Date().timeIntervalSince(lastFixTime) < 15 || simd_distance(lastFixPosition, cameraPosition) < 35 else {
                fail(.location)
                return
            }
            let worldAtCamera = cameraPosition - alignment.worldOrigin
            let cameraOnMap = SIMD2(worldAtCamera.x, worldAtCamera.z)
            let path = route.lazy.filter(\.isValid).map { alignment.offset($0.value) }
            guard let nearest = Self.nearest(to: cameraOnMap, on: Array(path)),
                  nearest.distance <= Float(max(14, lastFixAccuracy + 7)) else { fail(.offRoute); return }
            guard let target = nearest.samples.first else { fail(.end); return }
            let floor = alignment.worldOrigin.y - 1.55
            for (index, arrow) in arrows.enumerated() {
                guard nearest.samples.indices.contains(index) else { arrow.isEnabled = false; continue }
                let sample = nearest.samples[index]
                arrow.position = SIMD3(alignment.worldOrigin.x + sample.point.x, floor + 0.04, alignment.worldOrigin.z + sample.point.y)
                arrow.orientation = simd_quatf(angle: -atan2(sample.direction.x, -sample.direction.y), axis: SIMD3(0, 1, 0))
                arrow.isEnabled = true
            }
            let targetVector = target.point - cameraOnMap
            let cameraHeading = atan2(-matrix.columns.2.x, matrix.columns.2.z)
            let targetHeading = atan2(targetVector.x, -targetVector.y)
            let difference = Double((targetHeading - cameraHeading).remainder(dividingBy: 2 * .pi)) * 180 / .pi
            publish(abs(difference) > 42 ? .turn(Int((difference / 15).rounded()) * 15) : .ready)
        }

        func session(_ session: ARSession, didFailWithError error: Error) {
            fail(.unavailable)
        }

        func sessionWasInterrupted(_ session: ARSession) { fail(.tracking) }

        func sessionInterruptionEnded(_ session: ARSession) {
            if isActive { start(session) }
        }

        private func updateAlignment(measuredAt camera: SIMD3<Float>, location: CLLocation) {
            guard var current = alignment else {
                alignment = Alignment(reference: MKMapPoint(location.coordinate),
                                      metersPerPoint: MKMetersPerMapPointAtLatitude(location.coordinate.latitude),
                                      worldOrigin: camera)
                return
            }
            let offset = current.offset(location.coordinate)
            let correction = SIMD2(camera.x - current.worldOrigin.x, camera.z - current.worldOrigin.z) - offset
            let uncertainty = max(3, Float(location.horizontalAccuracy) * 0.55)
            if simd_length(correction) > uncertainty {
                current.worldOrigin.x += min(5, max(-5, correction.x)) * 0.24
                current.worldOrigin.z += min(5, max(-5, correction.y)) * 0.24
            }
            current.worldOrigin.y += (camera.y - current.worldOrigin.y) * 0.2
            alignment = current
        }

        private static func nearest(to user: SIMD2<Float>, on points: [SIMD2<Float>]) -> (distance: Float, samples: [Sample])? {
            var nearest: (index: Int, point: SIMD2<Float>, distance: Float)?
            for (index, pair) in zip(points, points.dropFirst()).enumerated() {
                let delta = pair.1 - pair.0
                let lengthSquared = simd_dot(delta, delta)
                guard lengthSquared > 0.01 else { continue }
                let fraction = min(1, max(0, simd_dot(user - pair.0, delta) / lengthSquared))
                let match = pair.0 + delta * fraction
                let distance = simd_distance(user, match)
                if distance < (nearest?.distance ?? .infinity) { nearest = (index, match, distance) }
            }
            guard let nearest else { return nil }
            var samples: [Sample] = []
            var start = nearest.point
            var nextMark: Float = 5
            for end in points.dropFirst(nearest.index + 1) {
                let delta = end - start
                let meters = simd_length(delta)
                if meters > 0.01 {
                    let direction = delta / meters
                    while nextMark <= meters, samples.count < 9 {
                        samples.append(Sample(point: start + direction * nextMark, direction: direction))
                        nextMark += 5
                    }
                    nextMark -= meters
                }
                if samples.count >= 9 { break }
                start = end
            }
            return (nearest.distance, samples)
        }

        private static func arrow(isNearest: Bool) -> Entity {
            let entity = Entity()
            let color = isNearest ? UIColor.white : UIColor(red: 0.28, green: 0.98, blue: 0.89, alpha: 1)
            let material = UnlitMaterial(color: color)
            let base = UnlitMaterial(color: UIColor(red: 0.02, green: 0.25, blue: 0.24, alpha: 1))
            func stripe(at point: SIMD3<Float>, angle: Float, length: Float) {
                let outline = ModelEntity(mesh: .generateBox(width: 0.26, height: 0.048, depth: length + 0.1), materials: [base])
                outline.position = point
                outline.orientation = simd_quatf(angle: angle, axis: SIMD3(0, 1, 0))
                let fill = ModelEntity(mesh: .generateBox(width: 0.14, height: 0.017, depth: length), materials: [material])
                fill.position.y = 0.026
                outline.addChild(fill)
                entity.addChild(outline)
            }
            stripe(at: SIMD3(0, 0, 0.07), angle: 0, length: 0.83)
            stripe(at: SIMD3(-0.22, 0, -0.23), angle: -.pi / 4, length: 0.63)
            stripe(at: SIMD3(0.22, 0, -0.23), angle: .pi / 4, length: 0.63)
            entity.isEnabled = false
            return entity
        }

        private func hideArrows() { arrows.forEach { $0.isEnabled = false } }

        private func fail(_ state: AtlasCameraStatus) {
            hideArrows()
            publish(state)
        }

        private func publish(_ state: AtlasCameraStatus) {
            guard status != state else { return }
            status = state
            onStatus(state)
        }
    }
}
