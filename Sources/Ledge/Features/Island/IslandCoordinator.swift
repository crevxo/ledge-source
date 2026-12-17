import AppKit
import Combine
import SwiftUI

/// Something that stays in the island for as long as it lasts.
enum IslandActivity: Equatable, Identifiable {
    case nowPlaying
    case transfers([FileTransfer])

    var id: String {
        switch self {
        case .nowPlaying: return "nowPlaying"
        case .transfers: return "transfers"
        }
    }

    /// Which activity takes the wings when several run at once. Music yields,
    /// as it does on iPhone.
    var priority: Int {
        switch self {
        case .transfers: return 2
        case .nowPlaying: return 1
        }
    }
}

/// Something that takes the island over briefly and then gives it back.
enum IslandAlert: Equatable {
    case airPodsControls
    case trackChange
    case battery(BatteryEvent)
    case bluetooth(BluetoothEvent)
    case capsLock(Bool)
    case transferFinished(FileTransfer)
    /// Volume or brightness, for as long as the HUD coordinator keeps it up.
    case hud

    @MainActor
    func isEnabled(in settings: SettingsStore) -> Bool {
        guard settings.liveActivitiesEnabled else { return false }
        switch self {
        case .airPodsControls: return settings.airPodsControlAlerts
        case .trackChange: return settings.mediaLiveActivity
        case .battery(.lowBattery): return settings.batteryLiveActivity && settings.lowBatteryAlerts
        case .battery: return settings.batteryLiveActivity
        case .bluetooth: return settings.bluetoothLiveActivity
        case .capsLock: return settings.capsLockAlerts
        case .transferFinished: return settings.transferActivity
        case .hud: return true
        }
    }

    /// Changes whenever the content does, so a replacement alert crossfades.
    var key: String {
        switch self {
        case .airPodsControls: return "airPodsControls"
        case .trackChange: return "track"
        case .battery(let event): return "battery:\(event)"
        case .bluetooth(let event): return "bluetooth:\(event.address):\(event.connected)"
        case .capsLock(let on): return "caps:\(on)"
        case .transferFinished(let transfer): return "done:\(transfer.name)"
        case .hud: return "hud"
        }
    }
}

enum IslandPresentation: Equatable {
    case idle
    case compact(IslandActivity)
    case alert(IslandAlert)

    /// Width of each wing. Both sides always match, so the shape grows evenly
    /// and the hardware cutout stays exactly where it is.
    var wingWidth: CGFloat {
        switch self {
        case .idle: return 0
        case .compact(let activity):
            switch activity {
            case .nowPlaying: return IslandMetrics.compactWing
            // Icon and progress ring each need a little more than the music
            // wing, which is sized to its artwork.
            case .transfers: return 46
            }
        case .alert(let alert):
            switch alert {
            case .airPodsControls: return 132
            case .trackChange: return 150
            case .battery: return 112
            case .bluetooth: return 142
            case .capsLock: return 104
            case .transferFinished: return 142
            case .hud: return 124
            }
        }
    }

    var key: String {
        switch self {
        case .idle: return "idle"
        case .compact(let activity): return activity.id
        case .alert(let alert): return alert.key
        }
    }
}

enum IslandMetrics {
    static let compactWing: CGFloat = ClosedMediaWingMetrics.width
    /// Icon on one side, "88:88" on the other.
    static let timerWing: CGFloat = 62
    /// The minimal bubble is a circle as tall as the island.
    static let bubbleGap: CGFloat = 6
}

/// Decides what the island shows. Everything that can appear around the notch
/// reports in here; views only read the result.
@MainActor
final class IslandCoordinator: ObservableObject {
    static let shared = IslandCoordinator()

    /// Ongoing activities, most important first. The first takes the wings,
    /// the second becomes the minimal bubble beside the island.
    @Published private(set) var activities: [IslandActivity] = []
    @Published private(set) var alert: IslandAlert?

    var primary: IslandActivity? { activities.first }
    var secondary: IslandActivity? { activities.count > 1 ? activities[1] : nil }

    // Keep music out of both the wings and the secondary bubble until
    // the departing track pill has finished its return animation.
    @Published private var returningTrackPill = false
    private var trackReturnTask: Task<Void, Never>?

    var hidesCompactMusic: Bool {
        Self.hidesCompactMusic(pillStyle: settings.alertStyle == .pill, alert: alert,
                               returning: returningTrackPill)
    }

    nonisolated static func hidesCompactMusic(pillStyle: Bool, alert: IslandAlert?, returning: Bool) -> Bool {
        pillStyle && (alert == .trackChange || returning)
    }

    var presentation: IslandPresentation {
        if let alert, settings.alertStyle == .notch { return .alert(alert) }
        if primary == .nowPlaying && hidesCompactMusic { return .idle }
        if let primary { return .compact(primary) }
        return .idle
    }

    private let settings = SettingsStore.shared
    private var cancellables: Set<AnyCancellable> = []
    private var alertTask: Task<Void, Never>?
    /// Set by clicking the minimal bubble: the user asked for this one up front.
    private var pinnedPrimaryID: String?
    private var started = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        let music = MusicManager.shared

        music.$playback.map { _ in () }
            .merge(with: TransferMonitor.shared.$transfers.map { _ in () })
            .merge(with: settings.objectWillChange.map { _ in () })
            .merge(with: music.objectWillChange.map { _ in () })
            // @Published and objectWillChange both fire before the value
            // lands; read it on the next turn.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.recomputeActivities() }
            .store(in: &cancellables)

        // Use the published value immediately so the new artwork cannot
        // reach the compact view for one frame before the pill appears.
        music.$showQuickPeek
            .removeDuplicates()
            .sink { [weak self] showing in
                guard let self else { return }
                if showing, self.settings.liveActivitiesEnabled, self.settings.mediaLiveActivity {
                    // The manager times the peek itself; mirror it.
                    self.present(.trackChange, for: nil)
                } else if !showing, self.alert == .trackChange {
                    self.dismissAlert()
                }
            }
            .store(in: &cancellables)

        BatteryMonitor.shared.events
            .sink { [weak self] event in self?.present(.battery(event), for: 3) }
            .store(in: &cancellables)

        BluetoothMonitor.shared.events
            .sink { [weak self] event in self?.present(.bluetooth(event), for: 3.5) }
            .store(in: &cancellables)
        BluetoothMonitor.shared.batteryUpdates
            .sink { [weak self] event in
                // Refresh the alert in place if it is still up; never re-raise it.
                guard let self, case .bluetooth(let shown)? = self.alert, shown.address == event.address else { return }
                self.alert = .bluetooth(event)
            }
            .store(in: &cancellables)

        CapsLockMonitor.shared.changes
            .sink { [weak self] on in
                guard let self, self.settings.capsLockAlerts else { return }
                self.present(.capsLock(on), for: 1.6)
            }
            .store(in: &cancellables)

        TransferMonitor.shared.completions
            .sink { [weak self] transfer in
                guard let self, self.settings.transferActivity else { return }
                self.present(.transferFinished(transfer), for: 3)
            }
            .store(in: &cancellables)

        SneakPeekCoordinator.shared.$visible
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                guard let self else { return }
                if visible, self.settings.liveActivitiesEnabled {
                    self.present(.hud, for: nil)
                } else if !visible, self.alert == .hud {
                    self.dismissAlert()
                }
            }
            .store(in: &cancellables)

        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.applyMonitorSettings() }
            .store(in: &cancellables)
        applyMonitorSettings()
        recomputeActivities()
    }

    /// Clicking the minimal bubble brings its activity into the wings.
    func promoteSecondary() {
        guard let secondary else { return }
        pinnedPrimaryID = secondary.id
        withAnimation(ClosedNotchView.morph) { recomputeActivities() }
    }

    /// Development only: raises an alert through the normal path, gated by the
    /// same `debug.remoteControl` default as the rest of the debug channel.
    func debugPresent(_ alert: IslandAlert, for duration: TimeInterval) {
        present(alert, for: duration, preview: true)
    }

    // MARK: Activities

    private func recomputeActivities() {
        guard settings.liveActivitiesEnabled else {
            if !activities.isEmpty { activities = [] }
            return
        }
        var next: [IslandActivity] = []
        let music = MusicManager.shared
        if settings.wrapAroundNotch, music.mediaEnabled,
           let playback = music.playback, playback.hasContent, playback.isPlaying {
            next.append(.nowPlaying)
        }
        if settings.transferActivity, !TransferMonitor.shared.transfers.isEmpty {
            next.append(.transfers(TransferMonitor.shared.transfers))
        }

        next.sort { $0.priority > $1.priority }
        if let pinned = pinnedPrimaryID {
            if let index = next.firstIndex(where: { $0.id == pinned }) {
                next.insert(next.remove(at: index), at: 0)
            } else {
                pinnedPrimaryID = nil
            }
        }
        if next != activities { activities = next }
    }

    private func applyMonitorSettings() {
        if let alert, !alert.isEnabled(in: settings) { dismissAlert() }
        let enabled = settings.liveActivitiesEnabled
        if !enabled { pinnedPrimaryID = nil }
        enabled && settings.transferActivity ? TransferMonitor.shared.start() : TransferMonitor.shared.stop()
        enabled && settings.capsLockAlerts ? CapsLockMonitor.shared.start() : CapsLockMonitor.shared.stop()
    }

    // A suggestion must never replace a call, a HUD or another alert.
    func showAirPodsIssue() -> Bool {
        guard alert == nil, BannerRequestWatcher.shared.request == nil else { return false }
        present(.airPodsControls, for: 10)
        return alert == .airPodsControls
    }

    func clearAirPodsIssue() {
        if alert == .airPodsControls { dismissAlert() }
    }

    // MARK: Alerts

    /// A new alert replaces whatever alert is up, as on iPhone. `duration` nil
    /// means another object decides when it ends.
    private func present(_ next: IslandAlert, for duration: TimeInterval?, preview: Bool = false) {
        guard preview ? settings.liveActivitiesEnabled : next.isEnabled(in: settings) else { return }
        alertTask?.cancel()
        changeAlert(to: next)
        guard let duration else { return }
        alertTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            // Compared by key, not full equality: an alert refreshed in place
            // (AirPods battery arriving a moment after connect) is still the
            // same alert and must still time out.
            guard let self, !Task.isCancelled, self.alert?.key == next.key else { return }
            self.dismissAlert()
        }
    }

    private func dismissAlert() {
        alertTask?.cancel()
        alertTask = nil
        changeAlert(to: nil)
    }

    private func changeAlert(to next: IslandAlert?) {
        if next == .trackChange {
            trackReturnTask?.cancel()
            returningTrackPill = false
        } else if alert == .trackChange && settings.alertStyle == .pill {
            returningTrackPill = true
            trackReturnTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: IslandPillStrip.returnDelay) } catch { return }
                self?.returningTrackPill = false
            }
        }
        alert = next
    }
}
