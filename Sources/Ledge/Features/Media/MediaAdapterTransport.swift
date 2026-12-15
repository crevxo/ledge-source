import Foundation
import ObjectiveC.runtime
import MediaRemoteAdapter

/// Owns the `perl run.pl <dylib> loop` process from the `MediaRemoteAdapter`
/// SPM package and streams decoded `TrackInfo` values.
///
/// Why not `MediaController` from the package directly? Its dylib lookup uses
/// `Bundle(for: MediaController.self).executablePath`, which is only non-nil when
/// Xcode wraps the product as a `.framework`. In a bare-SPM build (both
/// `.build/debug` and a `dist/Ledge.app` with the dylib in
/// `Contents/Frameworks`) that call returns nil and `MediaController` hits an
/// `assertionFailure` (crashing debug builds). We therefore resolve the loaded
/// dylib path robustly via `class_getImageName` and drive the exact same perl
/// script + stdin command protocol ourselves, while reusing the package's
/// `TrackInfo` Codable model for parsing.
final class MediaAdapterTransport {

    /// Called on the main queue with each decoded update; nil = no active player.
    /// `isDiff` mirrors the adapter's `diff` flag: true means the payload
    /// carries only the fields that changed, not a complete snapshot.
    var onTrackInfo: ((TrackInfo?, _ isDiff: Bool) -> Void)?
    /// Called on the main queue when the loop process exits (crash or system kill).
    var onTerminated: (() -> Void)?

    private var process: Process?
    private var stdinPipe: Pipe?
    private let commandQueue = DispatchQueue(label: "ledge.media.adapter.commands")
    /// Artwork payloads can be large. Decode them away from the main thread so
    /// a track change never competes with notch animation or pointer handling.
    private let decodeQueue = DispatchQueue(
        label: "ledge.media.adapter.decode",
        qos: .userInitiated
    )
    private let decoder = JSONDecoder()
    private var intentionalStop = false

    private static let ignoreSigpipe: Void = { signal(SIGPIPE, SIG_IGN) }()
    private static let nilPayload = Data("NIL".utf8)

    init() {
        _ = MediaAdapterTransport.ignoreSigpipe
    }

    // MARK: - Path resolution

    /// Absolute path of libMediaRemoteAdapter.dylib as actually loaded by dyld.
    /// Works in every layout: `.build/<config>/`, `Contents/Frameworks/`, or an
    /// Xcode-style framework wrapper.
    static let dylibPath: String? = {
        guard let cPath = class_getImageName(MediaController.self) else { return nil }
        let path = String(cString: cPath)
        // If the product were ever statically linked this would be the app binary;
        // perl can dlopen that too (the adapter symbols would live inside it).
        return path
    }()

    /// Absolute path of the package's `run.pl`, searched across known layouts.
    static let runScriptPath: String? = {
        let fm = FileManager.default
        let bundleName = "MediaRemoteAdapter_MediaRemoteAdapter.bundle"
        var directories: [URL] = []
        if let res = Bundle.main.resourceURL {
            directories.append(res) // Ledge.app/Contents/Resources
        }
        if let dylib = dylibPath {
            let dylibDir = URL(fileURLWithPath: dylib).deletingLastPathComponent()
            directories.append(dylibDir) // .build/<config>/ (dev runs)
            directories.append(
                dylibDir.deletingLastPathComponent().appendingPathComponent("Resources")
            ) // Contents/Frameworks -> Contents/Resources
        }
        let relativeCandidates = [
            "\(bundleName)/run.pl",
            "\(bundleName)/Contents/Resources/run.pl",
            "run.pl",
        ]
        for dir in directories {
            for rel in relativeCandidates {
                let candidate = dir.appendingPathComponent(rel).path
                if fm.fileExists(atPath: candidate) { return candidate }
            }
        }
        return nil
    }()

    /// True when both the dylib and the perl script could be located.
    static var isAvailable: Bool { dylibPath != nil && runScriptPath != nil }

    var isRunning: Bool { process?.isRunning ?? false }

    // MARK: - Streaming

    func start() {
        guard process == nil else { return }
        guard let script = MediaAdapterTransport.runScriptPath,
              let dylib = MediaAdapterTransport.dylibPath else {
            NSLog("Ledge/Media: MediaRemote adapter resources not found (script or dylib missing)")
            return
        }

        intentionalStop = false

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        proc.arguments = [script, dylib, "loop"]

        let input = Pipe()
        let output = Pipe()
        proc.standardInput = input
        proc.standardOutput = output
        proc.standardError = FileHandle.nullDevice

        // The buffer is closure-local: handler invocations are serialized on the
        // FileHandle's internal queue and each launch gets a fresh buffer, so
        // start()/stop() on the main thread never race it.
        var lineBuffer = Data()
        output.fileHandleForReading.readabilityHandler = { [weak self, weak proc] handle in
            guard let proc else { return }
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            lineBuffer.append(data)
            let newline = UInt8(ascii: "\n")
            while let idx = lineBuffer.firstIndex(of: newline) {
                let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<idx)
                lineBuffer.removeSubrange(lineBuffer.startIndex...idx)
                self?.decode(lineData, from: proc)
            }
        }

        proc.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self, self.process === finished else { return }
                self.process = nil
                self.stdinPipe = nil
                if !self.intentionalStop {
                    self.onTerminated?()
                }
            }
        }

        do {
            try proc.run()
            process = proc
            stdinPipe = input
        } catch {
            NSLog("Ledge/Media: failed to launch adapter loop: \(error)")
            process = nil
            stdinPipe = nil
        }
    }

    func stop() {
        intentionalStop = true
        (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process?.terminate()
        process = nil
        stdinPipe = nil
    }

    private func decode(_ lineData: Data, from process: Process) {
        decodeQueue.async { [weak self, weak process] in
            guard let self, !lineData.isEmpty else { return }
            let decoded: (TrackInfo?, Bool)?
            if lineData == Self.nilPayload {
                decoded = (nil, false)
            } else if let envelope = try? self.decoder.decode(AdapterEnvelope.self, from: lineData) {
                // Decode the payload and diff marker once, including any image,
                // before handing the lightweight state mutation to the UI.
                decoded = (TrackInfo(payload: envelope.payload), envelope.diff ?? false)
            } else {
                decoded = nil // Ignore non-JSON diagnostics on stdout.
            }
            guard let decoded else { return }
            DispatchQueue.main.async { [weak self, weak process] in
                guard let self, let process, self.process === process else { return }
                self.onTrackInfo?(decoded.0, decoded.1)
            }
        }
    }

    // MARK: - Commands

    /// Sends an inline command over the loop process' stdin; falls back to a
    /// one-shot perl invocation when the loop is not running.
    /// Known commands: play, pause, toggle_play_pause, next_track, previous_track,
    /// stop, "set_time <seconds>", "set_shuffle_mode <0|1|2>", "set_repeat_mode <0|1|2>".
    func send(_ command: String) {
        guard let data = (command + "\n").data(using: .utf8) else { return }
        let proc = process
        let pipe = stdinPipe
        commandQueue.async { [weak self] in
            if let proc, proc.isRunning, let pipe {
                do {
                    try pipe.fileHandleForWriting.write(contentsOf: data)
                    return
                } catch {
                    // Pipe closed under us — fall through to one-shot.
                }
            }
            self?.sendOneShot(command)
        }
    }

    private func sendOneShot(_ command: String) {
        guard let script = MediaAdapterTransport.runScriptPath,
              let dylib = MediaAdapterTransport.dylibPath else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        proc.arguments = [script, dylib] + command.split(separator: " ").map(String.init)
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            NSLog("Ledge/Media: one-shot adapter command failed: \(error)")
        }
    }
}

/// Just the envelope flag the adapter emits alongside `payload`.
private struct AdapterEnvelope: Decodable {
    let diff: Bool?
    let payload: TrackInfo.Payload
}

// MARK: - TrackInfo mapping

extension MediaPlaybackState {
    /// MediaRemote emits a transitional snapshot on every play/pause change
    /// that says `isPlaying = false` while still reporting a non-zero playback
    /// rate. A genuinely paused player always reports rate 0, so the rate is
    /// the trustworthy field: without this, unpausing can leave the card stuck
    /// on "paused" (freezing the position and the synced lyrics with it) until
    /// the next unrelated update arrives.
    static func resolvedIsPlaying(flag: Bool?, rate: Double?) -> Bool {
        let playing = flag ?? false
        if !playing, let rate, rate > 0 { return true }
        return playing
    }

    /// Applies a partial (`diff`) payload on top of the current state, keeping
    /// whatever the payload omitted. Treating a diff as a complete snapshot is
    /// what makes a track at 3:21 report 0:00, or pairs one song's title with
    /// another's duration.
    func merging(payload: TrackInfo.Payload) -> MediaPlaybackState {
        var merged = self
        let newTitle = payload.title ?? title
        let newArtist = payload.artist ?? artist
        let newAlbum = payload.album ?? album
        // When a diff moves to a different song, per-track values must not be
        // inherited from the previous one.
        let switchedTrack = newTitle != title || newArtist != artist || newAlbum != album

        merged.title = newTitle
        merged.artist = newArtist
        merged.album = newAlbum
        if let artwork = payload.artwork {
            merged.artworkImage = artwork
        } else if switchedTrack {
            merged.artworkImage = nil
        }
        if let bundle = payload.bundleIdentifier { merged.bundleIdentifier = bundle }
        if let name = payload.applicationName { merged.appName = name }
        if payload.isPlaying != nil || payload.playbackRate != nil {
            merged.isPlaying = Self.resolvedIsPlaying(
                flag: payload.isPlaying,
                rate: payload.playbackRate
            )
        }
        if let rate = payload.playbackRate {
            merged.playbackRate = rate
        } else if let playing = payload.isPlaying, playing != isPlaying {
            merged.playbackRate = playing ? 1 : 0
        }
        if let micros = payload.durationMicros {
            merged.duration = micros / 1_000_000
        } else if switchedTrack {
            merged.duration = 0
        }
        if let micros = payload.elapsedTimeMicros {
            merged.elapsed = micros / 1_000_000
        } else if switchedTrack {
            merged.elapsed = 0
        }
        if payload.elapsedTimeMicros == nil, !switchedTrack,
           merged.isPlaying != isPlaying || merged.playbackRate != playbackRate {
            // Anchor the old clock at the transition. Otherwise a pause rewinds
            // to the last position sample and a resume counts time spent paused.
            let transition = payload.timestampEpochMicros
                .map { Date(timeIntervalSince1970: $0 / 1_000_000) } ?? Date()
            merged.timestamp = max(timestamp, transition)
            merged.elapsed = extrapolatedElapsed(at: merged.timestamp)
        } else if payload.elapsedTimeMicros != nil || switchedTrack {
            // A fresh position is valid now. Metadata-only diffs must retain
            // the old timestamp or they rewind client-side extrapolation.
            merged.timestamp = payload.timestampEpochMicros
                .map { Date(timeIntervalSince1970: $0 / 1_000_000) } ?? Date()
        }
        if let shuffle = payload.shuffleMode.flatMap({ ShuffleMode(rawValue: $0.rawValue) }) {
            merged.shuffleMode = shuffle
        }
        if let repeatMode = payload.repeatMode.flatMap({ RepeatMode(rawValue: $0.rawValue) }) {
            merged.repeatMode = repeatMode
        }
        return merged
    }

    /// Maps the adapter payload into the app-level model.
    init(payload: TrackInfo.Payload) {
        let playing = Self.resolvedIsPlaying(flag: payload.isPlaying, rate: payload.playbackRate)
        self.init(
            title: payload.title ?? "",
            artist: payload.artist ?? "",
            album: payload.album ?? "",
            artworkImage: payload.artwork,
            bundleIdentifier: payload.bundleIdentifier,
            appName: payload.applicationName,
            isPlaying: playing,
            duration: (payload.durationMicros ?? 0) / 1_000_000,
            elapsed: (payload.elapsedTimeMicros ?? 0) / 1_000_000,
            timestamp: payload.timestampEpochMicros
                .map { Date(timeIntervalSince1970: $0 / 1_000_000) } ?? Date(),
            playbackRate: payload.playbackRate ?? (playing ? 1 : 0),
            shuffleMode: payload.shuffleMode
                .flatMap { ShuffleMode(rawValue: $0.rawValue) } ?? .off,
            repeatMode: payload.repeatMode
                .flatMap { RepeatMode(rawValue: $0.rawValue) } ?? .off
        )
    }
}
