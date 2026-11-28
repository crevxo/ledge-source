import SwiftUI

/// Root SwiftUI view hosted in the notch panel. Draws the morphing notch shape
/// and switches between the closed sliver and the open hub.
struct NotchRootView: View {
    @EnvironmentObject var vm: NotchViewModel
    @EnvironmentObject var settings: SettingsStore
    @State private var isHoveringGrip = false
    @State private var dragStartSize: CGSize?
    /// Drives the surface independently from `vm.state`. The panel window has
    /// to expand before SwiftUI receives the open state; tying the shell size
    /// straight to that state is what let the open content pop in at its final
    /// centre position.
    @State private var openRevealProgress: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            notch
                .overlay(alignment: .topTrailing) { minimalBubble }
                // Above the pill strip so a pill sliding upward passes behind
                // the cutout instead of over it.
                .zIndex(1)
            if vm.state == .closed {
                IslandPillStrip()
                    .padding(.top, 6)
                    .transition(.opacity)
                    .zIndex(0)
            }
            Spacer(minLength: 0)
        }
        // Match the panel's offscreen render margin. The clipped shape begins
        // at the real screen edge; only this cap lives above the display.
        .padding(.top, vm.geometry.topEdgeRenderMargin)
        .overlay(alignment: .top) {
            if vm.geometry.topEdgeRenderMargin > 0 {
                Rectangle()
                    .fill(.black)
                    .frame(width: renderedNotchWidth,
                           height: vm.geometry.topEdgeRenderMargin)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .onAppear {
            openRevealProgress = vm.state == .open ? 1 : 0
        }
        .onChange(of: vm.state) { _, state in
            if state == .open {
                // First render the expanded content behind the *closed* notch,
                // then grow the shell on the next display pass. That gives the
                // clip shape a real source geometry to reveal from.
                openRevealProgress = 0
                DispatchQueue.main.async {
                    guard vm.state == .open else { return }
                    withAnimation(NotchViewModel.openAnimation) {
                        openRevealProgress = 1
                    }
                }
            } else {
                withAnimation(NotchViewModel.closeAnimation) {
                    openRevealProgress = 0
                }
            }
        }
    }

    /// A second running activity sits beside the island as a small circle,
    /// detached from it, as on iPhone. Outside the notch's hover shape, so
    /// pointing at it does not open the notch.
    @ObservedObject private var island = IslandCoordinator.shared

    @ViewBuilder
    private var minimalBubble: some View {
        if vm.state == .closed, island.alert == nil, let secondary = island.secondary {
            let diameter = vm.geometry.notchSize.height
            IslandMinimalBubble(activity: secondary, diameter: diameter)
                .id(secondary.id)
                .offset(x: IslandMetrics.bubbleGap + diameter)
                .transition(.scale(scale: 0.3, anchor: .leading).combined(with: .opacity))
                .animation(ClosedNotchView.morph, value: secondary.id)
        }
    }

    /// Grow the bezel flare with the wings. At rest it is exactly zero, so the
    /// app never paints beyond the hardware cutout; at full extension it gets
    /// the six-point curve visible on real pixels beside the notch.
    private var closedTopRadius: CGFloat {
        min(6, max(0, vm.wingWidth))
    }

    private var renderedNotchWidth: CGFloat {
        surfaceSize.width
    }

    private var surfaceSize: CGSize {
        let closed = vm.closedSize
        let open = vm.openSize
        let progress = openRevealProgress.clamped(to: 0...1)
        return CGSize(
            width: closed.width + (open.width - closed.width) * progress,
            height: closed.height + (open.height - closed.height) * progress
        )
    }

    private var notchShape: NotchShape {
        let progress = openRevealProgress.clamped(to: 0...1)
        return NotchShape(
            topCornerRadius: closedTopRadius + (12 - closedTopRadius) * progress,
            bottomCornerRadius: 13 + (settings.openCornerRadius - 13) * progress
        )
    }

    private var notch: some View {
        ZStack(alignment: .top) {
            if vm.state == .open {
                OpenNotchView()
                    .frame(width: vm.openSize.width, height: vm.openSize.height)
                    // Only the player is resizable; the other expanded views are
                    // sized to their content.
                    .overlay(alignment: .bottom) { if vm.expanded == .media { resizeGrips } }
                    // The shell is the animation. Keeping the content at its
                    // final layout and inserting it without a separate fade or
                    // scale lets the animating notch clip reveal it from the
                    // cutout downward instead of popping it into the middle of
                    // an already-expanded panel.
                    .transition(.identity)
            } else {
                ClosedNotchView()
                    .frame(width: vm.closedSize.width, height: vm.closedSize.height)
                    // Let the enclosing shell carry the morph. Scaling this
                    // independent layer made the closed notch read as a second
                    // animation, disconnected from the expanding surface.
                    .transition(.opacity)
            }
        }
        // Do not accept the panel's always-large proposal while closed. This is
        // what keeps the black surface exactly on the hardware cutout instead
        // of stretching across the menu bar.
        .frame(
            width: surfaceSize.width,
            height: surfaceSize.height,
            alignment: .top
        )
        .background(
            NotchSurfaceBackground(shape: notchShape, isOpen: vm.state == .open)
        )
        .clipShape(notchShape)
        .overlay {
            // Glow only when open — and always present in the hierarchy with
            // stable identity, faded via opacity. Conditionally INSERTING the
            // stroke would lay it out at the final open bounds instantly while
            // the shape is still morphing (it would have no prior geometry to
            // interpolate from).
            notchShape
                .stroke(settings.accentColor.opacity(0.38), lineWidth: 0.75)
                .shadow(color: settings.accentColor.opacity(0.3), radius: 3)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .white, location: 0.045),
                            .init(color: .white, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .opacity(settings.showBorderGlow && vm.state == .open ? 1 : 0)
                .allowsHitTesting(false)
        }
        .contentShape(notchShape)
        .onHover { hovering in
            switch vm.state {
            case .closed:
                vm.hoverChanged(hovering)
            case .open:
                if hovering {
                    vm.cancelPendingClose()
                } else {
                    vm.mouseExitedOpenNotch()
                }
            }
        }
        .onTapGesture {
            if vm.state == .closed { vm.open() }
        }
        .contextMenu {
            Button(vm.state == .open ? "Close Ledge" : "Open Ledge") { vm.toggle() }
            Button("Settings…") {
                NotificationCenter.default.post(name: .ledgeOpenSettings, object: nil)
            }
            Divider()
            Button("Quit Ledge") { NSApp.terminate(nil) }
        }
    }


    // MARK: - Drag to resize

    /// Grips along the bottom of the open notch. Horizontal travel maps 1:1 to
    /// the width. The panel is centred, so the edge moves at half the pointer's
    /// speed; matching the pointer instead means doubling the width per pixel,
    /// which is far too twitchy to land on a size.
    private var resizeGrips: some View {
        HStack(spacing: 0) {
            grip(width: 22, height: 22, cursor: .resizeUpDown, axis: [.horizontal, .vertical], mirrored: true)
            grip(width: nil, height: 9, cursor: .resizeUpDown, axis: [.vertical], mirrored: false)
            grip(width: 22, height: 22, cursor: .resizeUpDown, axis: [.horizontal, .vertical], mirrored: false)
        }
        .overlay(alignment: .bottom) {
            // Small visual affordance so the grip is discoverable at all.
            Capsule()
                .fill(Color.white.opacity(isHoveringGrip || vm.isResizing ? 0.35 : 0.12))
                .frame(width: 34, height: 3)
                .padding(.bottom, 3)
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.15), value: isHoveringGrip)
        }
    }

    private struct ResizeAxis: OptionSet {
        let rawValue: Int
        static let horizontal = ResizeAxis(rawValue: 1)
        static let vertical = ResizeAxis(rawValue: 2)
    }

    @ViewBuilder
    private func grip(width: CGFloat?, height: CGFloat, cursor: NSCursor,
                      axis: ResizeAxis, mirrored: Bool) -> some View {
        Color.clear
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHoveringGrip = hovering
                // set/arrow rather than push/pop: a missed exit event would
                // otherwise leave the cursor stack unbalanced and stuck.
                (hovering ? cursor : NSCursor.arrow).set()
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let limits = vm.resizeLimits()
                        let base = dragStartSize ?? vm.openSize
                        if dragStartSize == nil { dragStartSize = base }
                        var size = base
                        if axis.contains(.horizontal) {
                            let travel = mirrored ? -value.translation.width : value.translation.width
                            size.width = (base.width + travel)
                                .clamped(to: limits.width)
                        }
                        if axis.contains(.vertical) {
                            size.height = (base.height + value.translation.height)
                                .clamped(to: limits.height)
                        }
                        vm.liveOpenSize = size
                    }
                    .onEnded { _ in
                        dragStartSize = nil
                        vm.commitOpenSize()
                    }
            )
    }
}

/// Isolates now-playing tint updates to the painted surface. Keeping the music
/// manager on `NotchRootView` invalidated the entire layout, hover region, and
/// reveal geometry for every playback payload even when only this fill changed.
private struct NotchSurfaceBackground: View {
    let shape: NotchShape
    let isOpen: Bool

    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var music = MusicManager.shared

    private var fill: AnyShapeStyle {
        // Closed = always pure black: the shape merges with the hardware notch,
        // and any gradient visibly "breaks" across the cutout.
        guard isOpen else { return AnyShapeStyle(Color.black) }
        switch settings.backgroundStyle {
        case "gradient":
            return AnyShapeStyle(LinearGradient(
                colors: [Color(hex: settings.gradientStartHex), Color(hex: settings.gradientEndHex)],
                startPoint: .top, endPoint: .bottom))
        default:
            // "artwork" paints black here and adds its colour in `artworkGlow`,
            // so the colour can cross-fade between tracks.
            return AnyShapeStyle(Color.black)
        }
    }

    private var showsArtworkGlow: Bool {
        isOpen && settings.backgroundStyle == "artwork" && music.artworkBackground != nil
    }

    var body: some View {
        shape
            .fill(fill)
            .overlay { artworkGlow }
            .shadow(color: .black.opacity(isOpen ? 0.6 : 0), radius: 14, y: 6)
    }

    /// Black at the top, where the open notch meets the hardware cutout, rising
    /// into the cover's colour toward the bottom, with a soft bloom behind the
    /// artwork on the left. Each colour is its own layer, keyed by `id`, so a
    /// track change cross-fades two layers instead of relying on SwiftUI to
    /// interpolate gradient colours, which it doesn't do reliably in a fill.
    private var artworkGlow: some View {
        ZStack {
            if showsArtworkGlow, let tint = music.artworkBackground {
                glowLayer(tint)
                    .id(tint)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.7), value: music.artworkBackground)
        .animation(.easeInOut(duration: 0.25), value: showsArtworkGlow)
        .allowsHitTesting(false)
    }

    private func glowLayer(_ tint: Color) -> some View {
        ZStack {
            shape.fill(LinearGradient(
                stops: [.init(color: .clear, location: 0.0),
                        .init(color: tint.opacity(0.55), location: 0.55),
                        .init(color: tint, location: 1.0)],
                startPoint: .top, endPoint: .bottom))
            shape.fill(RadialGradient(
                colors: [tint.opacity(0.7), .clear],
                center: UnitPoint(x: 0.18, y: 0.7), startRadius: 0, endRadius: 260))
        }
    }
}
