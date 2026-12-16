import Combine
import CoreAudio
import Foundation

/// Core Audio doesn't publish a "stuck call" flag. Only offer help after a
/// sustained call-like route with an idle mic, never based on Ledge's input tap.
struct AirPodsRoute: Equatable {
    let output: AudioDeviceID
    let sampleRate: Double
    let latencyFrames: UInt32
    var micBusy: Bool
    var outputRunning = true

    var resemblesCall: Bool {
        guard sampleRate.isFinite, sampleRate > 0 else { return false }
        if sampleRate <= 24_000 { return true }
        // Some AirPods keep stereo at 48 kHz in duplex mode. Ordinary A2DP
        // on the same hardware reports about 160 ms of output latency.
        let delay = Double(latencyFrames) / sampleRate
        return delay > 0 && delay <= 0.040
    }
}

struct AirPodsWarning {
    private var device: AudioDeviceID?
    private var since: TimeInterval?
    private var lastShown: TimeInterval?
    private var shown = false

    var hasActiveWarning: Bool { shown && device != nil }

    mutating func shouldPresent(_ route: AirPodsRoute?, at now: TimeInterval, canDisplay: Bool = true) -> Bool {
        guard let route, route.outputRunning, route.resemblesCall, !route.micBusy else {
            device = nil
            since = nil
            shown = false
            return false
        }
        if device != route.output {
            device = route.output
            since = now
            shown = false
        }
        return canDisplay && !shown && now - (since ?? now) >= 12 && now - (lastShown ?? -.infinity) >= 300
    }

    mutating func acknowledge(at now: TimeInterval) {
        lastShown = now
        shown = true
    }
}

@MainActor
final class AirPodsMonitor {
    static let shared = AirPodsMonitor()
    private var subscriptions: Set<AnyCancellable> = []
    private var polling: Task<Void, Never>?
    private var warning = AirPodsWarning()
    private let settings = SettingsStore.shared

    private var canDisplay: () -> Bool = { false }

    func start(canDisplay: @escaping () -> Bool) {
        guard subscriptions.isEmpty else { return }
        self.canDisplay = canDisplay
        MusicManager.shared.$playback.map { $0?.isPlaying == true }.removeDuplicates()
            .map { _ in () }.merge(with: settings.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.update() }
            .store(in: &subscriptions)
        update()
    }

    private func update() {
        guard settings.liveActivitiesEnabled, settings.airPodsControlAlerts,
              MusicManager.shared.playback?.isPlaying == true else {
            polling?.cancel()
            polling = nil
            evaluate(nil)
            return
        }
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                let route = await AirPodsHardware.snapshot()
                guard let self, !Task.isCancelled else { return }
                self.evaluate(route)
                do { try await Task.sleep(for: .seconds(3), tolerance: .milliseconds(400)) }
                catch { return }
            }
        }
    }

    private func evaluate(_ route: AirPodsRoute?) {
        let island = IslandCoordinator.shared
        let now = ProcessInfo.processInfo.systemUptime
        let candidate = BannerRequestWatcher.shared.request == nil ? route : nil
        let shouldShow = warning.shouldPresent(candidate, at: now, canDisplay: canDisplay())
        if !warning.hasActiveWarning { island.clearAirPodsIssue() }
        if shouldShow, island.showAirPodsIssue() {
            warning.acknowledge(at: now)
        }
    }

    func dismiss() {
        warning.acknowledge(at: ProcessInfo.processInfo.systemUptime)
        IslandCoordinator.shared.clearAirPodsIssue()
    }
}

/// Read-only. No device starts, route changes, audio samples or unified logs.
enum AirPodsHardware {
    static func snapshot() async -> AirPodsRoute? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard let device: UInt32 = read(system, kAudioHardwarePropertyDefaultOutputDevice),
              let transport: UInt32 = read(device, kAudioDevicePropertyTransportType),
              [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(transport),
              isAirPods(name: string(device, kAudioObjectPropertyName),
                        model: string(device, kAudioDevicePropertyModelUID)),
              let rate: Double = read(device, kAudioDevicePropertyNominalSampleRate),
              let latency: UInt32 = read(device, kAudioDevicePropertyLatency, scope: kAudioObjectPropertyScopeOutput),
              let running: UInt32 = read(device, kAudioDevicePropertyDeviceIsRunningSomewhere)
        else { return nil }
        var route = AirPodsRoute(output: device, sampleRate: rate, latencyFrames: latency,
                                 micBusy: false, outputRunning: running != 0)
        // A device can be running for playback alone. Check input activity
        // across processes, including non-default mics, and ignore our own tap.
        guard let processes = processes() else { return nil }
        for process in processes {
            guard let active: UInt32 = read(process, kAudioProcessPropertyIsRunningInput) else { return nil }
            guard active != 0 else { continue }
            guard let pid: Int32 = read(process, kAudioProcessPropertyPID) else { return nil }
            if pid != getpid() {
                route.micBusy = true
                return route
            }
        }
        return route
    }

    static func isAirPods(name: String?, model: String?) -> Bool {
        // The model UID on the tested AirPods Pro stays the same after a rename.
        name?.localizedCaseInsensitiveContains("AirPods") == true || model?.lowercased() == "2024 4c"
    }

    private static func read<T>(_ id: AudioObjectID, _ key: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: 0)
        return withUnsafeTemporaryAllocation(of: T.self, capacity: 1) { buffer in
            var size = UInt32(MemoryLayout<T>.size)
            guard let pointer = buffer.baseAddress,
                  AudioObjectGetPropertyData(id, &address, 0, nil, &size, pointer) == noErr,
                  size == MemoryLayout<T>.size else { return nil }
            return pointer.move()
        }
    }

    private static func string(_ id: AudioObjectID, _ key: AudioObjectPropertySelector) -> String? {
        let value: Unmanaged<CFString>? = read(id, key)
        return value?.takeRetainedValue() as String?
    }

    private static func processes() -> [AudioObjectID]? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              Int(size).isMultiple(of: MemoryLayout<AudioObjectID>.size) else { return nil }
        if size == 0 { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return nil }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
}
