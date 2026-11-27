import SwiftUI

struct RecordingMiniPlayer: View {
    let title: String
    let isPlaying: Bool
    @Binding var position: UnitPoint
    let open: () -> Void
    let toggle: () -> Void

    @GestureState private var translation = CGSize.zero
    private let diameter: CGFloat = 60

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let center = center(in: size, offset: translation)
            ZStack {
                Circle().fill(AppTheme.surface)
                Circle().strokeBorder(AppTheme.line)
                if isPlaying {
                    RecordingPlaybackIndicator(isPlaying: true)
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: 20, weight: .semibold))
                }
            }
            .foregroundStyle(AppTheme.pine)
            .frame(width: diameter, height: diameter)
            .shadow(color: AppTheme.ink.opacity(0.20), radius: 5, y: 2)
            .contentShape(Circle())
            .gesture(gesture(in: size))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("打开录音详情，\(title)")
            .accessibilityValue(isPlaying ? "正在播放" : "已暂停")
            .accessibilityHint("可拖动调整位置，长按暂停或继续")
            .accessibilityAction { open() }
            .accessibilityAction(named: Text(isPlaying ? "暂停播放" : "继续播放")) { toggle() }
            .position(center)
        }
        .padding(diameter / 2 + 10)
    }

    private func center(in size: CGSize, offset: CGSize) -> CGPoint {
        CGPoint(x: min(size.width, max(0, position.x * size.width + offset.width)),
                y: min(size.height, max(0, position.y * size.height + offset.height)))
    }

    private func gesture(in size: CGSize) -> some Gesture {
        let drag = DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($translation) { value, offset, _ in offset = value.translation }
            .onEnded { value in
                let end = center(in: size, offset: value.translation)
                guard size.width > 0, size.height > 0 else { return }
                position = UnitPoint(x: end.x / size.width, y: end.y / size.height)
            }
        let press = LongPressGesture(minimumDuration: 0.5, maximumDistance: 8)
            .exclusively(before: TapGesture())
            .onEnded { result in
                switch result {
                case .first: toggle()
                case .second: open()
                }
            }
        return drag.exclusively(before: press)
    }
}

struct RecordingPlaybackIndicator: View {
    let isPlaying: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !isPlaying || reduceMotion)) { context in
            let time = isPlaying && !reduceMotion ? context.date.timeIntervalSinceReferenceDate : 0
            HStack(spacing: 2) {
                ForEach(0..<4) { index in
                    let phase = time * (4.5 + Double(index)) + Double(index) * 1.8
                    Capsule().frame(width: 3, height: 10 + 6 * sin(phase))
                }
            }
            .frame(width: 22, height: 20)
        }
    }
}
