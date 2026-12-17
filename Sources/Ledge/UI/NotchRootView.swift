import SwiftUI

/// Root SwiftUI view hosted in the notch panel. Draws the morphing notch shape
/// and switches between the closed sliver and the open hub.
struct NotchRootView: View {
    @EnvironmentObject var vm: NotchViewModel
    @EnvironmentObject var settings: SettingsStore
    /// Drives the surface independently from `vm.state`. The panel window has
    /// to expand before SwiftUI receives the open state; tying the shell size
    /// straight to that state is what let the open content pop in at its final
    /// centre position.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                    .padding(.top, island.alert != nil && settings.alertStyle == .pill ? 6 : 0)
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
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.19)) { view in
            view.clipShape(MenuBarRevealMask(
                side: vm.revealedSide,
                cutoutWidth: vm.geometry.notchSize.width,
                height: vm.geometry.topEdgeRenderMargin + (vm.state == .open
                    ? vm.geometry.menuBarFrame.height : vm.geometry.notchSize.height),
                expanded: vm.state == .open
            ))
        }
        .ignoresSafeArea()
        .onAppear {
            openRevealProgress = vm.state == .open ? 1 : 0
        }
        .onChange(of: vm.state) { _, state in
            if state == .open {
                // First render the expanded content behind the *closed* notch,
                // then grow the shell on the next display pass. That gives the
                // clip shape a real source geometry to reveal from.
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
        if vm.state == .closed, island.alert == nil, let secondary = island.secondary,
           secondary != .nowPlaying || !island.hidesCompactMusic {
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
                    // The shell is the animation. Keeping the content at its
                    // final layout and inserting it without a separate fade or
                    // scale lets the animating notch clip reveal it from the
                    // cutout downward instead of popping it into the middle of
                    // an already-expanded panel.
                    .transition(.asymmetric(
                        insertion: .identity,
                        removal: .opacity.animation(.easeOut(duration: 0.16))
                    ))
            } else {
                ClosedNotchView()
                    .frame(width: vm.closedSize.width, height: vm.closedSize.height)
                    // Let the enclosing shell carry the morph. Scaling this
                    // independent layer made the closed notch read as a second
                    // animation, disconnected from the expanding surface.
                    .transition(.opacity.animation(.easeInOut(duration: 0.16).delay(0.08)))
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
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: LyricsManager.shared.bilingual)
        // The island's soft shadow, which lifts it off whatever is below.
        .shadow(color: .black.opacity(vm.state == .open ? 0.4 : 0), radius: 18, y: 8)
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
            Button("AirPods controls…") { vm.openAirPodsHelp() }
                .disabled(vm.expanded == .request && vm.state == .open)
            Button("Settings…") {
                NotificationCenter.default.post(name: .ledgeOpenSettings, object: nil)
            }
            Divider()
            Button("Quit Ledge") { NSApp.terminate(nil) }
        }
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

    /// The cover's colour behind the open player. Each colour is its own layer, keyed by `id`, so a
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

    /// The cover's colour, either rising from black at the top (default) or as
    /// one solid fill. Nothing else is layered over it, so it stays true to the art.
    private func glowLayer(_ tint: Color) -> some View {
        Group {
            if settings.artworkFill == "solid" {
                shape.fill(tint)
            } else {
                shape.fill(LinearGradient(
                    // Stays black across the strip beside the camera housing,
                    // then eases in, so the top blends into the hardware notch.
                    stops: [.init(color: tint.opacity(0), location: 0.0),
                            .init(color: tint.opacity(0), location: 0.14),
                            .init(color: tint.opacity(0.35), location: 0.45),
                            .init(color: tint, location: 1.0)],
                    startPoint: .top, endPoint: .bottom))
            }
        }
    }
}
