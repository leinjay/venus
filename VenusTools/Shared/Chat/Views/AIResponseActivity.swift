import SwiftUI

#if os(iOS)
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
