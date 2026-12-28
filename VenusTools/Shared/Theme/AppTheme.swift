import SwiftUI

enum AppSkin: String, CaseIterable, Identifiable {
    case classic, sky, lilac, sunset, blossom, graphite
    var id: String { rawValue }
    var title: String {
        switch self {
        case .classic: return "松林绿"
        case .sky: return "晴空蓝"
        case .lilac: return "丁香紫"
        case .sunset: return "落日橙"
        case .blossom: return "樱花粉"
        case .graphite: return "石墨灰"
        }
    }
    static let storageKey = "venus.appearance.skin"

    var palette: AppPalette {
        switch self {
        case .classic:
            return AppPalette(canvas: 0xF5F2E9, surface: 0xFFFDF7, accent: 0x315744, accentDark: 0x213D30,
                              soft: 0xE4EBE2, highlight: 0xD99542, ink: 0x26352C, secondary: 0x7B8177,
                              line: 0xE8E3D8, warning: 0xB76D52)
        case .sky:
            return AppPalette(canvas: 0xEEF7FE, surface: 0xFFFFFF, accent: 0x1879B5, accentDark: 0x12557F,
                              soft: 0xDCEFFC, highlight: 0xAD6A19, ink: 0x183C55, secondary: 0x58758A,
                              line: 0xD0E5F3, warning: 0xB25D48)
        case .lilac:
            return AppPalette(canvas: 0xF4F0FA, surface: 0xFDFBFF, accent: 0x745098, accentDark: 0x503467,
                              soft: 0xEAE0F3, highlight: 0xB27B34, ink: 0x382D46, secondary: 0x71627F,
                              line: 0xE4DBEE, warning: 0xAA5D60)
        case .sunset:
            return AppPalette(canvas: 0xFCF3E9, surface: 0xFFFCF7, accent: 0xA45128, accentDark: 0x75381D,
                              soft: 0xF6E3D3, highlight: 0xA27925, ink: 0x493326, secondary: 0x7E6555,
                              line: 0xEDDFD0, warning: 0xAC4C42)
        case .blossom:
            return AppPalette(canvas: 0xFBF1F4, surface: 0xFFFBFC, accent: 0xA44E70, accentDark: 0x77344E,
                              soft: 0xF3DEE6, highlight: 0xB08538, ink: 0x49303B, secondary: 0x806170,
                              line: 0xEDDBE3, warning: 0xAE574B)
        case .graphite:
            return AppPalette(canvas: 0xF0F2F4, surface: 0xFBFCFD, accent: 0x4D5B6A, accentDark: 0x323E4B,
                              soft: 0xE0E6EB, highlight: 0xA17B36, ink: 0x2B3540, secondary: 0x606C7A,
                              line: 0xDCE2E8, warning: 0xA85C50)
        }
    }
}

struct AppPalette {
    let canvas: UInt
    let surface: UInt
    let accent: UInt
    let accentDark: UInt
    let soft: UInt
    let highlight: UInt
    let ink: UInt
    let secondary: UInt
    let line: UInt
    let warning: UInt
}

enum AppTheme {
    // A remotely restored skin can arrive while the user is editing a draft.
    // Recolor existing views without replacing their navigation stacks.
    @Observable fileprivate final class Selection {
        var skin = AppSkin(rawValue: UserDefaults.standard.string(forKey: AppSkin.storageKey) ?? "") ?? .classic
    }
    private static let selection = Selection()
    static func apply(_ rawValue: String) {
        selection.skin = AppSkin(rawValue: rawValue) ?? .classic
    }
    private static var palette: AppPalette { selection.skin.palette }
    static var canvas: Color { Color(hex: palette.canvas) }
    static var surface: Color { Color(hex: palette.surface) }
    static var pine: Color { Color(hex: palette.accent) }
    static var pineDark: Color { Color(hex: palette.accentDark) }
    static var sage: Color { Color(hex: palette.soft) }
    static var amber: Color { Color(hex: palette.highlight) }
    static var ink: Color { Color(hex: palette.ink) }
    static var secondary: Color { Color(hex: palette.secondary) }
    static var line: Color { Color(hex: palette.line) }
    static var terracotta: Color { Color(hex: palette.warning) }
}

extension Color {
    init(hex: UInt) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
