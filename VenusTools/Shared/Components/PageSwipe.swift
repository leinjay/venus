import SwiftUI

private struct PageSwipeExclusions: PreferenceKey {
    static var defaultValue: [CGRect] { [] }
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

private struct PageSwipe: ViewModifier {
    let reservesBackEdge: Bool
    let action: (CGSize) -> Void
    @State private var exclusions: [CGRect] = []

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(PageSwipeExclusions.self) { exclusions = $0 }
            .simultaneousGesture(DragGesture(minimumDistance: 30, coordinateSpace: .global).onEnded { value in
                guard !reservesBackEdge || value.startLocation.x > 28,
                      !exclusions.contains(where: { $0.contains(value.startLocation) }) else { return }
                action(value.translation)
            })
    }
}

extension View {
    func onPageSwipe(reservesBackEdge: Bool = true, perform action: @escaping (CGSize) -> Void) -> some View {
        modifier(PageSwipe(reservesBackEdge: reservesBackEdge, action: action))
    }

    func pageSwipeExcluded() -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: PageSwipeExclusions.self, value: [geometry.frame(in: .global)])
            }
        }
    }
}
