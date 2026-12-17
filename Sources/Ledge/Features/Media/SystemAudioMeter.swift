import Accelerate
import CoreAudio
import AudioToolbox
import Foundation
import SwiftUI

/// Analyser constants. These live outside the main-actor class so the Core
/// Audio IOProc can read them without an isolation hop.
private enum Spectrum {
    static let bandCount = 12
    static let fftLog2 = 10
    static let fftSize = 1 << fftLog2

    /// Band edges in Hz, log-spaced across the range that carries musical
    /// content. Even spacing would give eleven bass bars and one treble bar.
    static let bandEdges: [Float] = {
        let low: Float = 40, high: Float = 16_000
        let ratio = powf(high / low, 1 / Float(bandCount))
        return (0...bandCount).map { low * powf(ratio, Float($0)) }
    }()

    /// Music loses roughly 4.5 dB per octave as frequency rises, so a flat
    /// mapping leaves the treble bars permanently flat. This tilt is the same
    /// compensation a pink-noise-referenced analyser applies.
    static let bandTiltDB: [Float] = (0..<bandCount).map { index in
        let center = sqrt(bandEdges[index] * bandEdges[index + 1])
        return 2.25 * log2f(center / 120)
    }

    /// Hann window, applied before the transform so band energy does not smear.
    static let hann = vDSP.window(
        ofType: Float.self, usingSequence: .hanningDenormalized, count: fftSize, isHalfWindow: false
    )

    /// Apple's own level meters (the `MeterTable` in their audio samples) do
    /// not plot decibels directly. They convert to linear amplitude, normalise
    /// against a floor, then take a root of the result. `curveRoot` is that
    /// root — it lifts quiet material clear of the baseline without pinning
    /// loud material at the top.
    static let curveRoot: Float = 1.25

    /// Each band is measured against its own recent peak rather than a fixed
    /// window, which is what lets a quiet track use the same full height as a
    /// loud one. The peak is the ceiling; the floor sits this far below it.
    ///
    /// The width is the whole game. A wide window is technically honest and
    /// visually dead: real music varies only a few decibels frame to frame, so
    /// a 40 dB window turns a hard beat into a tenth of the bar. At 20 dB a
    /// kick drum swings its band the full height.
    static let spanDB: Float = 20
    static let headroomDB: Float = 5

    /// Bounds on the ceiling, so it cannot climb into a loud master's headroom
    /// or sink far enough that room tone gets amplified into a light show.
    static let ceilingRangeDB: ClosedRange<Float> = -58 ... -6
    static let ceilingResting: Float = -30

    /// Chases a rising level at once so a swell is accommodated immediately,
    /// and forgets it slowly so one transient does not flatten the next thirty
    /// seconds of display.
    static let ceilingAttack: Float = 0.30
    static let ceilingRelease: Float = 0.008

    /// Anything below this is silence, not quiet music, and must read as
    /// silence however far the window has drifted.
    static let gateDB: Float = -72

    static let attack: Float = 0.43
    static let release: [Float] = (0..<bandCount).map { index in
        let position = Float(index) / Float(max(1, bandCount - 1))
        return 0.14 + 0.16 * position
    }
}

/// Captures outgoing system audio only while a waveform is on-screen.
/// Samples are reduced to levels in memory and are never stored or transmitted.
@MainActor
final class SystemAudioMeter: ObservableObject {
    static let shared = SystemAudioMeter()

    @Published private(set) var levels = [Float](repeating: 0.08, count: Spectrum.bandCount)
    @Published private(set) var isCapturing = false
    /// True once Core Audio has actually delivered a buffer. Distinguishes
    /// "capture works and the audio is silent" from "capture never started" —
    /// without it, a buffering track looks identical to a broken tap.
    @Published private(set) var isReceivingAudio = false
    @Published private(set) var status = "Real waveform is idle."

    // A running tap can deliver silence even without permission. Only a
    // non-silent sample confirms that the waveform can follow playback.
    nonisolated(unsafe) private var confirmedSignal = false
    var hasConfirmedSignal: Bool {
        audioStateLock.lock()
        defer { audioStateLock.unlock() }
        return confirmedSignal
    }

    private var users = 0
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let audioQueue = DispatchQueue(label: "com.santiago.ledge.audio-meter", qos: .userInteractive)
    nonisolated private let audioStateLock = NSLock()

    // MARK: Analysis state
    //
    // Every field below is touched only from the Core Audio IOProc, which runs
    // serially on `audioQueue`, so it needs no lock.

    nonisolated(unsafe) private var lastPublish = DispatchTime(uptimeNanoseconds: 0)
    nonisolated(unsafe) private var hasDeliveredAudio = false
    /// When Core Audio last handed us a buffer. A tap can be started
    /// successfully and still deliver nothing — Spotify Connect playing to a
    /// phone leaves this Mac silent while the player still reports playing.
    nonisolated(unsafe) private var lastBuffer = DispatchTime(uptimeNanoseconds: 0)
    /// When a buffer last carried any signal at all. A tap can also keep
    /// delivering buffers of pure digital silence after the audio has moved
    /// elsewhere — built against the speakers, it stays attached to them when
    /// output switches to AirPods — so arriving buffers alone do not prove the
    /// tap is hearing anything.
    nonisolated(unsafe) private var lastSignal = DispatchTime(uptimeNanoseconds: 0)
    nonisolated(unsafe) private var captureGeneration = 0
    /// Rolling window of mono samples awaiting the next transform.
    nonisolated(unsafe) private var window = [Float](repeating: 0, count: Spectrum.fftSize)
    nonisolated(unsafe) private var windowFill = 0
    nonisolated(unsafe) private var smoothed = [Float](repeating: 0, count: Spectrum.bandCount)
    /// Each band's recent peak, in dB. A fixed window has to be wide enough
    /// for the loudest master and the quietest, which leaves every ordinary
    /// track using a fraction of the bar's travel. This follows the music
    /// instead, so whatever is playing uses the full height.
    nonisolated(unsafe) private var ceilingTracker = [Float](
        repeating: Spectrum.ceilingResting, count: Spectrum.bandCount
    )
    nonisolated(unsafe) private var sampleRate: Double = 48_000
    nonisolated(unsafe) private let fft = vDSP.FFT(
        log2n: vDSP_Length(Spectrum.fftLog2),
        radix: .radix2,
        ofType: DSPSplitComplex.self
    )

    private var outputDeviceListener: AudioObjectPropertyListenerBlock?
    private var outputChangeTask: Task<Void, Never>?

    private init() {}

    /// A process tap is bound to the output route it was built against. When
    /// the default output changes — AirPods connecting, headphones unplugged —
    /// it goes on delivering silence rather than following the audio, so the
    /// graph is rebuilt for the new device.
    private func observeOutputDeviceChanges() {
        guard outputDeviceListener == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.outputDeviceDidChange() }
        }
        guard AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener
        ) == noErr else { return }
        outputDeviceListener = listener
    }

    private func outputDeviceDidChange() {
        // A Bluetooth handoff reports several changes in quick succession;
        // rebuild once it has settled.
        outputChangeTask?.cancel()
        outputChangeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, !Task.isCancelled, self.isCapturing, self.users > 0 else { return }
            self.rebuildAttempts = 0
            self.nextRebuildAfter = .distantPast
            self.stop()
            self.start()
        }
    }

    func acquire() {
        users += 1
        teardownTask?.cancel()
        teardownTask = nil
        // Already running and simply not torn down yet — nothing to rebuild.
        guard users == 1, !isCapturing else { return }
        start()
    }

    /// Tearing down a Core Audio process tap and aggregate device is expensive,
    /// and `isPlaying` can flap (a stuttering or auto-queued player toggles it
    /// repeatedly). Without this grace period each flap rebuilds the whole audio
    /// graph on the main thread.
    private var teardownTask: Task<Void, Never>?

    /// Polls for a tap that started but is not delivering, and rebuilds it.
    private var watchdogTask: Task<Void, Never>?
    private var rebuildAttempts = 0
    private var nextRebuildAfter = Date.distantPast

    func release(immediately: Bool = false) {
        users = max(0, users - 1)
        guard users == 0 else { return }
        if immediately { stop(); return }
        teardownTask?.cancel()
        teardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, self.users == 0 else { return }
            self.stop()
        }
    }

    /// A tap that is running but silent and a tap that is broken look
    /// identical from the outside: no buffers either way. Core Audio does not
    /// report the difference, so the only way to tell is to rebuild and see.
    /// Backing off means a genuinely silent Mac costs one rebuild every half
    /// minute rather than a continuous thrash of the audio graph.
    private static let stallThreshold: TimeInterval = 2

    private func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.checkForStalledTap()
            }
        }
    }

    /// Longer than the stall threshold: a quiet intro or a gap between songs
    /// is real silence, and the rebuild it triggers is harmless but not free.
    private static let silenceThreshold: TimeInterval = 3

    private func checkForStalledTap() {
        guard isCapturing, users > 0 else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        audioStateLock.lock()
        let lastBuffer = self.lastBuffer
        let lastSignal = self.lastSignal
        audioStateLock.unlock()
        let idle = Double(now &- lastBuffer.uptimeNanoseconds) / 1_000_000_000
        guard idle > Self.stallThreshold else {
            let silent = Double(now &- lastSignal.uptimeNanoseconds) / 1_000_000_000
            if silent > Self.silenceThreshold {
                // Buffers are arriving but every one is empty while a track
                // plays: most likely a tap left behind on the previous output.
                rebuildWithBackoff()
            } else {
                rebuildAttempts = 0
                nextRebuildAfter = .distantPast
            }
            return
        }

        if isReceivingAudio {
            // Bars must go flat now. Continuing to show the last levels, or a
            // synthetic animation, would claim we can hear something we cannot.
            isReceivingAudio = false
            audioStateLock.lock()
            hasDeliveredAudio = false
            audioStateLock.unlock()
        }
        status = "No audio is playing through this Mac. If the track is on another device, there is nothing to capture."
        rebuildWithBackoff()
    }

    private func rebuildWithBackoff() {
        guard Date() >= nextRebuildAfter else { return }
        rebuildAttempts += 1
        // 4s, 8s, 16s, then every 30s.
        let delay = min(30, 2 * pow(2, Double(min(rebuildAttempts, 4))))
        nextRebuildAfter = Date().addingTimeInterval(delay)
        stop()
        start()
    }

    // MARK: Source

    /// UserDefaults key for which app the waveform follows. Empty means any
    /// audio this Mac plays; otherwise a bundle identifier such as
    /// "com.spotify.client".
    static let waveformSourceKey = "media.waveformSource"

    static var waveformSource: String {
        UserDefaults.standard.string(forKey: waveformSourceKey) ?? ""
    }

    private var sourceRetryTask: Task<Void, Never>?

    private func scheduleSourceRetry() {
        sourceRetryTask?.cancel()
        sourceRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled, self.users > 0, !self.isCapturing else { return }
            self.start()
        }
    }

    /// Rebuilds the tap for a newly chosen source, if one is in use.
    func sourceDidChange() {
        guard users > 0 else { return }
        rebuildAttempts = 0
        nextRebuildAfter = .distantPast
        stop()
        start()
    }

    /// Core Audio process objects belonging to an app. Helper processes count
    /// too ("com.google.Chrome.helper"), since browsers play audio from them.
    @available(macOS 14.2, *)
    private static func processObjects(matching bundleID: String) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { id in
            guard let processBundle = stringProperty(id, selector: kAudioProcessPropertyBundleID) else { return false }
            return processBundle == bundleID || processBundle.hasPrefix(bundleID + ".")
        }
    }

    private func audioDidArrive() {
        isReceivingAudio = true
        rebuildAttempts = 0
        nextRebuildAfter = .distantPast
        status = "Waveform follows outgoing system audio."
    }

    private func isCurrentCapture(_ generation: Int) -> Bool {
        audioStateLock.lock()
        defer { audioStateLock.unlock() }
        return isCapturing && captureGeneration == generation
    }

    private func start() {
        guard #available(macOS 14.2, *) else {
            status = "Real system-audio waveforms require macOS 14.2 or later."
            return
        }
        guard !isCapturing else { return }
        sourceRetryTask?.cancel()
        sourceRetryTask = nil
        let source = Self.waveformSource
        let description: CATapDescription
        if source.isEmpty {
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        } else {
            let processes = Self.processObjects(matching: source)
            guard !processes.isEmpty else {
                // The app isn't running or hasn't opened audio yet. Look again
                // shortly rather than falling back to everything.
                status = "The chosen app isn't playing audio."
                scheduleSourceRetry()
                return
            }
            description = CATapDescription(stereoMixdownOfProcesses: processes)
        }
        description.name = "Ledge Real Waveform"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTap = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTap)
        guard tapStatus == noErr else {
            status = "System audio access is unavailable (Core Audio \(tapStatus))."
            return
        }
        tapID = newTap

        guard let tapUID = Self.stringProperty(tapID, selector: kAudioTapPropertyUID) else {
            status = "Core Audio created a tap without a readable identity."
            stop()
            return
        }

        let aggregateUID = "com.santiago.ledge.waveform.\(UUID().uuidString)"
        let descriptionDictionary: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Ledge Waveform",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUID,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        var newAggregate = AudioObjectID(kAudioObjectUnknown)
        let aggregateStatus = AudioHardwareCreateAggregateDevice(descriptionDictionary as CFDictionary, &newAggregate)
        guard aggregateStatus == noErr else {
            status = "The waveform audio device could not be created (Core Audio \(aggregateStatus))."
            stop()
            return
        }
        aggregateID = newAggregate
        sampleRate = Self.nominalSampleRate(newAggregate) ?? 48_000
        window = [Float](repeating: 0, count: Spectrum.fftSize)
        windowFill = 0
        smoothed = [Float](repeating: 0, count: Spectrum.bandCount)
        resetAdaptiveWindow()
        audioStateLock.lock()
        captureGeneration += 1
        confirmedSignal = false
        hasDeliveredAudio = false
        audioStateLock.unlock()
        isReceivingAudio = false

        var newIOProc: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&newIOProc, aggregateID, audioQueue) { [weak self] _, inputData, _, _, _ in
            self?.consume(inputData)
        }
        guard ioStatus == noErr, let newIOProc else {
            status = "The waveform audio callback could not start (Core Audio \(ioStatus))."
            stop()
            return
        }
        ioProcID = newIOProc
        let startStatus = AudioDeviceStart(aggregateID, newIOProc)
        guard startStatus == noErr else {
            status = "The waveform stream did not start (Core Audio \(startStatus))."
            stop()
            return
        }
        isCapturing = true
        audioStateLock.lock()
        lastBuffer = DispatchTime.now()
        lastSignal = lastBuffer
        audioStateLock.unlock()
        observeOutputDeviceChanges()
        status = "Waveform follows outgoing system audio."
        startWatchdog()
    }

    private nonisolated func consume(_ inputData: UnsafePointer<AudioBufferList>) {
        let hasSignal = appendSamples(inputData)
        let now = DispatchTime.now()
        audioStateLock.lock()
        lastBuffer = now
        if hasSignal {
            lastSignal = now
            confirmedSignal = true
        }
        let firstBuffer = !hasDeliveredAudio
        hasDeliveredAudio = true
        let generation = captureGeneration
        audioStateLock.unlock()
        if firstBuffer {
            Task { @MainActor [weak self] in
                guard let self, self.isCurrentCapture(generation) else { return }
                self.audioDidArrive()
            }
        }

        guard now.uptimeNanoseconds - lastPublish.uptimeNanoseconds >= 16_000_000 else { return }
        guard windowFill >= Spectrum.fftSize, let fft else { return }
        lastPublish = now

        let reduced = analyzeWindow(using: fft)
        Task { @MainActor [weak self] in
            guard let self, self.isCurrentCapture(generation) else { return }
            self.levels = reduced
            self.recordIfAsked(reduced)
        }
    }

    /// One bar's level from the analyser's bands. A 3- or 4-bar widget must
    /// still span the whole spectrum, so each bar covers a slice of the bands
    /// and leans on the loudest one rather than the average.
    nonisolated static func barLevel(bands: [Float], index: Int, barCount: Int) -> Float {
        guard !bands.isEmpty, barCount > 0 else { return 0.04 }
        let lower = index * bands.count / barCount
        let upper = max(lower + 1, (index + 1) * bands.count / barCount)
        let slice = bands[lower..<min(upper, bands.count)]
        guard !slice.isEmpty else { return 0.04 }
        let peak = slice.max() ?? 0
        let mean = slice.reduce(0, +) / Float(slice.count)
        return mean * 0.3 + peak * 0.7
    }

    // MARK: Recording for the website

    /// `defaults write com.santiago.ledge debug.recordLevels <path.json>` saves
    /// about 8 s of the six closed-notch bars, as the app draws them, at 30 fps.
    /// The website replays that recording over its closed-notch render.
    private var recording: [(time: TimeInterval, bars: [Float])] = []

    private func recordIfAsked(_ bands: [Float]) {
        guard let path = UserDefaults.standard.string(forKey: "debug.recordLevels") else { return }
        let bars = (0..<IslandWaveform.bars).map {
            Self.barLevel(bands: bands, index: $0, barCount: IslandWaveform.bars)
        }
        let now = Date().timeIntervalSinceReferenceDate
        // Skip silence before the music starts.
        if recording.isEmpty, (bars.max() ?? 0) < 0.3 { return }
        recording.append((now, bars))
        guard let start = recording.first?.time, now - start >= 8 else { return }
        var frames: [[Float]] = []
        var index = 0
        for frame in 0..<240 {
            let t = start + Double(frame) / 30
            while index + 1 < recording.count, recording[index + 1].time <= t { index += 1 }
            frames.append(recording[index].bars.map { ($0 * 100).rounded() / 100 })
        }
        recording = []
        UserDefaults.standard.removeObject(forKey: "debug.recordLevels")
        if let data = try? JSONSerialization.data(withJSONObject: frames) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    /// Mixes the incoming buffer down to mono and slides it into the window.
    private nonisolated func appendSamples(_ inputData: UnsafePointer<AudioBufferList>) -> Bool {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        guard let first = list.first, let data = first.mData else { return false }
        let channels = max(1, Int(first.mNumberChannels))
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
        guard frames > 0 else { return false }
        let samples = data.assumingMemoryBound(to: Float.self)

        var mono = [Float](repeating: 0, count: frames)
        if channels == 1 {
            mono.withUnsafeMutableBufferPointer { $0.baseAddress?.update(from: samples, count: frames) }
        } else {
            // Interleaved in one buffer: average the channels per frame.
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels { sum += samples[frame * channels + channel] }
                mono[frame] = sum / Float(channels)
            }
        }
        // Additional buffers hold the remaining channels when the tap is
        // non-interleaved; fold them in so a hard-panned mix still registers.
        if list.count > 1, channels == 1 {
            for extra in list.dropFirst() {
                guard let extraData = extra.mData,
                      Int(extra.mDataByteSize) / MemoryLayout<Float>.size >= frames else { continue }
                let extraSamples = extraData.assumingMemoryBound(to: Float.self)
                for frame in 0..<frames { mono[frame] = (mono[frame] + extraSamples[frame]) / 2 }
            }
        }

        let hasSignal = vDSP.maximumMagnitude(mono) > 1e-5

        if frames >= Spectrum.fftSize {
            window.replaceSubrange(0..<Spectrum.fftSize, with: mono[(frames - Spectrum.fftSize)...])
            windowFill = Spectrum.fftSize
        } else {
            window.removeFirst(frames)
            window.append(contentsOf: mono)
            windowFill = min(Spectrum.fftSize, windowFill + frames)
        }
        return hasSignal
    }

    private nonisolated func analyzeWindow(using fft: vDSP.FFT<DSPSplitComplex>) -> [Float] {
        let count = Spectrum.fftSize
        let half = count / 2

        var windowed = [Float](repeating: 0, count: count)
        vDSP.multiply(window, Spectrum.hann, result: &windowed)

        var realIn = [Float](repeating: 0, count: half)
        var imagIn = [Float](repeating: 0, count: half)
        var realOut = [Float](repeating: 0, count: half)
        var imagOut = [Float](repeating: 0, count: half)
        var magnitudes = [Float](repeating: 0, count: half)

        realIn.withUnsafeMutableBufferPointer { realInPtr in
        imagIn.withUnsafeMutableBufferPointer { imagInPtr in
        realOut.withUnsafeMutableBufferPointer { realOutPtr in
        imagOut.withUnsafeMutableBufferPointer { imagOutPtr in
            var input = DSPSplitComplex(realp: realInPtr.baseAddress!, imagp: imagInPtr.baseAddress!)
            var output = DSPSplitComplex(realp: realOutPtr.baseAddress!, imagp: imagOutPtr.baseAddress!)
            windowed.withUnsafeBytes { raw in
                vDSP_ctoz(raw.bindMemory(to: DSPComplex.self).baseAddress!, 2, &input, 1, vDSP_Length(half))
            }
            fft.forward(input: input, output: &output)
            vDSP.absolute(output, result: &magnitudes)
        }}}}

        // Normalize so a full-scale sine lands at roughly 0 dBFS.
        vDSP.divide(magnitudes, Float(half), result: &magnitudes)

        let binWidth = Float(sampleRate) / Float(count)
        var result = [Float](repeating: 0, count: Spectrum.bandCount)
        for band in 0..<Spectrum.bandCount {
            let lowBin = max(1, Int(Spectrum.bandEdges[band] / binWidth))
            guard lowBin < half else {
                smoothed[band] += (0 - smoothed[band]) * Spectrum.release[band]
                result[band] = max(0.04, smoothed[band])
                continue
            }
            let highBin = min(half - 1, max(lowBin, Int(Spectrum.bandEdges[band + 1] / binWidth)))
            // Power average across the band, so a wide treble band is not
            // penalised for spreading the same energy over more bins.
            var power: Float = 0
            for bin in lowBin...highBin { power += magnitudes[bin] * magnitudes[bin] }
            let rms = sqrt(power / Float(highBin - lowBin + 1))

            let db = 20 * log10(max(rms, 1e-7)) + Spectrum.bandTiltDB[band]
            let target = normalize(db, band: band)

            let coefficient = target > smoothed[band] ? Spectrum.attack : Spectrum.release[band]
            smoothed[band] += (target - smoothed[band]) * coefficient
            result[band] = min(1, max(0.04, smoothed[band]))
        }
        return result
    }

    /// Moves this band's ceiling toward the level it is actually seeing, then
    /// places `db` in the window hanging below it. Two things make the bars
    /// travel: the window tracks the music rather than spanning every possible
    /// master, and the result is curved the way Apple's meters curve theirs.
    private nonisolated func normalize(_ db: Float, band: Int) -> Float {
        guard db > Spectrum.gateDB else {
            // Silence. Let the ceiling drift back to its resting place so the
            // next track is not measured against the last one's peaks.
            ceilingTracker[band] += (Spectrum.ceilingResting - ceilingTracker[band]) * Spectrum.ceilingRelease
            return 0
        }

        // Keep headroom above the recent signal. Converging the ceiling to the
        // signal itself makes every steady sound settle at 100% height.
        let desiredCeiling = db + Spectrum.headroomDB
        let rate = desiredCeiling > ceilingTracker[band] ? Spectrum.ceilingAttack : Spectrum.ceilingRelease
        ceilingTracker[band] += (desiredCeiling - ceilingTracker[band]) * rate

        let ceiling = min(
            max(ceilingTracker[band], Spectrum.ceilingRangeDB.lowerBound),
            Spectrum.ceilingRangeDB.upperBound
        )
        let position = min(1, max(0, (db - (ceiling - Spectrum.spanDB)) / Spectrum.spanDB))
        return powf(position, 1 / Spectrum.curveRoot)
    }

    private func resetAdaptiveWindow() {
        ceilingTracker = [Float](repeating: Spectrum.ceilingResting, count: Spectrum.bandCount)
    }

    /// The aggregate device decides the rate the IOProc delivers; the band
    /// edges are meaningless without it.
    private nonisolated static func nominalSampleRate(_ device: AudioObjectID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Double = 0
        var size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr, value > 0 else { return nil }
        return value
    }

    private func stop() {
        if let ioProcID, aggregateID != kAudioObjectUnknown {
            _ = AudioDeviceStop(aggregateID, ioProcID)
            _ = AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown, #available(macOS 14.2, *) {
            _ = AudioHardwareDestroyProcessTap(tapID)
        }
        tapID = AudioObjectID(kAudioObjectUnknown)
        // Stop the callback before mutating its analysis buffers. The queue
        // barrier also waits out a callback already in flight.
        audioQueue.sync {
            windowFill = 0
            smoothed = [Float](repeating: 0, count: Spectrum.bandCount)
            resetAdaptiveWindow()
        }
        audioStateLock.lock()
        captureGeneration += 1
        confirmedSignal = false
        hasDeliveredAudio = false
        audioStateLock.unlock()
        teardownTask?.cancel()
        teardownTask = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        isCapturing = false
        isReceivingAudio = false
        levels = [Float](repeating: 0.08, count: Spectrum.bandCount)
        if users == 0 { status = "Real waveform is idle." }
    }

    private nonisolated static func stringProperty(_ object: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        // Core Audio hands back a +1 CFString here; the caller owns it.
        return value?.takeRetainedValue() as String?
    }
}

struct RealAudioWaveform: View {
    var isPlaying: Bool
    /// Player reports playback but the position is not advancing. Only the
    /// synthetic fallback consults this — the captured audio is its own, better
    /// evidence, so a false positive must never freeze a real waveform.
    var isStalled: Bool = false
    var tint: Color = .white
    var barCount = 8
    var maxBarHeight: CGFloat = 15
    var barWidth: CGFloat = 2.4
    var spacing: CGFloat = 2.2
    @ObservedObject private var meter = SystemAudioMeter.shared
    @State private var ownsCapture = false
    @AppStorage("media.realAudioWaveform") private var realAudioEnabled = false

    var body: some View {
        // Only the synthetic style needs a clock. Real levels arrive as
        // published updates from the analyser, so running a second 60 Hz timer
        // alongside them would redraw the same bars twice.
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying || realAudioEnabled)) { timeline in
            WaveformBars(
                heights: (0..<barCount).map { height(for: $0, at: timeline.date) },
                maxHeight: maxBarHeight, barWidth: barWidth, spacing: spacing, tint: tint
            )
        }
        .onAppear { updateCapture() }
        .onDisappear { if ownsCapture { meter.release(); ownsCapture = false } }
        .onChange(of: isPlaying) { _, _ in updateCapture() }
        .onChange(of: realAudioEnabled) { _, _ in updateCapture() }
    }

    private func updateCapture() {
        if isPlaying, realAudioEnabled, !ownsCapture { meter.acquire(); ownsCapture = true }
        if (!isPlaying || !realAudioEnabled), ownsCapture { meter.release(); ownsCapture = false }
    }

    /// A 3- or 4-bar widget must still span the whole spectrum, so each bar
    /// covers a slice of the analyser's bands. It leans on the loudest band in
    /// its slice rather than the average: averaging three bands cancels their
    /// peaks against each other, which is what makes a four-bar meter sit
    /// almost still while the twelve-band one underneath it is moving.
    private func bandAverage(for index: Int) -> Float {
        SystemAudioMeter.barLevel(bands: meter.levels, index: index, barCount: barCount)
    }

    private func height(for index: Int, at date: Date) -> CGFloat {
        let idle = barWidth
        guard isPlaying else { return idle }

        if realAudioEnabled {
            // Once the tap is delivering buffers, trust it even when the level
            // is at the floor. Silence during playback is real information — a
            // stalled or buffering track must show flat bars, not a fake
            // animation.
            guard meter.isCapturing, meter.isReceivingAudio else {
                // No audio is reaching this Mac. Spotify Connect playing to a
                // phone still reports a playing track here, and there is
                // genuinely nothing to capture. Someone who asked for the real
                // waveform is owed flat bars, not an invented one.
                return idle
            }
            let level = CGFloat(bandAverage(for: index))
            return IslandWaveform.height(level: level,
                                         index: index, maximum: maxBarHeight)
        }

        // The animated style, chosen deliberately in settings — unless the
        // position says the track is stalled, in which case animating is a lie.
        guard !isStalled else { return idle }
        return IslandWaveform.animatedHeight(index: index, time: date.timeIntervalSinceReferenceDate,
                                             maximum: maxBarHeight)
    }
}
