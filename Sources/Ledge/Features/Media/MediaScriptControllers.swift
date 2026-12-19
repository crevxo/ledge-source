import AppKit
import Foundation

/// AppleScript-based now-playing fallback for Spotify and Apple Music.
/// Used when the MediaRemote adapter yields nothing (unbundled resources or a
/// future macOS breaking the perl loophole) while one of these players runs.
///
/// Requires `NSAppleEventsUsageDescription` in Info.plist; macOS asks the user
/// for per-app Automation consent on first use. Denial is surfaced via
/// `onPermissionDenied` (never crashes).
@MainActor
final class MediaScriptPlayerController {

    enum PlayerApp: String, CaseIterable {
        case spotify
        case appleMusic

        var bundleIdentifier: String {
            switch self {
            case .spotify: return "com.spotify.client"
            case .appleMusic: return "com.apple.Music"
            }
        }

        /// Name used inside `tell application "..."`.
        var scriptTarget: String {
            switch self {
            case .spotify: return "Spotify"
            case .appleMusic: return "Music"
            }
        }

        var displayName: String {
            switch self {
            case .spotify: return "Spotify"
            case .appleMusic: return "Apple Music"
            }
        }

        /// DistributedNotificationCenter name fired on playback changes (no TCC needed).
        var playbackNotification: Notification.Name {
            switch self {
            case .spotify: return Notification.Name("com.spotify.client.PlaybackStateChanged")
            case .appleMusic: return Notification.Name("com.apple.Music.playerInfo")
            }
        }

        var isRunning: Bool {
            !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
        }
    }

    /// Called on the main actor with a merged state (nil = nothing playing).
    var onStateChanged: ((MediaPlaybackState?) -> Void)?
    /// Fired once when Automation permission is denied (error -1743).
    var onPermissionDenied: (() -> Void)?
    /// Restrict polling/controls to a single player (from the settings picker).
    var restriction: PlayerApp?

    private(set) var activePlayer: PlayerApp?
    private(set) var isActive = false

    private var observers: [NSObjectProtocol] = []
    private var pollTimer: Timer?
    private var reportedPermissionDenial = false
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration = 0
    nonisolated private static let scriptQueue = DispatchQueue(
        label: "com.santiago.ledge.media-fallback-script", qos: .utility
    )

    private var artworkIdentity: String?
    private var artworkImage: NSImage?
    private var artworkFetchInFlight = false

    // MARK: Lifecycle

    func start() {
        guard !isActive else { return }
        isActive = true

        let center = DistributedNotificationCenter.default()
        for app in PlayerApp.allCases {
            let token = center.addObserver(
                forName: app.playbackNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            observers.append(token)
        }

        pollTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        pollTimer?.tolerance = 0.5
        refresh()
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        let center = DistributedNotificationCenter.default()
        observers.forEach { center.removeObserver($0) }
        observers.removeAll()
        pollTimer?.invalidate()
        pollTimer = nil
        refreshTask?.cancel()
        refreshTask = nil
        refreshGeneration += 1
        activePlayer = nil
        artworkIdentity = nil
        artworkImage = nil
    }

    // MARK: State polling

    func refresh() {
        guard isActive else { return }
        let candidates: [PlayerApp] = restriction.map { [$0] } ?? PlayerApp.allCases
        let running = candidates.filter(\.isRunning)
        guard !running.isEmpty else {
            activePlayer = nil
            onStateChanged?(nil)
            return
        }
        refreshGeneration += 1
        let generation = refreshGeneration
        let previousPlayer = activePlayer
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var states: [(PlayerApp, MediaPlaybackState)] = []
            for app in running {
                guard !Task.isCancelled else { return }
                if let state = await self.fetchState(from: app) {
                    states.append((app, state))
                }
            }
            guard !Task.isCancelled, self.isActive,
                  self.refreshGeneration == generation else { return }
            let chosen = states.first(where: { $0.1.isPlaying })
                ?? states.first(where: { $0.0 == previousPlayer })
                ?? states.first
            guard let (app, state) = chosen else {
                self.activePlayer = nil
                self.onStateChanged?(nil)
                return
            }
            self.activePlayer = app
            self.deliver(state, from: app)
        }
    }

    private func deliver(_ state: MediaPlaybackState, from app: PlayerApp) {
        var merged = state
        let needsArtwork = artworkIdentity != merged.trackIdentity
        merged.artworkImage = needsArtwork ? nil : artworkImage
        // Publish first: the Apple Music artwork script runs synchronously and
        // re-enters refresh() via storeArtwork once the image is decoded.
        onStateChanged?(merged)
        if needsArtwork {
            requestArtwork(for: merged, from: app)
        }
    }

    // MARK: Per-app state scripts

    func spotifySnapshotIfGranted() async -> MediaPlaybackState? {
        guard PlayerApp.spotify.isRunning, Self.automationGranted(to: .spotify) else { return nil }
        return await fetchState(from: .spotify)
    }

    private func fetchState(from app: PlayerApp) async -> MediaPlaybackState? {
        let source: String
        switch app {
        case .spotify:
            source = """
            tell application "Spotify"
                if player state is stopped then return "STOPPED"
                set sep to (character id 31)
                set t to current track
                set pos to "0"
                try
                    set pos to (player position as string)
                end try
                set dur to "0"
                try
                    set dur to ((duration of t) as string)
                end try
                set shuf to "false"
                try
                    set shuf to (shuffling as string)
                end try
                set rep to "false"
                try
                    set rep to (repeating as string)
                end try
                set art to ""
                try
                    set art to (artwork url of t)
                end try
                return (name of t) & sep & (artist of t) & sep & (album of t) & sep & (player state as string) & sep & pos & sep & dur & sep & shuf & sep & rep & sep & art
            end tell
            """
        case .appleMusic:
            source = """
            tell application "Music"
                if player state is stopped then return "STOPPED"
                set sep to (character id 31)
                set t to current track
                set pos to "0"
                try
                    set pos to (player position as string)
                end try
                set dur to "0"
                try
                    set dur to ((duration of t) as string)
                end try
                set shuf to "false"
                try
                    set shuf to (shuffle enabled as string)
                end try
                set rep to "off"
                try
                    set rep to (song repeat as string)
                end try
                return (name of t) & sep & (artist of t) & sep & (album of t) & sep & (player state as string) & sep & pos & sep & dur & sep & shuf & sep & rep & sep & ""
            end tell
            """
        }

        let execution = await Self.execute(source)
        handleScriptError(execution.errorCode)
        guard let text = execution.descriptor?.stringValue else { return nil }
        if text == "STOPPED" { return nil }

        let parts = text.components(separatedBy: "\u{1F}")
        guard parts.count >= 9 else { return nil }

        let title = parts[0]
        let artist = parts[1]
        let album = parts[2]
        let isPlaying = parts[3].lowercased().contains("playing")
        let position = parseScriptNumber(parts[4])
        var duration = parseScriptNumber(parts[5])
        if app == .spotify { duration /= 1000 } // Spotify reports milliseconds

        var shuffle: MediaPlaybackState.ShuffleMode = .off
        if parts[6].lowercased() == "true" { shuffle = .songs }

        var repeatMode: MediaPlaybackState.RepeatMode = .off
        switch app {
        case .spotify:
            repeatMode = parts[7].lowercased() == "true" ? .all : .off
        case .appleMusic:
            switch parts[7].lowercased() {
            case "one": repeatMode = .one
            case "all": repeatMode = .all
            default: repeatMode = .off
            }
        }

        var state = MediaPlaybackState(
            title: title,
            artist: artist,
            album: album,
            bundleIdentifier: app.bundleIdentifier,
            appName: app.displayName,
            isPlaying: isPlaying,
            duration: duration,
            elapsed: position,
            timestamp: Date(),
            playbackRate: isPlaying ? 1 : 0,
            shuffleMode: shuffle,
            repeatMode: repeatMode
        )
        if app == .spotify {
            state.artworkRemoteURL = parts[8].isEmpty ? nil : parts[8]
        }
        return state
    }

    /// AppleScript renders numbers with the locale decimal separator.
    private func parseScriptNumber(_ raw: String) -> Double {
        Double(raw.replacingOccurrences(of: ",", with: ".")) ?? 0
    }

    // MARK: Artwork

    private func requestArtwork(for state: MediaPlaybackState, from app: PlayerApp) {
        guard !artworkFetchInFlight else { return }
        let identity = state.trackIdentity
        artworkFetchInFlight = true

        switch app {
        case .spotify:
            guard let urlString = state.artworkRemoteURL,
                  let url = URL(string: urlString) else {
                artworkFetchInFlight = false
                return
            }
            let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.artworkFetchInFlight = false
                    guard let data, let image = NSImage(data: data) else { return }
                    self.storeArtwork(image, identity: identity)
                }
            }
            task.resume()

        case .appleMusic:
            let source = """
            tell application "Music"
                try
                    return raw data of artwork 1 of current track
                on error
                    return ""
                end try
            end tell
            """
            Task { @MainActor [weak self] in
                let execution = await Self.execute(source)
                guard let self else { return }
                self.artworkFetchInFlight = false
                self.handleScriptError(execution.errorCode)
                guard let data = execution.descriptor?.data, !data.isEmpty,
                      let image = NSImage(data: data) else { return }
                self.storeArtwork(image, identity: identity)
            }
        }
    }

    private func storeArtwork(_ image: NSImage, identity: String) {
        artworkIdentity = identity
        artworkImage = image
        refresh()
    }

    // MARK: Controls

    func togglePlayPause() { tell("playpause") }
    func nextTrack(onFailure: (@MainActor () -> Void)? = nil) {
        tell("next track", onFailure: onFailure)
    }

    func previousTrack(onFailure: (@MainActor () -> Void)? = nil) {
        tell("previous track", onFailure: onFailure)
    }

    func seek(to seconds: TimeInterval, in app: PlayerApp? = nil) {
        tell("set player position to \(Int(seconds))", in: app)
    }

    func setShuffle(_ on: Bool, in app: PlayerApp? = nil) {
        switch app ?? commandTarget() {
        case .spotify: tell("set shuffling to \(on)", in: .spotify)
        case .appleMusic: tell("set shuffle enabled to \(on)", in: .appleMusic)
        case nil: break
        }
    }

    func setRepeat(_ mode: MediaPlaybackState.RepeatMode, in app: PlayerApp? = nil) {
        switch app ?? commandTarget() {
        case .spotify:
            tell("set repeating to \(mode != .off)", in: .spotify)
        case .appleMusic:
            let value: String
            switch mode {
            case .off: value = "off"
            case .one: value = "one"
            case .all: value = "all"
            }
            tell("set song repeat to \(value)", in: .appleMusic)
        case nil:
            break
        }
    }

    private func commandTarget() -> PlayerApp? {
        if let restriction, restriction.isRunning { return restriction }
        if let activePlayer, activePlayer.isRunning { return activePlayer }
        return PlayerApp.allCases.first(where: \.isRunning)
    }

    private func tell(_ command: String, in target: PlayerApp? = nil,
                      onFailure: (@MainActor () -> Void)? = nil) {
        guard let app = target ?? commandTarget() else {
            onFailure?()
            return
        }
        Task { @MainActor [weak self] in
            let execution = await Self.execute("tell application \"\(app.scriptTarget)\" to \(command)")
            guard let self, !Task.isCancelled else { return }
            self.handleScriptError(execution.errorCode)
            if execution.errorCode != nil {
                // Automation refused or the player rejected the command; the
                // caller may still have a way through.
                onFailure?()
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self.refresh()
        }
    }

    // MARK: Script plumbing

    private func handleScriptError(_ code: Int?) {
        guard code == -1743, !reportedPermissionDenial else { return }
        reportedPermissionDenial = true
        onPermissionDenied?()
    }

    private final class ScriptExecution: @unchecked Sendable {
        let descriptor: NSAppleEventDescriptor?
        let errorCode: Int?
        init(descriptor: NSAppleEventDescriptor?, errorCode: Int?) {
            self.descriptor = descriptor
            self.errorCode = errorCode
        }
    }

    /// The player's own position in the current track, straight from Spotify
    /// or Music. Nil for any other player or if the script fails.
    func playerPosition(bundleID: String?, onlyIfGranted: Bool = false) async -> TimeInterval? {
        guard let app = PlayerApp.allCases.first(where: { $0.bundleIdentifier == bundleID }),
              app.isRunning, !onlyIfGranted || Self.automationGranted(to: app) else { return nil }
        let execution = await Self.execute("tell application \"\(app.scriptTarget)\" to return player position")
        guard let descriptor = execution.descriptor else { return nil }
        let value = descriptor.doubleValue
        return value.isFinite && value >= 0 ? value : nil
    }

    // MARK: Shuffle and repeat

    /// The player's real shuffle and repeat. Spotify publishes neither through
    /// the system's now-playing info, so it has to be asked. Only read when
    /// Automation access already exists.
    func playerModes(bundleID: String?) async
        -> (shuffle: MediaPlaybackState.ShuffleMode, repeatMode: MediaPlaybackState.RepeatMode)? {
        guard let app = PlayerApp.allCases.first(where: { $0.bundleIdentifier == bundleID }),
              app.isRunning, Self.automationGranted(to: app) else { return nil }
        let source: String
        switch app {
        case .spotify:
            source = "tell application \"Spotify\" to return ((shuffling as string) & \"|\" & (repeating as string))"
        case .appleMusic:
            source = "tell application \"Music\" to return ((shuffle enabled as string) & \"|\" & (song repeat as string))"
        }
        let execution = await Self.execute(source)
        guard let parts = execution.descriptor?.stringValue?.lowercased().split(separator: "|"),
              parts.count == 2 else { return nil }
        let shuffle: MediaPlaybackState.ShuffleMode = parts[0] == "true" ? .songs : .off
        let repeatMode: MediaPlaybackState.RepeatMode
        switch parts[1] {
        case "true", "all": repeatMode = .all
        case "one": repeatMode = .one
        default: repeatMode = .off
        }
        return (shuffle, repeatMode)
    }

    // MARK: Player volume

    /// The player's own volume, 0...1. Read only when Automation access already
    /// exists, so opening the notch never raises a permission prompt.
    func playerVolume(bundleID: String?) async -> Double? {
        guard let app = PlayerApp.allCases.first(where: { $0.bundleIdentifier == bundleID }),
              app.isRunning, Self.automationGranted(to: app) else { return nil }
        let execution = await Self.execute("tell application \"\(app.scriptTarget)\" to return sound volume")
        guard let descriptor = execution.descriptor else { return nil }
        let value = Double(descriptor.int32Value) / 100
        return min(max(value, 0), 1)
    }

    /// Sets the player's own volume. The first call may ask for Automation
    /// access; false when it was refused or the player rejected it.
    func setPlayerVolume(_ value: Double, bundleID: String?) async -> Bool {
        guard let app = PlayerApp.allCases.first(where: { $0.bundleIdentifier == bundleID }),
              app.isRunning else { return false }
        let percent = Int((min(max(value, 0), 1) * 100).rounded())
        let execution = await Self.execute("tell application \"\(app.scriptTarget)\" to set sound volume to \(percent)")
        handleScriptError(execution.errorCode)
        return execution.errorCode == nil
    }

    private static func automationGranted(to app: PlayerApp) -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: app.bundleIdentifier)
        guard let descriptor = target.aeDesc else { return false }
        return AEDeterminePermissionToAutomateTarget(descriptor, typeWildCard, typeWildCard, false) == noErr
    }

    private nonisolated static func execute(_ source: String) async -> ScriptExecution {
        await withCheckedContinuation { continuation in
            scriptQueue.async {
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(returning: ScriptExecution(descriptor: nil, errorCode: nil))
                    return
                }
                var error: NSDictionary?
                let descriptor = script.executeAndReturnError(&error)
                let code = error.flatMap { $0[NSAppleScript.errorNumber] as? Int }
                continuation.resume(returning: ScriptExecution(
                    descriptor: error == nil ? descriptor : nil,
                    errorCode: code
                ))
            }
        }
    }
}
