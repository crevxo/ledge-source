import AppKit
import SwiftUI

/// Opt-in, read-only companion shown only while macOS reports the screen locked.
@MainActor
final class LockScreenCompanionManager {
    static let shared = LockScreenCompanionManager()
    private var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private init() {}

    func start() {
        guard observers.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        observers = [
            center.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.show() }
            },
            center.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.hide() }
            },
        ]
    }

    func stop() {
        let center = DistributedNotificationCenter.default()
        observers.forEach(center.removeObserver)
        observers.removeAll()
        hide()
    }

    private func show() {
        guard SettingsStore.shared.lockScreenCompanionEnabled,
              let screen = NSScreen.main else { return }
        let width: CGFloat = 420
        let frame = NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - 150, width: width, height: 92)
        let panel = window ?? NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(frame, display: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .screenSaver
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: LockScreenCompanionView())
        window = panel
        panel.orderFrontRegardless()
    }

    private func hide() { window?.orderOut(nil) }
}

private struct LockScreenCompanionView: View {
    @ObservedObject private var music = MusicManager.shared
    @ObservedObject private var timer = TimerManager.shared
    @ObservedObject private var weather = WeatherManager.shared
    @ObservedObject private var battery = BatteryMonitor.shared

    var body: some View {
        HStack(spacing: 14) {
            if let playback = music.playback, playback.hasContent {
                VStack(alignment: .leading, spacing: 2) {
                    Text(playback.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(playback.artist).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if timer.countdownPhase == .running {
                Label(MediaPlaybackState.formatTime(timer.countdownRemaining), systemImage: "timer").monospacedDigit()
            }
            if let snapshot = weather.snapshot {
                Label("\(Int(snapshot.temperature.rounded()))°", systemImage: snapshot.symbol)
            }
            if battery.hasBattery {
                Label("\(battery.percentage)%", systemImage: battery.isCharging ? "battery.100.bolt" : "battery.100")
            }
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(.black.opacity(0.86), in: Capsule())
    }
}
