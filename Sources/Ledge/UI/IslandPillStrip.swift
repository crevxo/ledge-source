import SwiftUI

/// Alerts as glass pills below the notch, the look from before the island.
/// Used when the alert style is `.pill`; in the `.notch` style the island
/// shows alerts itself and this strip stays empty.
struct IslandPillStrip: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var vm: NotchViewModel
    @ObservedObject private var island = IslandCoordinator.shared

    private static let response = 0.36
    static let bubbleAnimation = Animation.spring(response: response, dampingFraction: 0.62)
    // The pill is tucked behind the notch before the spring finishes settling.
    static let returnDelay = Duration.seconds(response * 0.6)

    private var shown: IslandAlert? {
        settings.alertStyle == .pill ? island.alert : nil
    }

    var body: some View {
        NotchGlassContainer {
            ZStack {
                if let alert = shown {
                    AlertPill(alert: alert)
                        .background(GeometryReader { proxy in
                            Color.clear
                                .onChange(of: proxy.size, initial: true) { _, size in
                                    guard alert == .airPodsControls || alert == .hud else {
                                        vm.pillFrame = .zero
                                        return
                                    }
                                    let screen = vm.geometry.screenFrame
                                    vm.pillFrame = CGRect(x: screen.midX - size.width / 2,
                                        y: screen.maxY - vm.closedSize.height - 6 - size.height,
                                        width: size.width, height: size.height)
                                }
                        })
                        .transition(.notchBubble)
                        .id(alert.key)
                }
            }
        }
        .animation(Self.bubbleAnimation, value: shown?.key)
        .onChange(of: shown) { _, next in if next == nil { vm.pillFrame = .zero } }
        .onDisappear { vm.pillFrame = .zero }
    }
}

/// One alert drawn as a pill. Colours inside are semantic so they flip with
/// the glass over bright content.
struct AlertPill: View {
    @EnvironmentObject private var vm: NotchViewModel
    let alert: IslandAlert

    var body: some View {
        switch alert {
        case .airPodsControls:
            HStack(spacing: 10) {
                Button { vm.openAirPodsHelp() } label: {
                    Label("AirPods controls · Troubleshoot", systemImage: "airpodspro")
                }
                Divider().frame(height: 12)
                Button { AirPodsMonitor.shared.dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 22, height: 26)
                }.accessibilityLabel("Dismiss")
            }
            .buttonStyle(.ledgePlain)
            .font(.system(size: 12, weight: .semibold))
            .padding(.leading, 14).padding(.trailing, 6)
            .frame(height: 32)
            .notchPillSurface()
        case .trackChange:
            MediaQuickPeekView()
                .notchPillSurface()
                .allowsHitTesting(false)
        case .hud:
            HStack(spacing: 4) {
                HUDWingLeftView()
                    .fixedSize(horizontal: true, vertical: false)
                HUDWingRightView()
                    .frame(width: 104)
            }
            .padding(.trailing, 2)
            .frame(height: 28)
            .notchPillSurface()
        case .battery(let event):
            BatteryPill(event: event)
        case .bluetooth(let event):
            // "bluetooth" is not an SF Symbol, which left the old pill with no
            // icon; the device's own kind is.
            eventPill(icon: event.deviceKind.symbolName,
                      text: event.battery?.headline.map { "\(event.deviceName)  \($0)%" } ?? event.deviceName,
                      color: event.connected ? .blue : .primary.opacity(0.8))
        case .capsLock(let on):
            eventPill(icon: on ? "capslock.fill" : "capslock",
                      text: on ? "Caps Lock On" : "Caps Lock Off",
                      color: on ? .green : .primary)
        case .transferFinished(let transfer):
            eventPill(icon: "checkmark.circle.fill",
                      text: "\(TransferMath.finishedVerb(transfer.kind)) \(transfer.name)",
                      color: .green)
        }
    }

    private func eventPill(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(text).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .notchPillSurface()
    }
}

private struct BatteryPill: View {
    let event: BatteryEvent
    @ObservedObject private var battery = BatteryMonitor.shared

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "battery.100").font(.system(size: 11, weight: .semibold))
            Text(BatteryMonitor.statusText(for: event, isCharging: battery.isCharging)).lineLimit(1)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .notchPillSurface()
    }

    private var color: Color {
        if case .lowBattery = event { return .red }
        return battery.isCharging || battery.isCharged ? .green : .primary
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
    func notchPillSurface() -> some View { modifier(NotchPillSurface()) }
}

/// Glass shapes sharing a container blend into each other as they overlap, so
/// when one pill replaces another mid-transition they merge like liquid rather
/// than crossfading as two separate panes.
struct NotchGlassContainer<Content: View>: View {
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
