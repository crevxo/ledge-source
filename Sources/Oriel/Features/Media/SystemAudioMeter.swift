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

    /// dBFS mapped onto the bar's 0...1 height. A decibel scale is what makes
    /// quiet passages readable and stops loud ones from pinning at full height.
    /// This 42 dB window is deliberately tight so the bars travel further at
    /// normal listening levels; widening it flattens the whole display, and
    /// narrowing it any more pins loud material at the ceiling.
    static let floorDB: Float = -60
    static let ceilingDB: Float = -18

    /// Meter ballistics: near-instant rise, quick fall (~0.13 s). Below roughly
    /// 0.10 s the bars start to strobe on percussive material.
    static let attack: Float = 0.85
    static let release: Float = 0.24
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

    private var users = 0
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let audioQueue = DispatchQueue(label: "com.santiago.lunette.audio-meter", qos: .userInteractive)

    // MARK: Analysis state
    //
    // Every field below is touched only from the Core Audio IOProc, which runs
    // serially on `audioQueue`, so it needs no lock.

    nonisolated(unsafe) private var lastPublish = DispatchTime(uptimeNanoseconds: 0)
    nonisolated(unsafe) private var hasDeliveredAudio = false
    /// Rolling window of mono samples awaiting the next transform.
    nonisolated(unsafe) private var window = [Float](repeating: 0, count: Spectrum.fftSize)
    nonisolated(unsafe) private var windowFill = 0
    nonisolated(unsafe) private var smoothed = [Float](repeating: 0, count: Spectrum.bandCount)
    nonisolated(unsafe) private var sampleRate: Double = 48_000
    nonisolated(unsafe) private let fft = vDSP.FFT(
        log2n: vDSP_Length(Spectrum.fftLog2),
        radix: .radix2,
        ofType: DSPSplitComplex.self
    )

    private init() {}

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

    func release() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        teardownTask?.cancel()
        teardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, self.users == 0 else { return }
            self.stop()
        }
    }

    private func start() {
        guard #available(macOS 14.2, *) else {
            status = "Real system-audio waveforms require macOS 14.2 or later."
            return
        }
        guard !isCapturing else { return }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "Lunette Real Waveform"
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

        let aggregateUID = "com.santiago.lunette.waveform.\(UUID().uuidString)"
        let descriptionDictionary: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Lunette Waveform",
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
        hasDeliveredAudio = false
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
        status = "Waveform follows outgoing system audio."
    }

    private nonisolated func consume(_ inputData: UnsafePointer<AudioBufferList>) {
        appendSamples(inputData)
        if !hasDeliveredAudio {
            hasDeliveredAudio = true
            Task { @MainActor [weak self] in self?.isReceivingAudio = true }
        }

        let now = DispatchTime.now()
        guard now.uptimeNanoseconds - lastPublish.uptimeNanoseconds >= 28_500_000 else { return }
        guard windowFill >= Spectrum.fftSize, let fft else { return }
        lastPublish = now

        let reduced = analyzeWindow(using: fft)
        Task { @MainActor [weak self] in self?.levels = reduced }
    }

    /// Mixes the incoming buffer down to mono and slides it into the window.
    private nonisolated func appendSamples(_ inputData: UnsafePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        guard let first = list.first, let data = first.mData else { return }
        let channels = max(1, Int(first.mNumberChannels))
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
        guard frames > 0 else { return }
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

        if frames >= Spectrum.fftSize {
            window.replaceSubrange(0..<Spectrum.fftSize, with: mono[(frames - Spectrum.fftSize)...])
            windowFill = Spectrum.fftSize
        } else {
            window.removeFirst(frames)
            window.append(contentsOf: mono)
            windowFill = min(Spectrum.fftSize, windowFill + frames)
        }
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
            let highBin = min(half - 1, max(lowBin, Int(Spectrum.bandEdges[band + 1] / binWidth)))
            // Power average across the band, so a wide treble band is not
            // penalised for spreading the same energy over more bins.
            var power: Float = 0
            for bin in lowBin...highBin { power += magnitudes[bin] * magnitudes[bin] }
            let rms = sqrt(power / Float(highBin - lowBin + 1))

            let db = 20 * log10(max(rms, 1e-7)) + Spectrum.bandTiltDB[band]
            // Height is linear in decibels — no extra curve. That is what keeps
            // a quiet passage off the floor and a loud one off the ceiling.
            let target = min(1, max(0, (db - Spectrum.floorDB) / (Spectrum.ceilingDB - Spectrum.floorDB)))

            let coefficient = target > smoothed[band] ? Spectrum.attack : Spectrum.release
            smoothed[band] += (target - smoothed[band]) * coefficient
            result[band] = min(1, max(0.04, smoothed[band]))
        }
        return result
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
        teardownTask?.cancel()
        teardownTask = nil
        isCapturing = false
        isReceivingAudio = false
        hasDeliveredAudio = false
        windowFill = 0
        smoothed = [Float](repeating: 0, count: Spectrum.bandCount)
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
        // Matches the meter's 35 Hz publish rate. Sampling slower than the
        // analyser publishes just discards motion that was already computed.
        TimelineView(.animation(minimumInterval: 1.0 / 35.0, paused: !isPlaying)) { timeline in
            HStack(alignment: .center, spacing: spacing) {
                ForEach(0..<barCount, id: \.self) { index in
                    Capsule(style: .continuous)
                        .fill(tint)
                        .frame(width: barWidth, height: height(for: index, at: timeline.date))
                }
            }
            .frame(height: maxBarHeight)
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
    /// averages its slice of the analyser's bands rather than sampling one.
    private func bandAverage(for index: Int) -> Float {
        let bands = meter.levels
        guard !bands.isEmpty, barCount > 0 else { return 0.04 }
        let lower = index * bands.count / barCount
        let upper = max(lower + 1, (index + 1) * bands.count / barCount)
        let slice = bands[lower..<min(upper, bands.count)]
        return slice.isEmpty ? 0.04 : slice.reduce(0, +) / Float(slice.count)
    }

    private func height(for index: Int, at date: Date) -> CGFloat {
        guard isPlaying else { return max(2.5, maxBarHeight * 0.16) }
        // Once the tap is delivering buffers, trust it even when the level is at
        // the floor. Silence during playback is real information — a stalled or
        // buffering track must show flat bars, not a fake animation.
        if realAudioEnabled, meter.isCapturing, meter.isReceivingAudio {
            return max(2.5, maxBarHeight * CGFloat(bandAverage(for: index)))
        }
        // Only when Core Audio permission or a device format prevents real
        // samples entirely: keep an honest playback animation rather than a
        // frozen glyph — unless the position says the track is stalled, in
        // which case animating would be a lie.
        guard !isStalled else { return max(2.5, maxBarHeight * 0.16) }
        let time = date.timeIntervalSinceReferenceDate
        let wave = (sin(time * (2.7 + Double(index) * 0.37) + Double(index) * 1.3) + 1) / 2
        return max(2.5, maxBarHeight * CGFloat(0.2 + wave * 0.8))
    }
}
