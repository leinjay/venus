import SwiftUI

struct VenusCanvasContext {
    let size: CGSize
    let scale: CGFloat
    let openOutsideCanvas: (@escaping () -> Void) -> Void
}

struct VenusCanvas<Header: View, Content: View>: View {
    let title: String
    let embeddedHeight: CGFloat
    var initialAnchor: UnitPoint = .topLeading
    var centeringID: AnyHashable?
    var canZoom = true
    var onEnterFullScreen: () -> Void = {}
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: (VenusCanvasContext) -> Content

    @AppStorage("venus.appearance.canvasGrid") private var gridStyle = VenusCanvasGridStyle.dots
    @State private var fullScreen = false
    @State private var pendingAction: (() -> Void)?

    var body: some View {
        surface(fullScreen: false)
            .clipShape(.rect(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(AppTheme.line)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .fullScreenCover(isPresented: $fullScreen, onDismiss: runPendingAction) {
                surface(fullScreen: true)
            }
    }

    private func surface(fullScreen: Bool) -> some View {
        VenusCanvasSurface(
            title: title, fullScreen: fullScreen, embeddedHeight: embeddedHeight,
            initialAnchor: initialAnchor, centeringID: centeringID, canZoom: canZoom, gridStyle: $gridStyle,
            toggleFullScreen: {
                if !fullScreen { onEnterFullScreen() }
                self.fullScreen = !fullScreen
            }, header: header
        ) { size, scale in
            content(VenusCanvasContext(size: size, scale: scale) { action in
                if fullScreen {
                    pendingAction = action
                    self.fullScreen = false
                } else {
                    action()
                }
            })
        }
    }

    private func runPendingAction() {
        let action = pendingAction
        pendingAction = nil
        action?()
    }
}

private struct VenusCanvasSurface<Header: View, Content: View>: View {
    let title: String
    let fullScreen: Bool
    let embeddedHeight: CGFloat
    let initialAnchor: UnitPoint
    let centeringID: AnyHashable?
    let canZoom: Bool
    @Binding var gridStyle: VenusCanvasGridStyle
    let toggleFullScreen: () -> Void
    @ViewBuilder var header: () -> Header
    @ViewBuilder var content: (CGSize, CGFloat) -> Content

    @State private var scale: CGFloat = 1
    @GestureState private var pinchScale: CGFloat = 1
    @State private var resetID: UUID?

    private enum ScrollTarget { case content }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                toolbar
                header()
            }
            .background(AppTheme.surface.opacity(0.93))
            viewport.frame(height: fullScreen ? nil : embeddedHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: fullScreen ? .infinity : nil)
        .background {
            if fullScreen {
                grid.ignoresSafeArea()
            } else {
                grid
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            if fullScreen {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.ink)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            if canZoom {
                canvasButton("缩小", symbol: "minus.magnifyingglass") { changeScale(by: -0.15) }
                canvasButton("放大", symbol: "plus.magnifyingglass") { changeScale(by: 0.15) }
                canvasButton("恢复原始比例并居中", symbol: "arrow.counterclockwise") {
                    scale = 1
                    resetID = UUID()
                }
            }
            Menu {
                Picker("画布背景", selection: $gridStyle) {
                    ForEach(VenusCanvasGridStyle.allCases, id: \.self) { style in
                        Label(style.title, systemImage: style.symbol).tag(style)
                    }
                }
            } label: {
                toolbarIcon(gridStyle.symbol)
            }
            .accessibilityLabel("画布背景")
            .accessibilityValue(gridStyle.title)
            canvasButton(fullScreen ? "退出全屏" : "全屏查看", symbol: fullScreen
                         ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                         action: toggleFullScreen)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
    }

    private var viewport: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    content(size, clamped(scale * pinchScale))
                        .id(ScrollTarget.content)
                        .background {
                            if canZoom {
                                // Position the content after layout has applied the current scale.
                                Color.clear
                                    .onGeometryChange(for: Bool.self) { geometry in
                                        geometry.size.width > 0 && geometry.size.height > 0
                                    } action: { hasSize in
                                        guard hasSize else { return }
                                        if resetID == nil {
                                            proxy.scrollTo(ScrollTarget.content, anchor: initialAnchor)
                                        } else {
                                            withAnimation(.easeOut(duration: 0.2)) {
                                                proxy.scrollTo(ScrollTarget.content, anchor: .center)
                                            }
                                        }
                                    }
                                    .id(centeringID)
                                    .id(resetID)
                                    .allowsHitTesting(false)
                            }
                        }
                        // Leave room to pan in every direction, even when the content is smaller than the viewport.
                        .padding(.horizontal, canZoom ? size.width : 0)
                        .padding(.vertical, canZoom ? size.height : 0)
                        .contentShape(Rectangle())
                }
                .simultaneousGesture(pinch, including: canZoom ? .all : .subviews)
            }
        }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .updating($pinchScale) { value, state, _ in state = value.magnification }
            .onEnded { value in scale = clamped(scale * value.magnification) }
    }

    private func changeScale(by step: CGFloat) {
        withAnimation(.easeInOut(duration: 0.18)) { scale = clamped(scale + step) }
    }

    private func clamped(_ value: CGFloat) -> CGFloat {
        min(2.5, max(0.4, value))
    }

    private func canvasButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { toolbarIcon(symbol) }
            .accessibilityLabel(title)
    }

    private func toolbarIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppTheme.pineDark)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private var grid: some View {
        Canvas { context, size in
            switch gridStyle {
            case .dots:
                var path = Path()
                for y in stride(from: CGFloat(7), to: size.height, by: 14) {
                    for x in stride(from: CGFloat(7), to: size.width, by: 14) {
                        path.addEllipse(in: CGRect(x: x, y: y, width: 1.6, height: 1.6))
                    }
                }
                context.fill(path, with: .color(AppTheme.pine.opacity(0.24)))
            case .lines:
                var path = Path()
                for x in stride(from: CGFloat(10), to: size.width, by: 20) {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                }
                for y in stride(from: CGFloat(10), to: size.height, by: 20) {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(path, with: .color(AppTheme.pine.opacity(0.18)), lineWidth: 0.75)
            }
        }
        .background(AppTheme.canvas)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private enum VenusCanvasGridStyle: String, CaseIterable {
    case dots, lines

    var title: String { self == .dots ? "点状网格" : "线网格" }
    var symbol: String { self == .dots ? "circle.grid.3x3" : "grid" }
}

extension View {
    func venusCanvasScale(_ scale: CGFloat, width: CGFloat? = nil) -> some View {
        VenusCanvasScaleLayout(width: width, scale: scale) {
            scaleEffect(scale, anchor: .topLeading)
        }
    }
}

// Scale the drawing and its scrollable bounds. The timeline applies this per slot to keep its lazy stack.
private struct VenusCanvasScaleLayout: Layout {
    let width: CGFloat?
    var scale: CGFloat

    var animatableData: CGFloat {
        get { scale }
        set { scale = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
        return CGSize(width: (width ?? size.width) * scale, height: size.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: width, height: nil))
    }
}
