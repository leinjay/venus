import SwiftUI

struct TaskAssistantButton: View {
    var action: () -> Void
    @AppStorage("tasks.assistantRight") private var right = true
    @AppStorage("tasks.assistantHeight") private var height = 0.86
    @GestureState private var translation = CGSize.zero
    var body: some View {
        GeometryReader { geometry in
            let x: CGFloat = right ? max(34, geometry.size.width - 38) : 38
            let y = max(38, min(geometry.size.height - 38, geometry.size.height * height))
            Button(action: action) { Image(systemName: "sparkles").font(.title2).foregroundStyle(.white).frame(width: 56, height: 56).background(AppTheme.pine, in: Circle()).shadow(color: AppTheme.pine.opacity(0.22), radius: 10, y: 5) }
                .accessibilityLabel("打开今日任务总结").accessibilityHint("可拖动调整位置")
                .position(x: x + translation.width, y: y + translation.height)
                .simultaneousGesture(DragGesture(minimumDistance: 12).updating($translation) { value, state, _ in state = value.translation }.onEnded { value in
                    right = x + value.translation.width > geometry.size.width / 2
                    height = Double(max(38, min(geometry.size.height - 38, y + value.translation.height)) / max(1, geometry.size.height))
                })
        }.allowsHitTesting(true)
    }
}
