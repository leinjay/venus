import SwiftUI

struct RecordingSwipeRow<Content: View>: View {
    let itemID: UUID
    @Binding var revealedID: UUID?
    let canResume: Bool
    let onOpen: () -> Void
    let onResume: () -> Void
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var dragOffset: CGFloat = 0
    private let actionWidth: CGFloat = 72
    private var isRevealed: Bool { revealedID == itemID }

    var body: some View {
        let offset = min(0, max(-actionWidth * 2, (isRevealed ? -actionWidth * 2 : 0) + dragOffset))
        content()
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { tap() }
            .accessibilityAction(named: Text("继续录音")) { if canResume { close(); onResume() } }
            .accessibilityAction(named: Text("删除")) { close(); onDelete() }
            .offset(x: offset)
            .background(alignment: .trailing) {
                HStack(spacing: 0) {
                    Button { close(); onResume() } label: {
                        Text("继续录音").font(.caption.weight(.semibold)).foregroundStyle(.white)
                            .frame(width: actionWidth).frame(maxHeight: .infinity).background(canResume ? AppTheme.pine : AppTheme.secondary)
                    }
                    .disabled(!canResume)
                    Button { close(); onDelete() } label: {
                        Text("删除").font(.caption.weight(.semibold)).foregroundStyle(.white)
                            .frame(width: actionWidth).frame(maxHeight: .infinity).background(.red)
                    }
                }.buttonStyle(.plain).allowsHitTesting(isRevealed).accessibilityHidden(!isRevealed)
            }
            .overlay {
                SwipeRowTouchSurface(isRevealed: isRevealed, onTap: tap,
                    onSwipeChanged: { dragOffset = $0 }, onSwipeFinished: { translation in
                        withAnimation(.easeOut(duration: 0.2)) {
                            if let translation {
                                if translation <= -24 { revealedID = itemID }
                                if translation >= 24 && isRevealed { revealedID = nil }
                            }
                            dragOffset = 0
                        }
                    })
                    .padding(.trailing, -offset).accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .onDisappear { if isRevealed { revealedID = nil } }
    }

    private func close() { withAnimation(.easeOut(duration: 0.2)) { revealedID = nil } }
    private func tap() { if revealedID != nil { close() } else { onOpen() } }
}
