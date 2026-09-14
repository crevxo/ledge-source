import SwiftUI

/// The collapsed notch sliver. It is deliberately only the physical cutout;
/// live activity content is presented below it so no status item is covered.
struct ClosedNotchView: View {
    @EnvironmentObject var vm: NotchViewModel
    @EnvironmentObject var settings: SettingsStore
    @ObservedObject private var music = MusicManager.shared
    @ObservedObject private var timers = TimerManager.shared

    var body: some View {
        HStack(spacing: 0) {
            // Anchored against the cutout, not the outer edge: as the width
            // grows the content is uncovered from behind the notch and travels
            // outward, instead of appearing already-outside and being clipped
            // at its far edge.
            leftWing
                .frame(width: wingWidth, alignment: .trailing)
                .clipped()
            // The hardware cutout: nothing may be drawn here.
            Color.clear
                .frame(width: vm.geometry.notchSize.width, height: vm.geometry.notchSize.height)
            rightWing
                .frame(width: wingWidth, alignment: .leading)
                .clipped()
        }
        .frame(height: vm.geometry.notchSize.height)
        .background(WingWidthReader(showsTimer: showsTimerWing))
        .onPreferenceChange(WingWidthPreferenceKey.self) { measured in
            // Never while opening. This view is being torn down as the notch
            // expands, and a stray 0 here collapses the shape to the bare
            // cutout first — which is the "disappears, then expands" flicker.
            guard vm.state == .closed else { return }
            // One width for both sides: the shape then grows evenly and the
            // cutout never has to be nudged back over the hardware notch.
            measuredWingWidth = measured
            let target = wantsWings ? measured : 0
            guard abs(target - vm.wingWidth) > 0.5 else { return }
            withAnimation(ClosedNotchActivityView.bubbleAnimation) {
                vm.wingWidth = target
            }
        }
        .onChange(of: wantsWings) { _, wants in
            guard vm.state == .closed else { return }
            withAnimation(ClosedNotchActivityView.bubbleAnimation) {
                vm.wingWidth = wants ? measuredWingWidth : 0
            }
        }
    }

    /// A running countdown takes the left wing on its own when nothing is
    /// playing, and yields to artwork when something is.
    @ViewBuilder
    private var leftWing: some View {
        if showsMediaWings {
            MediaClosedWingLeft()
        } else if showsTimerWing {
            TimerClosedWing()
        }
    }

    @ViewBuilder
    private var rightWing: some View {
        if showsMediaWings, showsTimerWing {
            // Both live: the countdown is the one with a deadline, so it wins
            // the side that would otherwise hold the visualiser.
            TimerClosedWing()
        } else if showsMediaWings {
            MediaClosedWingRight()
        }
    }

    private var showsTimerWing: Bool {
        settings.liveActivitiesEnabled && settings.timerLiveActivity && timers.isCountdownActive
    }

    private var showsMediaWings: Bool {
        guard settings.mediaLiveActivity, !music.showQuickPeek,
              let playback = music.playback else { return false }
        return playback.hasContent && playback.isPlaying
    }

    private var wingWidth: CGFloat { vm.wingWidth }

    /// Natural width of the wing content, remembered so the wings can expand
    /// again the moment the peek withdraws without waiting to be remeasured.
    @State private var measuredWingWidth: CGFloat = 0

    /// Wings are the Dynamic Island-style layout: only while something is
    /// actually playing, and only when the user asked for it.
    ///
    /// They deliberately stay retracted for the duration of the track-change
    /// peek. A new song announces itself with the pill — artwork, title,
    /// artist — and only once that has withdrawn does the standing activity
    /// take over. Running both at once says the same thing twice.
    private var wantsWings: Bool {
        guard settings.liveActivitiesEnabled, settings.wrapAroundNotch else { return false }
        return showsMediaWings || showsTimerWing
    }
}

// MARK: - Wing measurement

/// Reports the widest intrinsic wing so both sides can share one width.
struct WingWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct WingWidthReader: View {
    var showsTimer: Bool

    var body: some View {
        // Deliberately NOT the real wing views. `.hidden()` does not stop
        // `onAppear` or a `TimelineView`, so measuring with live views ran a
        // second waveform off-screen at full frame rate. The wings' width is
        // fixed by their own layout constants, so it can simply be computed.
        Color.clear
            .preference(key: WingWidthPreferenceKey.self,
                        value: showsTimer ? max(Self.naturalWidth, Self.timerWidth) : Self.naturalWidth)
            .allowsHitTesting(false)
    }

    /// Artwork and the visualiser use the same fixed wing width, with enough
    /// outer clearance for the curved bezel flare and inner clearance for the
    /// physical cutout. Keep this tied to `MediaClosedWingLeft` / Right.
    static let naturalWidth: CGFloat = ClosedMediaWingMetrics.width

    /// Ring (14) + gap (5) + "88:88" at 12pt rounded monospaced (~38) inside
    /// 8pt padding per side. Keep in step with `TimerClosedWing`.
    static let timerWidth: CGFloat = 14 + 5 + 38 + 16
}

/// Activity strip below the physical notch. Time-bounded system events and HUD
/// interactions always appear here; now playing can additionally be kept up for
/// as long as a track plays (`persistentMediaActivity`), Dynamic Island style.
struct ClosedNotchActivityView: View {
    @EnvironmentObject var settings: SettingsStore

    @ObservedObject private var peek = SneakPeekCoordinator.shared
    @ObservedObject private var battery = BatteryMonitor.shared
    @ObservedObject private var music = MusicManager.shared

    /// Transient battery/bluetooth event live activity.
    @State private var transientEvent: TransientEvent?
    @State private var transientHideTask: Task<Void, Never>?

    enum TransientEvent: Equatable {
        case battery
        case bluetooth(BluetoothEvent)

        static func == (lhs: TransientEvent, rhs: TransientEvent) -> Bool {
            switch (lhs, rhs) {
            case (.battery, .battery): return true
            case let (.bluetooth(a), .bluetooth(b)):
                return a.deviceName == b.deviceName && a.connected == b.connected
            default: return false
            }
        }
    }

    /// Identity of whatever is currently showing. Changing it is what drives the
    /// bubble in and out, including one pill replacing another.
    private var activityKey: String {
        guard settings.liveActivitiesEnabled else { return "none" }
        if let event = transientEvent {
            switch event {
            case .battery:
                return settings.batteryLiveActivity ? "battery-\(battery.eventStatusText)" : "none"
            case .bluetooth(let bt):
                return "bluetooth-\(bt.deviceName)-\(bt.connected)"
            }
        }
        if settings.mediaLiveActivity, showsMedia { return "peek" }
        if peek.visible { return "hud" }
        return "none"
    }

    static let bubbleAnimation = Animation.spring(response: 0.42, dampingFraction: 0.76)

    /// The brief peek on a track change, plus — when the user wants it — a
    /// standing now-playing pill for as long as something is actually playing.
    private var showsMedia: Bool {
        if music.showQuickPeek { return true }
        // With the wings up, a standing pill below would say the same thing
        // twice. The brief track-change peek still runs, since the wings carry
        // no title.
        guard settings.persistentMediaActivity, !settings.wrapAroundNotch,
              let playback = music.playback else { return false }
        return playback.isPlaying && playback.hasContent
    }

    var body: some View {
        NotchGlassContainer {
            ZStack {
                activity
                    .transition(.notchBubble)
                    .id(activityKey)
            }
        }
        .animation(Self.bubbleAnimation, value: activityKey)
        .onReceive(BatteryMonitor.shared.events) { _ in
            showTransient(.battery)
        }
        .onReceive(BluetoothMonitor.shared.events) { event in
            showTransient(.bluetooth(event))
        }
    }

    // MARK: Activity content

    @ViewBuilder
    private var activity: some View {
        if settings.liveActivitiesEnabled, let event = transientEvent {
            switch event {
            case .battery:
                if settings.batteryLiveActivity {
                    eventPill(icon: "battery.100", text: battery.eventStatusText, color: batteryEventColor)
                }
            case .bluetooth(let btEvent):
                eventPill(
                    icon: btEvent.connected ? "bluetooth" : "bluetooth.slash",
                    text: btEvent.deviceName,
                    color: btEvent.connected ? .blue : .primary.opacity(0.8)
                )
            }
        } else if settings.liveActivitiesEnabled,
                  settings.mediaLiveActivity,
                  showsMedia {
            MediaQuickPeekView()
                .notchPillSurface()
                .allowsHitTesting(false)
        } else if settings.liveActivitiesEnabled, peek.visible {
            // The wings were built to fill a full-width closed notch, so pinning
            // them to 70 pt each truncated "Brightness" and squeezed the bar.
            // Let the label take the width it needs and give the bar a fixed,
            // readable share of what is left.
            HStack(spacing: 4) {
                HUDWingLeftView()
                    .fixedSize(horizontal: true, vertical: false)
                HUDWingRightView()
                    .frame(width: 104)
            }
            .padding(.trailing, 2)
            .frame(height: 28)
            .notchPillSurface()
        }
    }

    private func eventPill(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(text).lineLimit(1)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .notchPillSurface()
    }

    private var batteryEventColor: Color {
        if case .lowBattery = battery.lastEvent { return .red }
        return battery.isCharging || battery.isCharged ? .green : .primary
    }

    private func showTransient(_ event: TransientEvent) {
        guard settings.liveActivitiesEnabled else { return }
        transientHideTask?.cancel()
        withAnimation(Self.bubbleAnimation) {
            transientEvent = event
        }
        transientHideTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(Self.bubbleAnimation) {
                transientEvent = nil
            }
        }
    }
}

// MARK: - Glass surface

/// The pill's material. On macOS 26 it is Liquid Glass with a light smoke
/// tint, so it sits naturally under the black notch.
///
/// Glass flips itself to a light appearance over bright content however dark
/// it is tinted, and hands that appearance down to what it contains. So every
/// colour inside a pill is semantic (`.primary`, `.secondary`) rather than
/// white: over a white page the text turns dark with the glass instead of
/// vanishing into it. Earlier systems keep the solid black capsule, where the
/// panel's dark appearance resolves the same colours to white.
private struct NotchPillSurface: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.tint(.black.opacity(0.3)), in: Capsule(style: .continuous))
        } else {
            content.background(
                Capsule(style: .continuous)
                    .fill(Color.black.opacity(0.96))
                    .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
            )
        }
    }
}

extension View {
    fileprivate func notchPillSurface() -> some View { modifier(NotchPillSurface()) }
}

/// Glass shapes sharing a container blend into each other as they overlap, so
/// when one pill replaces another mid-transition they merge like liquid rather
/// than crossfading as two separate panes.
private struct NotchGlassContainer<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 14) { content }
        } else {
            content
        }
    }
}

// MARK: - Bubble transition

extension AnyTransition {
    /// Rises out of the notch and retracts back into it: the pill scales up
    /// from its top edge while dropping down from behind the cutout, and
    /// reverses on the way out.
    static var notchBubble: AnyTransition {
        .modifier(
            active: NotchBubbleModifier(progress: 0),
            identity: NotchBubbleModifier(progress: 1)
        )
    }
}

private struct NotchBubbleModifier: ViewModifier, Animatable {
    /// 0 = tucked inside the notch, 1 = fully emerged.
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            // Anchored at the top so it grows downward out of the cutout
            // instead of expanding from its own centre.
            .scaleEffect(x: 0.62 + 0.38 * progress,
                         y: 0.30 + 0.70 * progress,
                         anchor: .top)
            .offset(y: -16 * (1 - progress))
            .opacity(progress)
            .blur(radius: 2.5 * (1 - progress))
    }
}
