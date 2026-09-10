import Foundation

/// Opt-in capture of what MediaRemote actually reports, for diagnosing players
/// that announce the wrong track (Spotify DJ rewrites the now-playing item
/// ahead of the audio). Off unless the user turns it on:
///
///     defaults write com.santiago.ledge debug.mediaLog -bool YES
///
/// Writes one line per payload to ~/Library/Logs/Ledge-media.log and stops
/// itself at 5 MB so a forgotten flag cannot fill the disk.
enum MediaPayloadLog {
    private static let key = "debug.mediaLog"
    private static let limit = 5 * 1024 * 1024
    private static let queue = DispatchQueue(label: "com.santiago.ledge.media-log", qos: .utility)
    @MainActor private static let timestampFormatter = ISO8601DateFormatter()

    nonisolated(unsafe) private static var enabled: Bool?
    nonisolated(unsafe) private static var bytesWritten: Int?

    static let url: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Ledge-media.log")
    }()

    /// Re-read on demand rather than per payload; a UserDefaults hit on every
    /// media update is exactly the kind of cost this app does not want.
    static func refreshEnabled() { enabled = UserDefaults.standard.bool(forKey: key) }

    @MainActor
    static func record(_ state: MediaPlaybackState?, isDiff: Bool = false) {
        if enabled == nil { refreshEnabled() }
        guard enabled == true else { return }

        let stamp = timestampFormatter.string(from: Date())
        let line: String
        if let s = state {
            line = "\(stamp) \(isDiff ? "diff" : "full") title=\(quoted(s.title)) artist=\(quoted(s.artist)) "
                + "playing=\(s.isPlaying) rate=\(s.playbackRate) "
                + "elapsed=\(String(format: "%.2f", s.elapsed)) "
                + "duration=\(String(format: "%.2f", s.duration)) "
                + "sampled=\(timestampFormatter.string(from: s.timestamp)) "
                + "app=\(s.bundleIdentifier ?? "-")\n"
        } else {
            line = "\(stamp) <nil payload>\n"
        }

        // Seeded from the file already on disk, so the cap survives a
        // relaunch instead of restarting the count against the same file.
        append(Data(line.utf8))
    }

    /// Free-text diagnostic under the same flag, for tracing a lookup that
    /// fails silently — an artwork source has no UI to report into.
    static func note(_ message: String) {
        if enabled == nil { refreshEnabled() }
        guard enabled == true else { return }
        append(Data("\(Date()) \(message)\n".utf8))
    }

    private static func append(_ data: Data) {
        queue.async {
            let url = self.url
            if bytesWritten == nil {
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
                bytesWritten = (attributes?[.size] as? Int) ?? 0
            }
            guard (bytesWritten ?? 0) < limit else { return }
            bytesWritten = (bytesWritten ?? 0) + data.count
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) {
                try? fm.createDirectory(at: url.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
                try? data.write(to: url)
                return
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }

    private static func quoted(_ value: String) -> String { "\"\(value)\"" }
}
