import SwiftUI
import WebKit
import MapKit

/// Only the explicit simulator can show synthetic signal phases or speed advice.
struct AtlasStreetScene: UIViewRepresentable {
    enum Source {
        case demo
        case guidance([String: Any], AtlasStreetMap.Area)
    }
    let source: Source
    let onReady: () -> Void
    let onFailure: () -> Void

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: AtlasStreetScene
        var loaded = false
        var last: Data?
        var sentArea: String?
        var active = true
        init(_ parent: AtlasStreetScene) { self.parent = parent }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard active, message.frameInfo.isMainFrame, let web = message.webView else { return }
            switch message.body as? String {
            case "loaded": loaded = true; send(to: web)
            case "ready": parent.onReady()
            case "failed": fail()
            default: break
            }
        }

        func send(to web: WKWebView) {
            guard active, loaded, case let .guidance(frame, area) = parent.source else { return }
            var sample = frame
            if sentArea != area.query.key {
                sample["features"] = area.features
                sentArea = area.query.key
            }
            guard let data = try? JSONSerialization.data(withJSONObject: sample, options: .sortedKeys) else {
                DispatchQueue.main.async { self.fail() }
                return
            }
            guard data != last else { return }
            last = data
            let json = String(decoding: data, as: UTF8.self)
            web.evaluateJavaScript("window.atlasUpdate(" + json + ")") { [weak self] _, error in
                if error != nil { self?.fail() }
            }
        }

        func fail() {
            guard active else { return }
            active = false
            parent.onFailure()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail() }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let controller = config.userContentController
        let mode: String
        switch source {
        case .demo: mode = "window.atlasMode = 'demo'"
        case .guidance: mode = "window.atlasMode = 'live'"
        }
        controller.addUserScript(WKUserScript(source: mode, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let coordinator = context.coordinator
        controller.add(coordinator, name: "atlas")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = coordinator
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.isScrollEnabled = false
        web.isOpaque = false
        web.backgroundColor = .clear
        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "AtlasDrive") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            DispatchQueue.main.async { coordinator.fail() }
        }
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.send(to: web)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.active = false
        web.configuration.userContentController.removeScriptMessageHandler(forName: "atlas")
        web.navigationDelegate = nil
        web.stopLoading()
    }

    static func live(_ guidance: AtlasGuidance, skin: AtlasDriveSkin, area: AtlasStreetMap.Area,
                     showsLanes: Bool, diagram: AtlasLaneDiagram?,
                     speed: Double, symbol: String) -> Source? {
        guard let window = guidance.streetWindow, let update = guidance.update,
              let route = guidance.route, let pose = guidance.pose else { return nil }
        let turn: String
        switch symbol {
        case "arrow.turn.up.left": turn = "left"
        case "arrow.turn.up.right": turn = "right"
        case "arrow.up.left": turn = "slightLeft"
        case "arrow.up.right": turn = "slightRight"
        case "arrow.uturn.down": turn = "reverse"
        case "arrow.trianglehead.clockwise": turn = "circle"
        case "flag.checkered": turn = "flag"
        default: turn = "straight"
        }
        let lanes: [String] = (diagram?.lanes ?? []).map { lane in
            (lane.highlighted ? "*" : "") + lane.arrows.map(\.rawValue).joined(separator: "|")
        }
        let hasApproach = diagram?.carriageway.isEmpty == false && guidance.laneJunction != nil
        let approach: [[Double]] = (diagram?.carriageway ?? []).map { coordinate in
            let p = MKMapPoint((area.query.shifted ? AtlasGCJ02.offset(coordinate) : coordinate).value)
            return [(p.x - area.origin.x) * window.scale, (p.y - area.origin.y) * window.scale]
        }
        let maneuver = guidance.nextManeuver
        let road = maneuver?.roadName ?? maneuver?.roadAfterTurn.map { "前方 · " + $0 } ?? ""
        let sections: [[Any]] = guidance.trafficSections.map { [$0.status.rawValue, $0.distance] }
        return .guidance([
            "key": window.key, "base": window.base, "progress": window.progress, "points": window.points,
            "time": pose.timestamp.timeIntervalSince1970, "reduce": UIAccessibility.isReduceMotionEnabled,
            "approach": approach, "junction": hasApproach ? window.turn : -1000, "lanes": lanes,
            "streetTraffic": guidance.streetTraffic, "refreshed": guidance.trafficIsLive,
            "turnAt": window.turn, "sections": sections, "areaKey": area.query.key,
            "showLanes": showsLanes, "offsetX": (area.origin.x - window.origin.x) * window.scale,
            "offsetZ": (area.origin.y - window.origin.y) * window.scale,
            "night": skin.isNight, "warm": skin.light == .dawn || skin.light == .dusk,
            "phase": skin.light.rawValue, "sky": skin.sky.rawValue, "festival": skin.festival?.rawValue ?? "",
            "guide": hex(skin.guide), "glow": hex(skin.glow), "car": hex(skin.carPaint),
            "horizon": hex(skin.horizon), "panel": hex(UIColor(skin.panel)),
            "speed": speed.isFinite ? speed : -1, "turn": turn, "next": update.nextDistance ?? update.remainingDistance,
            "remaining": update.remainingDistance, "total": max(1, route.distance),
            "instruction": update.instruction, "road": road
        ], area)
    }

    private static func hex(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02x%02x%02x", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}

struct AtlasStreetDemo: View {
    @Environment(\.dismiss) private var dismiss
    @State private var ready = false
    @State private var failed = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if failed {
                ContentUnavailableView("无法启动三维渲染", systemImage: "view.3d",
                                       description: Text("请检查设备是否支持 WebGL 2。"))
            } else {
                AtlasStreetScene(source: .demo, onReady: { ready = true }, onFailure: { failed = true })
                    .ignoresSafeArea()
                    .task {
                        try? await Task.sleep(for: .seconds(12))
                        if !Task.isCancelled && !ready { failed = true }
                    }
                if !ready { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark").bold().frame(width: 44, height: 44)
                    .background(.black.opacity(0.68), in: Circle())
            }
            .accessibilityLabel("关闭模拟驾驶")
            .padding(.trailing, 10)
            .padding(.top, 5)
        }
        .preferredColorScheme(.dark)
    }
}
