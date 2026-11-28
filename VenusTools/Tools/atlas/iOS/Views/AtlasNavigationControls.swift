// Adapted from Ferrostar at 83cb03a96ad7239938f1a9fee4075458677d6165.
// CameraControlState, NavigationCameraControlResolver, NavigationUICameraButton, TripProgressView.
// Copyright (c) 2023, Stadia Maps, Inc. Licensed under BSD-3-Clause.
// See ../../ThirdParty/Ferrostar-LICENSE.txt.

import MapKit
import SwiftUI

struct AtlasDriveAppearance: PreferenceKey {
    static let defaultValue: ColorScheme? = nil
    static func reduce(value: inout ColorScheme?, nextValue: () -> ColorScheme?) {
        value = nextValue() ?? value
    }
}

enum AtlasNavigationCameraControl {
    case hidden
    case showRecenter(() -> Void)
    case showCurrentLocation(() -> Void)
    case showRouteOverview(() -> Void)

    static func resolve(
        isNavigating: Bool,
        isInOverview: Bool,
        isFollowingUser: Bool,
        recenterToFollowMode: @escaping () -> Void,
        showRouteOverview: (() -> Void)?
    ) -> Self {
        guard isNavigating else { return .hidden }
        if isInOverview { return .showRecenter(recenterToFollowMode) }
        if !isFollowingUser { return .showCurrentLocation(recenterToFollowMode) }
        guard let showRouteOverview else { return .hidden }
        return .showRouteOverview(showRouteOverview)
    }

    var systemImageName: String {
        switch self {
        case .hidden, .showRecenter: "location.north.fill"
        case .showCurrentLocation: "location.fill"
        case .showRouteOverview: "point.bottomleft.forward.to.point.topright.scurvepath"
        }
    }
}

struct AtlasNavigationCameraButton: View {
    let state: AtlasNavigationCameraControl

    var body: some View {
        switch state {
        case .hidden: EmptyView()
        case .showRouteOverview(let action):
            button("全览", action: action, prominent: false)
        case .showRecenter(let action), .showCurrentLocation(let action):
            button("回到导航", action: action, prominent: true)
        }
    }

    private func button(_ title: String, action: @escaping () -> Void, prominent: Bool) -> some View {
        Button(action: action) {
            Label(title, systemImage: state.systemImageName)
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 13)
                .frame(minHeight: 44)
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .background(prominent ? AtlasNavigationStyle.blue : Color(uiColor: .systemBackground),
                            in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }
}

enum AtlasNavigationStyle {
    static let ice = Color(red: 0.43, green: 0.90, blue: 1)
    static let blue = Color(red: 0.08, green: 0.36, blue: 0.82)
    static let banner = Color(red: 0.095, green: 0.12, blue: 0.17)
}

struct AtlasTripProgressView<Options: View>: View {
    let distance: Double
    let duration: TimeInterval
    let arrived: Bool
    let onExit: () -> Void
    @ViewBuilder var options: () -> Options

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onExit) {
                control(arrived ? "完成" : "退出", symbol: arrived ? "checkmark" : "xmark")
            }
            .accessibilityLabel(arrived ? "完成导航" : "退出导航")
            Divider().frame(height: 32)
            VStack(spacing: 3) {
                if arrived {
                    Label("已到达目的地", systemImage: "flag.checkered").font(.headline)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) { measurements }
                        VStack(spacing: 1) { measurements }
                    }
                    if duration.isFinite {
                        Text("预计 \(Date.now.addingTimeInterval(max(0, duration)).formatted(date: .omitted, time: .shortened)) 到达")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .monospacedDigit()
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            if !arrived {
                Divider().frame(height: 32)
                Menu(content: options) { control("更多", symbol: "ellipsis") }
                    .accessibilityLabel("导航选项")
            }
        }
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 15))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
    }

    @ViewBuilder private var measurements: some View {
        Text(timeLabel)
            .font(.headline.weight(.bold)).fixedSize()
        Text(distance.isFinite ? (distance >= 1000 ?
             "\((distance / 1000).formatted(.number.precision(.fractionLength(0...1)))) 公里" :
             "\(max(0, distance).formatted(.number.precision(.fractionLength(0)))) 米") : "—")
            .font(.subheadline.weight(.medium)).fixedSize()
    }

    private var timeLabel: String {
        guard duration.isFinite, duration >= 0, duration < Double(Int.max) else { return "—" }
        let minutes = Int(ceil(duration / 60))
        if minutes < 60 { return "\(minutes) 分钟" }
        return minutes % 60 == 0 ? "\(minutes / 60) 小时" : "\(minutes / 60) 小时 \(minutes % 60) 分"
    }

    private func control(_ title: String, symbol: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
            Text(title).font(.caption2.weight(.medium))
        }
        .frame(minWidth: 48, minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct AtlasJunctionPreview: View {
    let junction: AtlasGuidance.Junction
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @State private var rendered: (Request, UIImage)?

    private struct Request: Equatable {
        let junction: AtlasGuidance.Junction
        let dark: Bool
        let scale: CGFloat
    }

    var body: some View {
        let request = Request(junction: junction, dark: scheme == .dark, scale: displayScale)
        ZStack {
            if let (key, image) = rendered, key == request {
                Image(uiImage: image).resizable().scaledToFill()
                    .overlay(alignment: .topLeading) {
                        Text("路口放大").font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(AtlasNavigationStyle.banner, in: Capsule()).padding(5)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 11))
                    .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.white, lineWidth: 2) }
                    .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
            }
        }
        .frame(width: 164, height: 106)
        .accessibilityHidden(true)
        .task(id: request) {
            let options = MKMapSnapshotter.Options()
            let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
            configuration.pointOfInterestFilter = .excludingAll
            options.preferredConfiguration = configuration
            options.size = CGSize(width: 164, height: 106)
            options.scale = request.scale
            options.traitCollection = UITraitCollection(userInterfaceStyle: request.dark ? .dark : .light)
            options.camera = MKMapCamera(lookingAtCenter: junction.center.value, fromDistance: 280, pitch: 0, heading: junction.heading)
            let snapshotter = MKMapSnapshotter(options: options)
            let snapshot = try? await withTaskCancellationHandler {
                try await snapshotter.start()
            } onCancel: { snapshotter.cancel() }
            guard !Task.isCancelled, let snapshot else { return }
            let points = junction.points.map { snapshot.point(for: $0.value) }
            guard let first = points.first, let tip = points.last,
                  let previous = points.dropLast().last(where: { hypot($0.x - tip.x, $0.y - tip.y) > 1 }) else { return }
            let format = UIGraphicsImageRendererFormat()
            format.scale = request.scale
            let image = UIGraphicsImageRenderer(size: options.size, format: format).image { _ in
                snapshot.image.draw(in: CGRect(origin: .zero, size: options.size))
                let route = UIBezierPath()
                route.move(to: first)
                for point in points.dropFirst() { route.addLine(to: point) }
                route.lineJoinStyle = .round
                route.lineCapStyle = .round
                route.lineWidth = 8
                UIColor.white.setStroke()
                route.stroke()
                route.lineWidth = 5
                UIColor.systemBlue.setStroke()
                route.stroke()
                let angle = atan2(tip.y - previous.y, tip.x - previous.x)
                let head = UIBezierPath()
                head.move(to: CGPoint(x: tip.x + 4 * cos(angle), y: tip.y + 4 * sin(angle)))
                for side in [-0.62, 0.62] {
                    head.addLine(to: CGPoint(x: tip.x - 9 * cos(angle + side), y: tip.y - 9 * sin(angle + side)))
                }
                head.close()
                UIColor.systemBlue.setFill()
                head.fill()
            }
            rendered = (request, image)
        }
    }
}

struct AtlasNavigationTrafficBar: View {
    let sections: [AtlasRoute.Leg.TrafficSection]
    let total: Double
    let remaining: Double

    var body: some View {
        VStack(spacing: 4) {
            Canvas { context, size in
                let track = CGRect(x: (size.width - 8) / 2, y: 2, width: 8, height: size.height - 4)
                var bar = context
                bar.clip(to: Path(roundedRect: track, cornerRadius: 4))
                var y = track.maxY
                for section in sections {
                    let h = track.height * section.distance / max(1, total)
                    y -= h
                    bar.fill(Path(CGRect(x: track.minX, y: y, width: 8, height: h + 0.5)), with: .color(color(section.status)))
                }
                let markerY = track.minY + track.height * min(1, max(0, remaining / max(1, total)))
                let dot = Path(ellipseIn: CGRect(x: size.width / 2 - 5, y: markerY - 5, width: 10, height: 10))
                context.fill(dot, with: .color(AtlasNavigationStyle.blue))
                context.stroke(dot, with: .color(.white), lineWidth: 2)
            }
            .frame(width: 18)
            Text("规划路况").font(.caption2.weight(.medium))
        }
        .padding(.horizontal, 4).padding(.vertical, 8)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.13), radius: 4, y: 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("规划时路况")
        .accessibilityValue(sections.contains { $0.status == .congested || $0.status == .severe } ? "沿途有拥堵路段" : "已获取分段路况")
    }

    private func color(_ status: AtlasRoute.Leg.TrafficSection.Status) -> Color {
        switch status {
        case .unknown: .gray
        case .clear: Color(red: 0.16, green: 0.68, blue: 0.30)
        case .slow: .orange
        case .congested: .red
        case .severe: Color(red: 0.59, green: 0.06, blue: 0.19)
        }
    }
}
