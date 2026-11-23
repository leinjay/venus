import SwiftUI

enum AppSkin: String, CaseIterable, Identifiable {
    case classic, sky
    var id: String { rawValue }
    var title: String { self == .sky ? "晴空蓝" : "松林绿" }
    static let storageKey = "venus.appearance.skin"
}

enum AppTheme {
    private static var sky: Bool { UserDefaults.standard.string(forKey: AppSkin.storageKey) == AppSkin.sky.rawValue }
    static var canvas: Color { Color(hex: sky ? 0xEEF7FE : 0xF5F2E9) }
    static var surface: Color { Color(hex: sky ? 0xFFFFFF : 0xFFFDF7) }
    static var pine: Color { Color(hex: sky ? 0x1879B5 : 0x315744) }
    static var pineDark: Color { Color(hex: sky ? 0x12557F : 0x213D30) }
    static var sage: Color { Color(hex: sky ? 0xDCEFFC : 0xE4EBE2) }
    static var amber: Color { Color(hex: sky ? 0xAD6A19 : 0xD99542) }
    static var ink: Color { Color(hex: sky ? 0x183C55 : 0x26352C) }
    static var secondary: Color { Color(hex: sky ? 0x58758A : 0x7B8177) }
    static var line: Color { Color(hex: sky ? 0xD0E5F3 : 0xE8E3D8) }
    static var terracotta: Color { Color(hex: sky ? 0xB25D48 : 0xB76D52) }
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

struct SurfaceCard: ViewModifier {
    var padding: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(AppTheme.line.opacity(0.8), lineWidth: 1)
            }
    }
}

extension View {
    func surfaceCard(padding: CGFloat = 18) -> some View {
        modifier(SurfaceCard(padding: padding))
    }
}

struct BrandHeader: View {
    let eyebrow: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(eyebrow.uppercased())
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(1.8)
                .foregroundStyle(AppTheme.pine)
            Text(title)
                .font(.system(size: 34, weight: .semibold, design: .serif))
                .foregroundStyle(AppTheme.ink)
            Text(subtitle)
                .font(.system(size: 15))
                .foregroundStyle(AppTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AccentLabel: View {
    let title: String
    var color: Color = AppTheme.pine

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(color.opacity(0.10), in: Capsule())
    }
}

#if os(iOS)
/// Packet arrivals and display cadence are separate: bursts reveal smoothly without replaying old text.
struct AIReplyText: View {
    let text: String
    var generating = false
    var animate = true
    var replayID = ""
    var markdown = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var reveal = ChatTextRevealBuffer()
    @State private var lastReplayID = ""

    private struct Input: Equatable {
        var text: String
        var replayID: String
        var generating: Bool
        var animate: Bool
        var reduceMotion: Bool
    }

    var body: some View {
        Group {
            if markdown {
                VStack(alignment: .leading, spacing: 2) {
                    if !reveal.visible.isEmpty {
                        ChatMarkdownText(text: reveal.visible, streaming: (generating || reveal.pending) && scenePhase == .active)
                    }
                }
            } else {
                (Text(reveal.visible) + Text(generating || reveal.pending ? " ▍" : "").foregroundColor(AppTheme.pine))
                    .textSelection(.enabled)
                    .accessibilityLabel(text)
            }
        }
            .task(id: Input(text: text, replayID: replayID, generating: generating, animate: animate, reduceMotion: reduceMotion)) {
                if lastReplayID != replayID { lastReplayID = replayID; reveal.reset() }
                reveal.update(text, immediately: reduceMotion || (!animate && !generating))
                while reveal.pending && !Task.isCancelled {
                    reveal.advance()
                    do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
                }
            }
    }
}

/// A small orbital mark carries the motion; the conversation itself stays steady.
struct AIActivityOrb: View {
    var active = true
    var size: CGFloat = 26
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !active || reduceMotion || scenePhase != .active)) { context in
            let time = reduceMotion || !active ? 0 : context.date.timeIntervalSinceReferenceDate
            ZStack {
                Circle().fill(AppTheme.sage)
                Circle().trim(from: 0.12, to: active ? 0.8 : 1)
                    .stroke(AngularGradient(colors: [AppTheme.pine.opacity(0.12), AppTheme.pine, AppTheme.amber.opacity(0.8)], center: .center),
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(active ? time * 95 : 0))
                Image(systemName: active ? "sparkles" : "checkmark")
                    .font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(AppTheme.pine)
                    .scaleEffect(active && !reduceMotion ? 0.94 + 0.07 * sin(time * 3) : 1)
                if active {
                    Circle().fill(AppTheme.amber).frame(width: 3, height: 3).offset(y: -size * 0.44)
                        .rotationEffect(.degrees(time * 95))
                }
            }.frame(width: size, height: size)
        }.accessibilityHidden(true)
    }
}

struct AIResponseActivity: View {
    let phase: ModelResponsePhase
    var complete = false
    var completionTitle = "回复已完成"
    @State private var startedAt = Date()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    private var title: String {
        if complete { return completionTitle }
        switch phase {
        case .waiting: return "正在连接，准备回复"
        case .thinking: return "正在思考"
        case .responding: return "正在为你整理"
        case .validating: return "正在核对结果"
        }
    }
    var body: some View {
        HStack(spacing: 8) {
            AIActivityOrb(active: !complete, size: 23)
            Text(title).contentTransition(.opacity)
            Spacer(minLength: 4)
            if !complete && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1, paused: reduceMotion || scenePhase != .active)) { context in
                    Text("\(max(0, Int(context.date.timeIntervalSince(startedAt))))s")
                        .monospacedDigit().foregroundStyle(AppTheme.secondary)
                }.accessibilityHidden(true)
            }
        }.font(.caption.weight(.medium)).foregroundStyle(AppTheme.pine)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: complete)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: phase)
            .accessibilityElement(children: .combine)
    }
}

struct AIResponseHalo: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        if active {
            TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || scenePhase != .active)) { context in
                let angle = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate * 65
                RoundedRectangle(cornerRadius: 18)
                    .stroke(AngularGradient(colors: [AppTheme.pine.opacity(0.06), AppTheme.pine.opacity(0.55), AppTheme.amber.opacity(0.5), AppTheme.pine.opacity(0.06)],
                                            center: .center, angle: .degrees(angle)), lineWidth: 1.2)
                    .shadow(color: AppTheme.pine.opacity(0.09), radius: 7)
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct AIResultChip: View {
    let title: String
    let index: Int
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Label(title, systemImage: "checkmark").font(.caption2.weight(.medium))
            .foregroundStyle(AppTheme.pine).padding(.horizontal, 9).padding(.vertical, 6)
            .background(AppTheme.sage, in: Capsule())
            .opacity(appeared ? 1 : 0).offset(y: appeared ? 0 : 7).scaleEffect(appeared ? 1 : 0.94)
            .onAppear {
                withAnimation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.8).delay(Double(index) * 0.045)) { appeared = true }
            }
    }
}

#endif
