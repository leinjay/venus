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

struct AtlasDirectionsHeader: View {
    let stops: [AtlasPlace]
    @Binding var mode: AtlasTransit
    let compact: Bool
    let cancel: () -> Void
    let changeDestination: () -> Void
    let refresh: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Button(action: cancel) {
                    Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                }
                .accessibilityLabel("退出路线规划")
                Button(action: changeDestination) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !compact {
                            HStack(spacing: 9) {
                                Circle().fill(.mint).frame(width: 7, height: 7)
                                Text("我的位置")
                                if stops.count > 1 {
                                    Text("经 \(stops.count - 1) 站").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        HStack(spacing: 9) {
                            Circle().fill(.red).frame(width: 7, height: 7)
                            Text(stops.last?.name ?? "目的地").fontWeight(.medium).lineLimit(1)
                            Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .accessibilityHint("重新选择目的地")
                if compact { modes.frame(maxWidth: 330) }
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise").font(.headline).frame(width: 44, height: 44)
                }
                .accessibilityLabel("重新定位并规划")
            }
            if !compact { modes }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6).padding(.vertical, compact ? 2 : 9)
        .background(Color(uiColor: .systemBackground).opacity(0.96), in: RoundedRectangle(cornerRadius: 22))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
    }

    private var modes: some View {
        HStack(spacing: 2) {
            ForEach(AtlasTransit.allCases) { item in
                Button { mode = item } label: {
                    HStack(spacing: 4) {
                        Image(systemName: item.symbol)
                        Text(item.label)
                    }
                    .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .foregroundStyle(mode == item ? Color.blue : Color.primary)
                    .background(Color.blue.opacity(mode == item ? 0.10 : 0), in: Capsule())
                }
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
    }
}

private struct AtlasOriginDownload: View {
    let query: AtlasStreetMap.Query
    @ObservedObject private var downloads = AtlasStreetDownloads.shared
    @State private var inProgress = false
    @State private var title = "预下载起点地图"

    var body: some View {
        Button {
            inProgress = true
            Task { @MainActor in
                defer { inProgress = false }
                downloads.retry()
                let files = await downloads.packages(for: query, download: true)
                guard downloads.failure == nil else { title = "下载失败，重试"; return }
                let area = await AtlasStreetMap.shared.area(for: query, files: files)
                title = area?.features.isEmpty == false ? "起点地图已就绪" : "起点暂无覆盖"
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Label(inProgress ? "地图 " + (downloads.busy ? downloads.progress.label : "准备中") : title,
                      systemImage: inProgress ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .font(.caption.bold()).monospacedDigit()
                if inProgress && downloads.busy {
                    ProgressView(value: downloads.progress.fraction).frame(width: 96)
                }
            }
            .foregroundStyle(.blue)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(inProgress)
        .onChange(of: downloads.hasFiles) { _, hasFiles in
            if !hasFiles { title = "预下载起点地图" }
        }
    }
}

struct AtlasRouteChoices: View {
    let routes: [AtlasRoute]
    let selected: AtlasRoute
    let compact: Bool
    let choose: (UUID) -> Void
    let start: () -> Void

    var body: some View {
        let layout = compact ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 11))
        layout {
            if routes.count == 1 {
                card(selected, rank: 0)
            } else {
                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(Array(routes.enumerated()), id: \.element.id) { index, route in
                                card(route, rank: index)
                                    .containerRelativeFrame(.horizontal) { size, _ in
                                        max(138, (size - 8 * CGFloat(routes.count - 1)) / CGFloat(routes.count))
                                    }
                                    .id(route.id)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: selected.id) { _, id in reader.scrollTo(id) }
                }
            }
            HStack(spacing: 12) {
                if !compact {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(selected.sourceLabel).font(.subheadline.weight(.medium))
                        if selected.mode == .driving {
                            Text(selected.trafficSections.isEmpty ? "未提供分段路况" : "规划时路况")
                                .font(.caption).foregroundStyle(.secondary)
                            if AtlasStreetMap.dataURL == nil, let point = selected.points.first,
                               let query = AtlasStreetMap.Query(coordinate: point, datum: AtlasMaps.mainlandDatum) {
                                AtlasOriginDownload(query: query).id(query.key)
                            }
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: 136)
                }
                Button(action: start) {
                    Label("开始导航", systemImage: "location.north.fill")
                        .font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .foregroundStyle(.white)
                        .background(Color.blue, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityValue(selected.metrics)
            }
            .frame(maxWidth: compact ? 148 : .infinity)
        }
    }

    private func duration(_ seconds: Double) -> String {
        let minutes = ceil(seconds / 60)
        if minutes < 60 { return "\(minutes.formatted(.number.precision(.fractionLength(0))))分钟" }
        return AtlasFormat.duration(seconds)
    }

    private func distance(_ meters: Double) -> String {
        if meters < 1000 { return "\(meters.formatted(.number.precision(.fractionLength(0))))米" }
        return "\((meters / 1000).formatted(.number.precision(.fractionLength(0...1))))公里"
    }

    private func card(_ route: AtlasRoute, rank: Int) -> some View {
        let active = selected.id == route.id
        return Button { choose(route.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(duration(route.travelTime)).font(compact ? .headline : .title3.bold())
                HStack(spacing: 5) {
                    Text(distance(route.distance))
                    if let count = route.trafficLights {
                        VStack(spacing: 1) {
                            ForEach(0..<3) { _ in Circle().fill(Color(uiColor: .systemBackground)).frame(width: 2.5, height: 2.5) }
                        }
                        .padding(2.5).background(.primary, in: RoundedRectangle(cornerRadius: 3))
                        .accessibilityHidden(true)
                        Text("\(count)").accessibilityLabel("\(count) 个红绿灯")
                    }
                }
                .font(.subheadline)
                if !compact {
                    Text(rank == 0 ? "推荐路线" : "备选 \(rank + 1)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(active ? Color.blue : Color.secondary)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.72).monospacedDigit()
            .padding(.horizontal, 11).padding(.vertical, compact ? 6 : 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(active ? Color.blue.opacity(0.055) : Color(uiColor: .secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                if active { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.blue.opacity(0.8), lineWidth: 1.6) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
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
    let refreshed: Bool
    let total: Double
    let remaining: Double

    var body: some View {
        VStack(spacing: 4) {
            Canvas { context, size in
                let track = CGRect(x: (size.width - 8) / 2, y: 2, width: 8, height: size.height - 4)
                var bar = context
                bar.clip(to: Path(roundedRect: track, cornerRadius: 4))
                bar.fill(Path(track), with: .color(Color.gray.opacity(0.48)))
                var y = track.maxY
                for section in sections {
                    let h = track.height * section.distance / max(1, total)
                    y -= h
                    bar.fill(Path(CGRect(x: track.minX, y: y, width: 8, height: h + 0.5)), with: .color(Color(uiColor: section.status.routeColor)))
                }
                let markerY = track.minY + track.height * min(1, max(0, remaining / max(1, total)))
                if sections.isEmpty {
                    bar.fill(Path(CGRect(x: track.minX, y: track.minY, width: track.width, height: markerY - track.minY)),
                             with: .color(.mint))
                }
                let dot = Path(ellipseIn: CGRect(x: size.width / 2 - 7, y: markerY - 7, width: 14, height: 14))
                context.fill(dot, with: .color(AtlasNavigationStyle.blue))
                context.stroke(dot, with: .color(.white), lineWidth: 2)
            }
            .frame(width: 18)
            Text(sections.isEmpty ? "全程" : refreshed ? "路况" : "规划\n路况")
                .font(.caption2.weight(.medium)).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 4).padding(.vertical, 8)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.13), radius: 4, y: 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sections.isEmpty ? "行程进度" : refreshed ? "更新后的路况" : "规划时路况")
        .accessibilityValue(trafficDescription)
    }

    private var trafficDescription: String {
        if sections.isEmpty { return "剩余 \(AtlasFormat.distance(remaining))" }
        return sections.contains { $0.status == .congested || $0.status == .severe } ? "沿途有拥堵路段" : "已获取分段路况"
    }
}

extension AtlasRoute.Leg.TrafficSection.Status {
    var routeColor: UIColor {
        switch self {
        case .unknown: .systemGray
        case .clear: AtlasMapLine.Style.preview.color
        case .slow: UIColor(red: 1, green: 0.77, blue: 0.10, alpha: 1)
        case .congested: UIColor(red: 0.96, green: 0.21, blue: 0.16, alpha: 1)
        case .severe: UIColor(red: 0.61, green: 0.06, blue: 0.16, alpha: 1)
        }
    }
}
