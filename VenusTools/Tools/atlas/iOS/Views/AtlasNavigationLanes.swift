import MapKit
import SwiftUI

struct AtlasLanePanel: View {
    let diagram: AtlasLaneDiagram
    let nearTurn: Bool
    let showsGround: Bool
    private let road = Color(red: 0.22, green: 0.27, blue: 0.33)
    private let highlight = Color(red: 0.12, green: 0.43, blue: 0.88)

    var body: some View {
        VStack(spacing: 3) {
            HStack {
                Text("车道示意").font(.caption.weight(.semibold))
                Spacer(minLength: 3)
                Text("\(diagram.lanes.count) 车道").font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.85))
            }
            Canvas { context, size in
                let count = diagram.lanes.count
                let h = size.height
                func point(_ lane: Double, _ y: CGFloat) -> CGPoint {
                    let inset = size.width * (nearTurn ? 0.29 : 0.22) * (1 - y / h)
                    return CGPoint(x: inset + (size.width - 2 * inset) * lane / Double(count), y: y)
                }
                for (i, lane) in diagram.lanes.enumerated() {
                    let left = Double(i)
                    var strip = Path()
                    strip.move(to: point(left, 0))
                    strip.addLine(to: point(left + 1, 0))
                    strip.addLine(to: point(left + 1, h))
                    strip.addLine(to: point(left, h))
                    strip.closeSubpath()
                    let colors = lane.highlighted ? [highlight, Color(red: 0.08, green: 0.70, blue: 0.85)] :
                        [road.opacity(0.65), road]
                    context.fill(strip, with: .linearGradient(Gradient(colors: colors),
                                                              startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
                }
                for edge in 0...count {
                    var separator = Path()
                    let outside = edge == 0 || edge == count
                    if outside {
                        separator.move(to: point(Double(edge), 0))
                        separator.addLine(to: point(Double(edge), h))
                    } else {
                        for dash in 0..<6 {
                            let start = CGFloat(dash) / 6, end = (CGFloat(dash) + 0.58) / 6
                            separator.move(to: point(Double(edge), h * start * start))
                            separator.addLine(to: point(Double(edge), h * end * end))
                        }
                    }
                    context.stroke(separator, with: .color(.white.opacity(outside ? 0.85 : 0.68)),
                                   style: StrokeStyle(lineWidth: outside ? 1.3 : 1))
                }
                let unit = min(1.1, size.width / CGFloat(count) / 24)
                for (i, lane) in diagram.lanes.enumerated() {
                    let middle = Double(i) + 0.5
                    let center = point(middle, h * 0.66)
                    let heading = atan2(point(middle, 0).x - point(middle, h).x, h)
                    var marking = context
                    marking.translateBy(x: center.x, y: center.y)
                    marking.rotate(by: .radians(heading))
                    for arrow in lane.arrows { Self.draw(arrow, scale: unit, in: marking) }
                }
            }
            .frame(height: nearTurn ? 74 : 53)
            HStack {
                if showsGround { Text("车标按道路定位") }
                Spacer(minLength: 2)
                Text("© OpenStreetMap")
            }
            .font(.caption2).foregroundStyle(.white.opacity(0.78))
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .foregroundStyle(.white)
        .background(AtlasNavigationStyle.banner, in: RoundedRectangle(cornerRadius: 11))
        .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(diagram.description + (showsGround ? "。车标按道路定位" : ""))
    }

    private static func draw(_ arrow: AtlasLaneDiagram.Arrow, scale: CGFloat, in context: GraphicsContext) {
        var drawing = context
        drawing.scaleBy(x: scale, y: scale)
        var path = Path()
        path.move(to: CGPoint(x: 0, y: 12))
        let tip: CGPoint, before: CGPoint
        switch arrow {
        case .through:
            before = CGPoint(x: 0, y: -3); tip = CGPoint(x: 0, y: -13)
        case .left, .right, .sharpLeft, .sharpRight:
            let side: CGFloat = arrow == .left || arrow == .sharpLeft ? -1 : 1
            let sharp = arrow == .sharpLeft || arrow == .sharpRight
            path.addLine(to: CGPoint(x: 0, y: 0))
            before = CGPoint(x: 4 * side, y: -5)
            path.addQuadCurve(to: before, control: CGPoint(x: 0, y: -5))
            tip = CGPoint(x: 9 * side, y: sharp ? -1 : -5)
        case .slightLeft, .slightRight, .mergeLeft, .mergeRight:
            let side: CGFloat = arrow == .slightLeft || arrow == .mergeLeft ? -1 : 1
            before = CGPoint(x: 0, y: 0)
            path.addLine(to: before)
            tip = CGPoint(x: 8 * side, y: -11)
        case .reverse:
            path.addLine(to: CGPoint(x: 0, y: -5))
            before = CGPoint(x: -8, y: -5)
            path.addQuadCurve(to: before, control: CGPoint(x: -4, y: -17))
            tip = CGPoint(x: -8, y: 2)
        }
        path.addLine(to: tip)
        drawing.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        let angle = atan2(tip.y - before.y, tip.x - before.x)
        var head = Path()
        head.move(to: tip)
        for side in [-0.53, 0.53] {
            head.addLine(to: CGPoint(x: tip.x - 6 * cos(angle + side), y: tip.y - 6 * sin(angle + side)))
        }
        head.closeSubpath()
        drawing.fill(head, with: .color(.white))
    }
}

struct AtlasLaneGround: Equatable {
    let diagram: AtlasLaneDiagram
    let datum: AtlasMapDatum

    final class Paint: MKMultiPolygon {
        var color: UIColor = .clear
    }

    func overlays() -> [Paint] {
        let points = diagram.carriageway.map { MKMapPoint((datum == .gcj02 ? AtlasGCJ02.offset($0) : $0).value) }
        guard points.count >= 3 else { return [] }
        let scale = MKMapPointsPerMeterAtLatitude(points[0].coordinate.latitude)
        // OSM supplies the surveyed carriageway centerline. Lane widths are schematic.
        let width = 3.15
        let half = Double(diagram.lanes.count) * width / 2
        struct Section {
            let center: MKMapPoint
            let dx: Double
            let dy: Double
            func point(across: Double, ahead: Double = 0) -> MKMapPoint {
                MKMapPoint(x: center.x + dx * ahead - dy * across, y: center.y + dy * ahead + dx * across)
            }
        }
        let sections: [Section] = points.indices.compactMap { index in
            let a = points[max(0, index - 1)], b = points[min(points.count - 1, index + 1)]
            let length = hypot(b.x - a.x, b.y - a.y)
            guard length > scale * 0.3 else { return nil }
            return Section(center: points[index], dx: (b.x - a.x) * scale / length, dy: (b.y - a.y) * scale / length)
        }
        guard sections.count >= 3 else { return [] }
        func polygon(_ points: [MKMapPoint]) -> MKPolygon { MKPolygon(points: points, count: points.count) }
        func band(_ left: Double, _ right: Double) -> MKPolygon {
            polygon(sections.map { $0.point(across: left) } + sections.reversed().map { $0.point(across: right) })
        }
        func layer(_ polygons: [MKPolygon], _ color: UIColor) -> Paint {
            let paint = Paint(polygons)
            paint.color = color
            return paint
        }

        var selected: [MKPolygon] = []
        var stripes = [band(-half, -half + 0.14), band(half - 0.14, half)]
        for (index, lane) in diagram.lanes.enumerated() {
            let left = Double(index) * width - half
            if lane.highlighted { selected.append(band(left, left + width)) }
            if index > 0 {
                // Sampled points are approximately ten meters apart. Each dash stays on the local tangent.
                for (a, b) in zip(sections, sections.dropFirst()) {
                    let length = hypot(b.center.x - a.center.x, b.center.y - a.center.y) / scale
                    for fraction in [0.15, 0.66] {
                        let along = length * fraction, tip = min(length, along + 1.9)
                        stripes.append(polygon([a.point(across: left - 0.085, ahead: along), a.point(across: left + 0.085, ahead: along),
                                                a.point(across: left + 0.085, ahead: tip), a.point(across: left - 0.085, ahead: tip)]))
                    }
                }
            }
            let center = left + width / 2
            for section in sections.dropFirst().dropLast().enumerated() where section.offset.isMultiple(of: 2) {
                guard !lane.arrows.isEmpty else { continue }
                let s = section.element
                func tile(_ shape: [(Double, Double)]) -> MKPolygon {
                    polygon(shape.map { s.point(across: center + $0.0, ahead: $0.1) })
                }
                stripes.append(tile([(-0.13, -2.2), (0.13, -2.2), (0.13, 0), (-0.13, 0)]))
                for arrow in lane.arrows {
                    let path: [(x: Double, y: Double)]
                    switch arrow {
                    case .through: path = [(0, 0), (0, 1.95)]
                    case .reverse: path = [(0, 0), (0, 0.68), (-0.30, 1.0), (-0.57, 0.94), (-0.78, 0.63), (-0.78, -0.47)]
                    case .left, .right, .sharpLeft, .sharpRight:
                        let side = arrow == .left || arrow == .sharpLeft ? -1.0 : 1.0
                        let sharp = arrow == .sharpLeft || arrow == .sharpRight
                        path = [(0, 0), (side * 0.12, 0.40), (side * 0.44, 0.62), (side * 1.25, sharp ? 0.0 : 0.62)]
                    case .slightLeft, .slightRight, .mergeLeft, .mergeRight:
                        let side = arrow == .slightLeft || arrow == .mergeLeft ? -1.0 : 1.0
                        path = [(0, 0), (side * 1.0, 1.50)]
                    }
                    for i in 1..<path.count {
                        let a = path[i - 1], b = path[i]
                        let length = hypot(b.x - a.x, b.y - a.y)
                        let x = (b.x - a.x) / length, y = (b.y - a.y) / length
                        stripes.append(tile([(a.x - y * 0.13, a.y + x * 0.13), (b.x - y * 0.13, b.y + x * 0.13),
                                             (b.x + y * 0.13, b.y - x * 0.13), (a.x + y * 0.13, a.y - x * 0.13)]))
                        if i == path.count - 1 {
                            let back = min(0.75, length * 0.85)
                            stripes.append(tile([(b.x + x * 0.13, b.y + y * 0.13),
                                                 (b.x - x * back - y * 0.42, b.y - y * back + x * 0.42),
                                                 (b.x - x * back + y * 0.42, b.y - y * back - x * 0.42)]))
                        }
                    }
                }
            }
        }
        return [layer([band(-half, half)], UIColor(red: 0.15, green: 0.20, blue: 0.26, alpha: 1)),
                layer(selected, UIColor(red: 0.02, green: 0.52, blue: 0.83, alpha: 1)),
                layer(stripes, .white.withAlphaComponent(0.92))]
    }
}
