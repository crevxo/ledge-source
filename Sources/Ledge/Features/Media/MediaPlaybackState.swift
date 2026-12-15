import AppKit
import Foundation

/// Snapshot of system-wide "now playing" state, source-agnostic
/// (MediaRemote adapter or AppleScript fallback).
struct MediaPlaybackState {
    enum ShuffleMode: Int {
        case off = 0
        case songs = 1
        case albums = 2

        var isOn: Bool { self != .off }
    }

    enum RepeatMode: Int {
        case off = 0
        case one = 1
        case all = 2
    }

    var title: String
    var artist: String
    var album: String
    var artworkImage: NSImage?
    var bundleIdentifier: String?
    var appName: String?
    var isPlaying: Bool
    /// The player reports playback but its position is not advancing — a
    /// buffering stream, typically. Set by `MusicManager`.
    var isStalled: Bool = false
    /// Track length in seconds. 0 when unknown (live streams etc.).
    var duration: TimeInterval
    /// Playback position (seconds) that was valid at `timestamp`.
    var elapsed: TimeInterval
    /// Moment `elapsed` was sampled — used for client-side extrapolation.
    var timestamp: Date
    /// 1.0 while playing, 0 while paused (other rates possible for podcasts).
    var playbackRate: Double
    var shuffleMode: ShuffleMode
    var repeatMode: RepeatMode
    /// Remote artwork URL (Spotify AppleScript fallback) fetched lazily.
    var artworkRemoteURL: String?

    init(
        title: String = "",
        artist: String = "",
        album: String = "",
        artworkImage: NSImage? = nil,
        bundleIdentifier: String? = nil,
        appName: String? = nil,
        isPlaying: Bool = false,
        duration: TimeInterval = 0,
        elapsed: TimeInterval = 0,
        timestamp: Date = Date(),
        playbackRate: Double = 0,
        shuffleMode: ShuffleMode = .off,
        repeatMode: RepeatMode = .off
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkImage = artworkImage
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.isPlaying = isPlaying
        self.duration = duration
        self.elapsed = elapsed
        self.timestamp = timestamp
        self.playbackRate = playbackRate
        self.shuffleMode = shuffleMode
        self.repeatMode = repeatMode
    }

    /// Identity of the track (not the playback position) — used to detect song changes.
    var trackIdentity: String { "\(title)\u{1F}\(artist)\u{1F}\(album)" }

    func matchesSourceAndTrack(_ other: Self?) -> Bool {
        guard let other else { return false }
        return bundleIdentifier == other.bundleIdentifier && trackIdentity == other.trackIdentity
    }

    /// Extrapolated playback position at `date` without polling.
    func extrapolatedElapsed(at date: Date = Date()) -> TimeInterval {
        // A stalled player is not making progress, so running the clock forward
        // would march the seek bar and the timer through a song that is not
        // actually playing.
        guard isPlaying, !isStalled else { return clamped(elapsed) }
        let rate = playbackRate > 0 ? playbackRate : 1
        return clamped(elapsed + date.timeIntervalSince(timestamp) * rate)
    }

    private func clamped(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite else { return 0 }
        let low = max(0, value)
        guard duration > 0 else { return low }
        return min(low, duration)
    }

    var hasContent: Bool { !title.isEmpty || !artist.isEmpty }

    /// "3:41" / "1:02:11" style formatting.
    static func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds >= 0, let total = Int(exactly: seconds.rounded(.down)) else { return "0:00" }
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%lld:%02lld:%02lld", h, m, s)
        }
        return String(format: "%lld:%02lld", m, s)
    }
}

extension MediaPlaybackState {
    /// Spotify or Music, the players Ledge can script directly.
    var scriptPlayerApp: MediaScriptPlayerController.PlayerApp? {
        MediaScriptPlayerController.PlayerApp.allCases.first { $0.bundleIdentifier == bundleIdentifier }
    }
}
