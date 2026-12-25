import SwiftUI
import UIKit

private func paint(_ rgb: Int) -> UIColor {
    UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}

extension AtlasDriveSkin {
    var weatherSymbol: String {
        switch sky {
        case .clear, .unknown: isNight ? "moon.stars.fill" : "sun.max.fill"
        case .cloudy: isNight ? "cloud.moon.fill" : "cloud.sun.fill"
        case .overcast: "cloud.fill"
        case .rain: "cloud.rain.fill"
        case .snow: "cloud.snow.fill"
        case .storm: "cloud.bolt.rain.fill"
        case .fog: "cloud.fog.fill"
        }
    }

    var horizon: UIColor {
        switch sky {
        case .rain: return paint(isNight ? 0x123265 : 0x417CA2)
        case .storm: return paint(isNight ? 0x282451 : 0x555983)
        case .fog: return paint(isNight ? 0x485A6F : 0xC2D0DA)
        case .snow: return paint(isNight ? 0x354D7F : 0x9BCBF2)
        case .overcast: return paint(isNight ? 0x29354B : 0x8096A9)
        default: break
        }
        switch light {
        case .dawn: return paint(0xFFA371)
        case .dusk: return paint(0xEE806C)
        case .day: return paint(sky == .cloudy ? 0x79ACCC : 0x3FADF3)
        case .night: return paint(0x0C1C48)
        }
    }

    // Keep festive reds and yellows off the path and traffic display.
    var guide: UIColor {
        switch sky {
        case .rain, .storm: paint(isNight ? 0x61E9FF : 0x0073DA)
        case .fog, .snow: paint(isNight ? 0x52FFCE : 0x005DD1)
        default: paint(isNight ? 0x05EBBD : 0x008970)
        }
    }

    var carPaint: UIColor {
        switch festival {
        case .spring, .eve, .nationalDay: return paint(0xED3931)
        case .lantern: return paint(0xFF7138)
        case .dragonBoat: return paint(0x25BB87)
        case .midAutumn: return paint(0xFFBE56)
        case .christmas: return paint(0xD6224A)
        case .newYear: return paint(0xB899FF)
        case nil: break
        }
        switch sky {
        case .snow, .fog: return paint(0x3876DD)
        case .rain, .storm: return paint(0xA2DBFA)
        default: return paint(isNight ? 0xE4F3FF : 0xF4F7FC)
        }
    }

    var glow: UIColor {
        switch festival {
        case .christmas: paint(0x78FFD2)
        case .dragonBoat: paint(0xD6FF98)
        case .newYear: paint(0xE7C9FF)
        case .eve, .spring, .lantern, .midAutumn, .nationalDay: paint(0xFFDB86)
        case nil: paint(sky == .snow || sky == .rain || sky == .storm ? 0xAAE4FF : 0x69F9DF)
        }
    }

    var panel: Color {
        switch festival {
        case .spring, .eve, .nationalDay, .lantern: Color(uiColor: paint(0x651F2A))
        case .christmas, .dragonBoat: Color(uiColor: paint(0x09493F))
        case .midAutumn, .newYear: Color(uiColor: paint(0x3A3267))
        case nil: Color(uiColor: paint(isNight ? 0x101C32 : 0x12394D))
        }
    }

    var caption: String {
        [festival?.rawValue, light.rawValue, sky.rawValue].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

// Confine the atmospheric tint to the horizon. No flashes, moving particles,
// or marks over the vehicle and the near-field lane diagram.
struct AtlasDriveSky: View {
    let skin: AtlasDriveSkin

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let tint = Color(uiColor: skin.horizon)
            let sky = Gradient(colors: [tint.opacity(0.86), tint.opacity(0.44), .clear])
            context.fill(Path(rect), with: .linearGradient(sky, startPoint: .zero,
                                                          endPoint: CGPoint(x: 0, y: size.height)))
            let glow = Color(uiColor: skin.glow)
            let focus = CGPoint(x: size.width * 0.76, y: size.height * 0.5)
            let mist = skin.sky == .fog || skin.sky == .overcast
            let halo = Gradient(colors: [(mist ? Color.white : glow).opacity(mist ? 0.25 : 0.15), .clear])
            context.fill(Path(rect), with: .radialGradient(halo, center: focus, startRadius: 0, endRadius: size.height * 0.49))

            let rain = skin.sky == .rain || skin.sky == .storm
            let stars = skin.isNight && skin.sky == .clear
            guard rain || stars || skin.sky == .snow else { return }
            for i in 0..<58 {
                let x = size.width * CGFloat((i * 73 + 11) % 101) / 100
                let y = size.height * CGFloat((i * 37 + 13) % 97) / 112
                let alpha = 0.16 + Double(i % 5) * 0.045
                if rain {
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: y))
                    line.addLine(to: CGPoint(x: x - 3, y: y + CGFloat(6 + i % 7)))
                    context.stroke(line, with: .color(.white.opacity(alpha)), lineWidth: 0.9)
                } else {
                    let d = CGFloat(1 + i % (stars ? 2 : 4))
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: d, height: d)),
                                 with: .color(.white.opacity(alpha + 0.16)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct AtlasDriveBadge: View {
    let skin: AtlasDriveSkin

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: skin.weatherSymbol)
                .font(.subheadline).foregroundStyle(Color(uiColor: skin.glow))
            if let festival = skin.festival {
                Text(festival.rawValue).foregroundStyle(Color(uiColor: skin.glow))
            }
            Text(skin.sky == .unknown ? skin.light.rawValue : skin.sky.rawValue)
        }
        .font(.caption2.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .foregroundStyle(.white)
        .padding(.vertical, 7)
        .frame(width: 60)
        .background(skin.panel.opacity(0.94), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(skin.caption)
    }
}
