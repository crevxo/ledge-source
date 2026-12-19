import AppKit
import Combine
import SwiftUI
import MediaRemoteAdapter

/// Which media source the widget is allowed to display/control: any app, or
/// one app by bundle identifier. Stored as "any" or the bundle identifier.
struct MediaSourceFilter: Hashable, Identifiable {
    let rawValue: String

    init(rawValue: String) {
        switch rawValue {
        // Values saved before any app could be chosen.
        case "spotify": self.rawValue = "com.spotify.client"
        case "appleMusic": self.rawValue = "com.apple.Music"
        case "": self.rawValue = "any"
        default: self.rawValue = rawValue
        }
    }

    static let any = MediaSourceFilter(rawValue: "any")
    static let appleMusic = MediaSourceFilter(rawValue: "com.apple.Music")
    static let spotify = MediaSourceFilter(rawValue: "com.spotify.client")

    var id: String { rawValue }

    var bundleIdentifier: String? { rawValue == "any" ? nil : rawValue }

    var displayName: String {
        switch rawValue {
        case "any": return "Any app"
        case "com.apple.Music": return "Apple Music"
        case "com.spotify.client": return "Spotify"
        default:
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: rawValue) else { return rawValue }
            return url.deletingPathExtension().lastPathComponent
        }
    }

    /// The AppleScript fallback only knows Spotify and Music.
    var scriptPlayer: MediaScriptPlayerController.PlayerApp? {
        MediaScriptPlayerController.PlayerApp.allCases.first { $0.bundleIdentifier == bundleIdentifier }
    }

    func allows(bundleIdentifier: String?) -> Bool {
        guard let required = self.bundleIdentifier else { return true }
        return bundleIdentifier == required
    }
}

/// App-wide now-playing hub. Streams system media state from the MediaRemote
/// adapter (perl loophole), automatically falls back to AppleScript control of
/// Spotify / Apple Music when the adapter yields nothing, and exposes controls,
/// artwork tint, quick-peek triggers, and the system output volume.
@MainActor
final class MusicManager: ObservableObject {
    static let shared = MusicManager()

    // MARK: Published state

    @Published private(set) var playback: MediaPlaybackState?
    /// Vivid tint derived from the average artwork color (for glows/visualizer).
    @Published private(set) var artworkTint: Color = .white.opacity(0.85)
    /// A deep version of the cover's colour for the "Artwork tint" notch
    /// background. Nil for grayscale covers or nothing playing (plain black).
    @Published private(set) var artworkBackground: Color?
    /// Icon of the app currently providing playback.
    @Published private(set) var sourceAppIcon: NSImage?
    /// True while the AppleScript Spotify/Music fallback is driving state.
    @Published private(set) var usingScriptFallback = false
    /// True when the user denied Automation consent for the fallback.
    @Published private(set) var automationPermissionDenied = false
    /// Set briefly when the song changes; the island announces the new track
    /// for as long as it is true.
    @Published var showQuickPeek = false
    /// Snapshot to render inside the quick peek (kept stable during hide animation).
    @Published private(set) var quickPeekPlayback: MediaPlaybackState?
    /// System output volume 0...1 (read lazily; see `refreshSystemVolume`).
    @Published private(set) var systemVolume: Double = 0.5
    /// Spotify's or Music's own volume 0...1, once known.
    @Published private(set) var playerVolume: Double?

    /// Whether the adapter's dylib + perl script could be located at all
    /// (false when build-app.sh did not bundle them — see INTEGRATION.md).
    nonisolated var adapterResourcesAvailable: Bool { MediaAdapterTransport.isAvailable }

    // MARK: Settings

    @AppStorage("media.enabled") var mediaEnabled = true {
        willSet { objectWillChange.send() }
        didSet { if oldValue != mediaEnabled { enabledDidChange() } }
    }
    @AppStorage("media.restrictTo") var restrictToRaw = MediaSourceFilter.any.rawValue {
        willSet { objectWillChange.send() }
        didSet { if oldValue != restrictToRaw { restrictionDidChange() } }
    }
    @AppStorage("media.showVisualizer") var showVisualizer = true {
        willSet { objectWillChange.send() }
    }
    /// What the player card's volume slider moves: "player" (Spotify's or
    /// Music's own volume, falling back to the Mac for other apps) or "system".
    @AppStorage("media.volumeTarget") var volumeTarget = "player" {
        willSet { objectWillChange.send() }
        didSet { if oldValue != volumeTarget { refreshSystemVolume(force: true) } }
    }
    @AppStorage("media.remoteArtwork") var remoteArtworkEnabled = false {
        willSet { objectWillChange.send() }
        didSet {
            guard oldValue != remoteArtworkEnabled else { return }
            remoteArtworkSettingDidChange()
        }
    }

    var sourceFilter: MediaSourceFilter {
        get { MediaSourceFilter(rawValue: restrictToRaw) }
        set { restrictToRaw = newValue.rawValue }
    }

    /// Apps that have reported playback, most recent first. Recorded before the
    /// source filter runs, so an app the filter is currently rejecting still
    /// turns up in the picker.
    @Published private(set) var seenSources: [String] =
        UserDefaults.standard.stringArray(forKey: "media.seenSources") ?? []

    /// What the settings picker offers: the built-ins, every app seen playing,
    /// and the current choice even if it has not played this run.
    var sourceChoices: [MediaSourceFilter] {
        var choices: [MediaSourceFilter] = [.any, .appleMusic, .spotify]
        for id in seenSources {
            let choice = MediaSourceFilter(rawValue: id)
            if !choices.contains(choice) { choices.append(choice) }
        }
        if !choices.contains(sourceFilter) { choices.append(sourceFilter) }
        return choices
    }

    private func noteSource(_ bundleIdentifier: String?) {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty,
              seenSources.first != bundleIdentifier else { return }
        var next = seenSources.filter { $0 != bundleIdentifier }
        next.insert(bundleIdentifier, at: 0)
        seenSources = Array(next.prefix(8))
        UserDefaults.standard.set(seenSources, forKey: "media.seenSources")
    }

    // MARK: Internals

    private let transport = MediaAdapterTransport()
    private let scriptController = MediaScriptPlayerController()

    private var started = false
    private var startDate = Date.distantPast
    private var adapterEverDelivered = false
    private var adapterRestartAttempts = 0
    private var fallbackProbeTask: Task<Void, Never>?
    private var quickPeekHideTask: Task<Void, Never>?
    private var pendingPlaybackClearTask: Task<Void, Never>?
    /// Track we have already asked the player about, so a track with genuinely
    /// no artwork is not re-queried on every update.
    private var artworkBackfillIdentity: String?
    private var artworkBackfillTask: Task<Void, Never>?
    private var queuedTrackTask: Task<Void, Never>?
    private var queuedTrackCandidate: MediaPlaybackState?
    private var spotifyPlaybackObserver: NSObjectProtocol?
    private var spotifyCheckTask: Task<Void, Never>?
    private var confirmedSpotifyIdentity: String?
    private var confirmedSpotifyAt = Date.distantPast
    /// Player says it is playing, but the position is not advancing.
    @Published private(set) var isStalled = false
    private var iconCacheBundleID: String?
    private var pendingVolumeWrite: DispatchWorkItem?
    private var playerVolumeTarget: (bundleID: String, value: Double)?
    private var volumeReadID = UUID()
    private var playerVolumeWriter: Task<Void, Never>?
    private var playerVolumeBundleID: String?
    private var volumeObserver: AnyCancellable?

    private init() {
        transport.onTrackInfo = { [weak self] info, isDiff in
            // Transport already hops to the main queue.
            MainActor.assumeIsolated { self?.ingestAdapter(info, isDiff: isDiff) }
        }
        transport.onTerminated = { [weak self] in
            MainActor.assumeIsolated { self?.adapterTerminated() }
        }
        scriptController.onStateChanged = { [weak self] state in
            self?.ingest(state, fromFallback: true)
        }
        scriptController.onPermissionDenied = { [weak self] in
            self?.automationPermissionDenied = true
        }
        spotifyPlaybackObserver = DistributedNotificationCenter.default().addObserver(
            forName: MediaScriptPlayerController.PlayerApp.spotify.playbackNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated { self?.spotifyPlaybackDidChange(notification) }
        }
    }

    // MARK: Lifecycle (call `start()` once at app launch)

    func start() {
        guard !started else { return }
        started = true
        startDate = Date()
        volumeObserver = HUDVolumeManager.shared.$volume
            .removeDuplicates()
            .sink { [weak self] value in self?.systemVolume = Double(value) }
        guard mediaEnabled else { return }
        beginListening()
    }

    func stop() {
        spotifyCheckTask?.cancel()
        fallbackProbeTask?.cancel()
        pendingPlaybackClearTask?.cancel()
        pendingPlaybackClearTask = nil
        cancelQueuedTrack()
        artworkBackfillTask?.cancel()
        artworkBackfillTask = nil
        artworkBackfillIdentity = nil
        transport.stop()
        scriptController.stop()
        usingScriptFallback = false
        let previous = playback
        playback = nil
        updateDerived(previous: previous, current: nil)
    }

    private func beginListening() {
        adapterEverDelivered = false
        adapterRestartAttempts = 0
        scriptController.restriction = sourceFilter.scriptPlayer
        transport.start()
        scheduleFallbackProbe(after: 5)
        refreshSystemVolume()
    }

    private func enabledDidChange() {
        guard started else { return }
        if mediaEnabled {
            beginListening()
        } else {
            stop()
        }
    }

    private func restrictionDidChange() {
        scriptController.restriction = sourceFilter.scriptPlayer
        // Re-evaluate the current track against the new filter.
        if let current = playback,
           !sourceFilter.allows(bundleIdentifier: current.bundleIdentifier) {
            playback = nil
            updateDerived(previous: current, current: nil)
        }
        if usingScriptFallback { scriptController.refresh() }
    }

    // MARK: Adapter plumbing

    private func ingestAdapter(_ info: TrackInfo?, isDiff: Bool) {
        // A diff only carries what changed; applying it on top of the current
        // state is the difference between "position updated" and "everything
        // the payload omitted just became blank".
        let state: MediaPlaybackState? = info.map { info in
            if isDiff, let current = playback {
                return current.merging(payload: info.payload)
            }
            return MediaPlaybackState(payload: info.payload)
        }
        if let state, state.hasContent {
            adapterEverDelivered = true
        }
        MediaPayloadLog.record(state, isDiff: isDiff)
        adapterRestartAttempts = 0
        // macOS reports one now-playing app: whichever played last, even a
        // paused video. When that is not the chosen player, ask Spotify or
        // Music directly instead of showing nothing.
        let chosen = state.map { sourceFilter.allows(bundleIdentifier: $0.bundleIdentifier) } ?? false
        if state?.hasContent == true, !chosen, sourceFilter.scriptPlayer != nil {
            beginScriptFallbackIfPossible()
            return
        }
        if usingScriptFallback {
            // The chosen player has the slot back; the adapter is strictly better.
            guard chosen else { return }
            endScriptFallback()
        }
        ingest(state, fromFallback: false)
    }

    private func adapterTerminated() {
        guard started, mediaEnabled else { return }
        adapterRestartAttempts += 1
        if adapterRestartAttempts <= 3 {
            let delay = Double(adapterRestartAttempts)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, self.started, self.mediaEnabled else { return }
                self.transport.start()
            }
        } else {
            beginScriptFallbackIfPossible()
        }
    }

    private func scheduleFallbackProbe(after seconds: TimeInterval) {
        fallbackProbeTask?.cancel()
        fallbackProbeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            guard self.started, self.mediaEnabled, !self.adapterEverDelivered else { return }
            self.beginScriptFallbackIfPossible()
        }
    }

    private func beginScriptFallbackIfPossible() {
        guard !usingScriptFallback else { return }
        let candidates = sourceFilter.scriptPlayer.map { [$0] }
            ?? MediaScriptPlayerController.PlayerApp.allCases
        guard candidates.contains(where: \.isRunning) else {
            // Try again later; a player may launch after us.
            scheduleFallbackProbe(after: 10)
            return
        }
        usingScriptFallback = true
        scriptController.restriction = sourceFilter.scriptPlayer
        scriptController.start()
    }

    private func endScriptFallback() {
        usingScriptFallback = false
        scriptController.stop()
    }

    // MARK: State ingestion (both sources funnel here)

    private func ingest(_ incoming: MediaPlaybackState?, fromFallback: Bool,
                        bypassQueueHold: Bool = false) {
        // Ignore fallback updates while the adapter is authoritative.
        if fromFallback && !usingScriptFallback { return }
        if let incoming, incoming.hasContent { noteSource(incoming.bundleIdentifier) }

        // Spotify DJ pushes its whole upcoming queue through the now-playing
        // feed in a burst after an "up next" segment — several different tracks
        // within a few seconds, every one of them reporting position 0. Showing
        // whichever arrives last lands on a song further down the queue than
        // the one actually playing. A track that has not started yet is held
        // briefly; each new arrival restarts the hold, so only what survives
        // the burst is committed.
        if !bypassQueueHold,
           let candidate = incoming,
           candidate.hasContent,
           let current = playback,
           candidate.trackIdentity != current.trackIdentity,
           Self.shouldHoldUnconfirmedSpotifyTrack(
               candidate,
               current: current,
               confirmedIdentity: confirmedSpotifyIdentity,
               confirmedAt: confirmedSpotifyAt
           ) {
            holdQueuedTrack(candidate)
            return
        }
        cancelQueuedTrack()

        var state = incoming

        // Restrict-to-app filter.
        if let state_ = state,
           !sourceFilter.allows(bundleIdentifier: state_.bundleIdentifier) {
            state = nil
        }

        // MediaRemote briefly reports NIL while the active route/player changes.
        // Clearing immediately makes the whole card disappear between two valid
        // updates. Retain the verified state for a short grace period and cancel
        // the clear as soon as the next real payload arrives.
        if state == nil, playback != nil {
            guard pendingPlaybackClearTask == nil else { return }
            pendingPlaybackClearTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                self.pendingPlaybackClearTask = nil
                let previous = self.playback
                self.playback = nil
                self.updateDerived(previous: previous, current: nil)
            }
            return
        }
        pendingPlaybackClearTask?.cancel()
        pendingPlaybackClearTask = nil

        let previous = playback

        // Carry artwork forward when an update for the same track omits it.
        if var state_ = state,
           let previous,
           state_.trackIdentity == previous.trackIdentity,
           state_.artworkImage == nil,
           previous.artworkImage != nil {
            state_.artworkImage = previous.artworkImage
            state = state_
        }

        // A new track whose cover hasn't arrived: use one already seen for
        // this song or album.
        if var state_ = state, state_.artworkImage == nil,
           state_.trackIdentity != previous?.trackIdentity {
            if let cached = MediaArtworkCache.shared.image(
                title: state_.title, artist: state_.artist, album: state_.album) {
                state_.artworkImage = cached
                state = state_
            }
        }

        playback = state
        if !fromFallback, !bypassQueueHold, let state,
           state.bundleIdentifier == "com.spotify.client",
           !state.matchesSourceAndTrack(previous), state.trackIdentity != confirmedSpotifyIdentity {
            checkSpotifyTrack()
        }

        updateStall(previous: previous, current: state)
        if !isStalled || state?.matchesSourceAndTrack(previous) != true {
            stallVerifyTask?.cancel()
            stallVerifyTask = nil
        }
        if isStalled { verifyStall() }
        updateDerived(previous: previous, current: state)
        backfillArtworkIfNeeded(state)
        maybeTriggerQuickPeek(previous: previous, current: state)
    }

    /// A player that buffers keeps reporting `isPlaying`, so the only evidence
    /// of a stall is that its reported position stops advancing with the clock.
    /// A payload past this position is genuinely playing, not a queue preview.
    nonisolated private static let queueHoldPositionThreshold: TimeInterval = 0.75
    /// Long enough to outlast a DJ queue burst, short enough that a real track
    /// change is not visibly late.
    private static let queueHoldDuration: Duration = .milliseconds(1400)

    private func holdQueuedTrack(_ candidate: MediaPlaybackState) {
        queuedTrackTask?.cancel()
        queuedTrackCandidate = candidate
        queuedTrackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.queueHoldDuration)
            guard let self, !Task.isCancelled else { return }
            let actual = await self.scriptController.spotifySnapshotIfGranted()
            guard !Task.isCancelled else { return }
            self.queuedTrackTask = nil
            self.queuedTrackCandidate = nil
            self.ingest(actual ?? candidate, fromFallback: false, bypassQueueHold: true)
        }
    }

    private func cancelQueuedTrack() {
        queuedTrackTask?.cancel()
        queuedTrackTask = nil
        queuedTrackCandidate = nil
    }

    /// Spotify's distributed playback notification names the track that truly
    /// started and needs no Automation permission. It lets real changes bypass
    /// the defensive DJ queue hold immediately.
    private func spotifyPlaybackDidChange(_ notification: Notification) {
        guard let info = notification.userInfo else { return }
        func text(_ keys: [String]) -> String {
            for key in keys {
                if let value = info[key] as? String { return value }
            }
            return ""
        }
        let title = text(["Name", "name"])
        let artist = text(["Artist", "artist"])
        let album = text(["Album", "album"])
        guard !title.isEmpty || !artist.isEmpty else { return }
        let identity = "\(title)\u{1F}\(artist)\u{1F}\(album)"
        confirmedSpotifyIdentity = identity
        confirmedSpotifyAt = Date()
        checkSpotifyTrack(expected: identity)

        guard let candidate = queuedTrackCandidate,
              candidate.trackIdentity == identity else { return }
        cancelQueuedTrack()
        ingest(candidate, fromFallback: false, bypassQueueHold: true)
    }

    // Give the adapter time to catch up. Only ask Spotify on disagreement,
    // and discard replies if the user has switched tracks or players.
    private func checkSpotifyTrack(expected: String? = nil) {
        spotifyCheckTask?.cancel()
        spotifyCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.mediaEnabled, !self.usingScriptFallback,
                  let current = self.playback, current.bundleIdentifier == "com.spotify.client",
                  current.trackIdentity != expected, self.queuedTrackCandidate == nil,
                  let actual = await self.scriptController.spotifySnapshotIfGranted(),
                  !Task.isCancelled, !self.usingScriptFallback, self.queuedTrackCandidate == nil,
                  Self.shouldCorrectSpotify(current, displayed: self.playback, actual: actual)
            else { return }
            self.ingest(actual, fromFallback: false, bypassQueueHold: true)
        }
    }

    nonisolated static func shouldCorrectSpotify(_ original: MediaPlaybackState,
                                               displayed: MediaPlaybackState?,
                                               actual: MediaPlaybackState) -> Bool {
        original.bundleIdentifier == "com.spotify.client" &&
        original.matchesSourceAndTrack(displayed) &&
        actual.bundleIdentifier == original.bundleIdentifier && actual.isPlaying &&
        actual.hasContent && actual.trackIdentity != original.trackIdentity
    }

    nonisolated static func shouldHoldUnconfirmedSpotifyTrack(
        _ candidate: MediaPlaybackState,
        current: MediaPlaybackState,
        confirmedIdentity: String?,
        confirmedAt: Date,
        now: Date = Date()
    ) -> Bool {
        guard candidate.bundleIdentifier == "com.spotify.client",
              candidate.trackIdentity != current.trackIdentity,
              candidate.elapsed < queueHoldPositionThreshold else { return false }
        return !(confirmedIdentity == candidate.trackIdentity
                 && now.timeIntervalSince(confirmedAt) < 3)
    }

    private var stallVerifyTask: Task<Void, Never>?

    // MARK: Lyric sync

    /// Lyrics are only as good as the position they're timed against, and
    /// the system's now-playing position drifts: Spotify sends few updates
    /// while a song plays and rounds what it sends. While lyrics are on
    /// screen, the player is asked for its exact position every few seconds
    /// and the clock is corrected when it's off.
    private var lyricViewers = 0
    private var lyricSyncTask: Task<Void, Never>?

    func lyricsAppeared() {
        lyricViewers += 1
        guard lyricSyncTask == nil else { return }
        lyricSyncTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.resyncPosition()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    func lyricsDisappeared() {
        lyricViewers = max(0, lyricViewers - 1)
        guard lyricViewers == 0 else { return }
        lyricSyncTask?.cancel()
        lyricSyncTask = nil
    }

    private func resyncPosition() async {
        guard let current = playback, current.isPlaying, !isStalled else { return }
        // The answer is taken as true halfway through the round trip.
        let asked = Date()
        guard let position = await scriptController.playerPosition(
            bundleID: current.bundleIdentifier, onlyIfGranted: true) else { return }
        let answered = Date()
        guard let now = playback, now.matchesSourceAndTrack(current), now.isPlaying,
              now.timestamp == current.timestamp else { return }
        let at = asked.addingTimeInterval(answered.timeIntervalSince(asked) / 2)
        let expected = now.extrapolatedElapsed(at: at)
        // A seek just happened, or the read was slow: leave it to the next round.
        guard answered.timeIntervalSince(asked) < 0.5,
              abs(position - expected) > 0.12, abs(position - expected) < 10 else { return }
        playback?.elapsed = position
        playback?.timestamp = at
    }

    /// Spotify sends few updates while a song simply plays, and around a track
    /// start it can send two in a row whose positions barely move. That looks
    /// like a stall, and with no further update the bar stays frozen for the
    /// rest of the song. So a stall is checked against the player's own
    /// position: if the song is in fact moving, the position is corrected and
    /// the stall cleared. A real buffering pause reads the same position and
    /// stays stalled until it recovers.
    private func verifyStall() {
        guard stallVerifyTask == nil, let original = playback else { return }
        stallVerifyTask = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.stallVerifyTask = nil } }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, !Task.isCancelled, self.isStalled,
                      let current = self.playback, original.matchesSourceAndTrack(current),
                      let position = await self.scriptController.playerPosition(bundleID: current.bundleIdentifier)
                else { return }
                guard !Task.isCancelled, self.isStalled, current.matchesSourceAndTrack(self.playback),
                      self.playback?.isPlaying == true else { return }
                guard self.playback?.timestamp == current.timestamp else { continue }
                if position > current.elapsed + 0.5 {
                    MediaPayloadLog.note("stall: cleared, player at \(position)s, payload said \(current.elapsed)s")
                    self.isStalled = false
                    self.playback?.isStalled = false
                    self.playback?.elapsed = position
                    self.playback?.timestamp = Date()
                    return
                }
            }
        }
    }

    private func updateStall(previous: MediaPlaybackState?, current: MediaPlaybackState?) {
        // Only on an actual transition: `playback` was just assigned and has
        // already published, so writing it unconditionally would cost a second
        // SwiftUI invalidation pass on every media update.
        defer {
            if playback != nil, playback?.isStalled != isStalled {
                playback?.isStalled = isStalled
            }
        }
        guard let current, current.isPlaying else {
            isStalled = false
            return
        }
        guard let previous,
              previous.isPlaying,
              previous.matchesSourceAndTrack(current) else {
            isStalled = false
            return
        }
        let wallClock = current.timestamp.timeIntervalSince(previous.timestamp)
        // Too short a gap cannot distinguish a stall from timestamp jitter, and
        // a seek moves the position without meaning anything about buffering.
        guard wallClock > 0.75 else { return }
        let advanced = current.elapsed - previous.elapsed
        guard advanced > -1 else {
            isStalled = false
            return
        }
        isStalled = advanced < wallClock * 0.25
        if isStalled {
            MediaPayloadLog.note("stall: \(String(format: "%.2f", advanced))s advanced in \(String(format: "%.2f", wallClock))s")
        }
    }

    /// MediaRemote omits artwork for some items — a local file played through
    /// Spotify arrives with full metadata and no image. Ask the player itself.
    private func backfillArtworkIfNeeded(_ state: MediaPlaybackState?) {
        guard let state, state.hasContent, state.artworkImage == nil else {
            artworkBackfillTask?.cancel()
            artworkBackfillTask = nil
            artworkBackfillIdentity = nil
            return
        }
        let identity = state.trackIdentity
        guard artworkBackfillIdentity != identity else { return }
        artworkBackfillTask?.cancel()
        artworkBackfillIdentity = identity
        let snapshot = state

        artworkBackfillTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await MediaArtworkBackfill.artwork(
                for: snapshot,
                allowRemote: self.remoteArtworkEnabled
            )
            guard !Task.isCancelled, self.playback?.trackIdentity == identity,
                  self.playback?.artworkImage == nil else { return }
            switch outcome {
            case .found(let image):
                self.applyBackfilledArtwork(image, identity: identity)
            case .notFound:
                // A folder grant or local file can appear after the first
                // lookup. Retry sparingly while this exact track stays up.
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, self.playback?.trackIdentity == identity,
                      self.playback?.artworkImage == nil else { return }
                self.artworkBackfillIdentity = nil
                self.backfillArtworkIfNeeded(self.playback)
            case .retryableFailure:
                // An offline or throttled lookup remains unknown. Retry while
                // the same track is current instead of remembering a lie.
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, self.playback?.trackIdentity == identity,
                      self.playback?.artworkImage == nil else { return }
                self.artworkBackfillIdentity = nil
                self.backfillArtworkIfNeeded(self.playback)
            }
        }
    }

    /// A new folder grant invalidates both the file lookup miss and the
    /// delayed retry for the current track.
    func retryMissingArtwork() {
        guard let playback, playback.artworkImage == nil else { return }
        artworkBackfillIdentity = nil
        backfillArtworkIfNeeded(playback)
    }

    private func applyBackfilledArtwork(_ image: NSImage, identity: String) {
        guard var updated = playback, updated.trackIdentity == identity else { return }
        updated.artworkImage = image
        MediaArtworkCache.shared.store(image, title: updated.title, artist: updated.artist, album: updated.album)
        playback = updated
        if var peek = quickPeekPlayback, peek.trackIdentity == identity {
            peek.artworkImage = image
            quickPeekPlayback = peek
        }
        applyArtworkColors(for: image)
    }

    /// Puts a sample track on screen without a player, for rendered previews.
    func showPreview(_ state: MediaPlaybackState) {
        playback = state
        applyArtworkColors(for: state.artworkImage)
    }

    private func applyArtworkColors(for image: NSImage?) {
        let colors = MediaArtworkColor.colors(for: image)
        artworkTint = colors.tint
        artworkBackground = colors.background
    }

    private func remoteArtworkSettingDidChange() {
        guard started else { return }
        artworkBackfillTask?.cancel()
        artworkBackfillTask = nil
        artworkBackfillIdentity = nil
        if remoteArtworkEnabled { backfillArtworkIfNeeded(playback) }
    }

    private func updateDerived(previous: MediaPlaybackState?, current: MediaPlaybackState?) {
        if current?.bundleIdentifier != previous?.bundleIdentifier {
            playerVolumeTarget = nil
            playerVolume = nil
            playerVolumeBundleID = nil
            volumeReadID = UUID()
        }
        guard let current else {
            quickPeekHideTask?.cancel()
            showQuickPeek = false
            quickPeekPlayback = nil
            isStalled = false
            stallVerifyTask?.cancel()
            stallVerifyTask = nil
            applyArtworkColors(for: nil)
            sourceAppIcon = nil
            iconCacheBundleID = nil
            return
        }

        // Recompute the tint only when the artwork actually changed.
        if current.trackIdentity != previous?.trackIdentity
            || current.bundleIdentifier != previous?.bundleIdentifier {
            refreshPlayerModes()
        }

        let artworkChanged = current.artworkImage !== previous?.artworkImage
        if artworkChanged {
            applyArtworkColors(for: current.artworkImage)
            if let image = current.artworkImage {
                MediaArtworkCache.shared.store(image, title: current.title,
                                               artist: current.artist, album: current.album)
            }
        }

        // Cache the source app icon per bundle id.
        if current.bundleIdentifier != iconCacheBundleID {
            iconCacheBundleID = current.bundleIdentifier
            refreshPlayerVolume()
            if let bid = current.bundleIdentifier,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                sourceAppIcon = NSWorkspace.shared.icon(forFile: url.path)
            } else {
                sourceAppIcon = nil
            }
        }
    }

    private func maybeTriggerQuickPeek(previous: MediaPlaybackState?, current: MediaPlaybackState?) {
        guard let current, current.hasContent else { return }
        let changed: Bool
        if let previous {
            changed = previous.trackIdentity != current.trackIdentity
        } else { changed = current.isPlaying }
        guard changed else { return }

        quickPeekPlayback = current
        showQuickPeek = true
        quickPeekHideTask?.cancel()
        quickPeekHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard let self, !Task.isCancelled else { return }
            self.showQuickPeek = false
        }
    }

    /// Development only, via the debug channel: replays the song-change peek
    /// for the current track so it can be inspected without skipping.
    func debugReplayQuickPeek() {
        maybeTriggerQuickPeek(previous: nil, current: playback.map { var state = $0; state.isPlaying = true; return state })
    }

    // MARK: Controls

    func togglePlayPause() {
        if usingScriptFallback {
            scriptController.togglePlayPause()
        } else {
            transport.send("toggle_play_pause")
        }
        // Optimistic flip so the UI reacts instantly.
        if var state = playback {
            let now = Date()
            state.elapsed = state.extrapolatedElapsed(at: now)
            state.timestamp = now
            state.isPlaying.toggle()
            state.playbackRate = state.isPlaying ? max(state.playbackRate, 1) : 0
            playback = state
        }
    }

    /// Spotify mishandles the system next/previous commands for a local file:
    /// instead of changing track it seeks about ten seconds through the one
    /// playing. Its own scripting interface — the same path its UI buttons take
    /// — moves correctly for both local and streamed tracks, so Spotify is
    /// driven that way and falls back to the system command if Automation is
    /// unavailable.
    func nextTrack() {
        guard !usingScriptFallback else {
            scriptController.nextTrack()
            return
        }
        guard isSpotify else {
            transport.send("next_track")
            return
        }
        scriptController.nextTrack { [weak self] in self?.transport.send("next_track") }
    }

    func previousTrack() {
        guard !usingScriptFallback else {
            scriptController.previousTrack()
            return
        }
        guard isSpotify else {
            transport.send("previous_track")
            return
        }
        scriptController.previousTrack { [weak self] in self?.transport.send("previous_track") }
    }

    private var isSpotify: Bool { playback?.bundleIdentifier == "com.spotify.client" }

    func seek(to seconds: TimeInterval) {
        guard seconds.isFinite, seconds < Double(Int.max) else { return }
        let clamped = max(0, seconds)
        isStalled = false
        if usingScriptFallback {
            scriptController.seek(to: clamped)
        } else {
            transport.send("set_time \(clamped)")
        }
        if var state = playback {
            state.isStalled = false
            state.elapsed = clamped
            state.timestamp = Date()
            playback = state
        }
    }

    func toggleShuffle() {
        let current = playback?.shuffleMode ?? .off
        let next: MediaPlaybackState.ShuffleMode = current == .off ? .songs : .off
        // Spotify ignores the system's shuffle and repeat commands, so the
        // players Ledge can script are always told directly.
        modesSettleUntil = Date().addingTimeInterval(2)
        if let app = playback?.scriptPlayerApp {
            scriptController.setShuffle(next.isOn, in: app)
        } else if usingScriptFallback {
            scriptController.setShuffle(next.isOn)
        } else {
            // MediaRemote's wire enum is 1-based: 1 off, 2 albums, 3 songs.
            let wire: Int
            switch next {
            case .off: wire = 1
            case .albums: wire = 2
            case .songs: wire = 3
            }
            transport.send("set_shuffle_mode \(wire)")
        }
        if var state = playback {
            state.shuffleMode = next
            playback = state
        }
    }

    func cycleRepeatMode() {
        let current = playback?.repeatMode ?? .off
        let next: MediaPlaybackState.RepeatMode
        switch current {
        case .off: next = .all
        case .all: next = .one
        case .one: next = .off
        }
        modesSettleUntil = Date().addingTimeInterval(2)
        if let app = playback?.scriptPlayerApp {
            // Spotify's scripting has repeat on or off and no repeat-one, so
            // Ledge keeps the song looping itself; Spotify stays on repeat.
            if app == .spotify {
                spotifyRepeatOne = next == .one
                if next != .one { scriptController.setRepeat(next, in: app) }
            } else {
                scriptController.setRepeat(next, in: app)
            }
        } else if usingScriptFallback {
            scriptController.setRepeat(next)
        } else {
            // MediaRemote's wire enum is 1-based: 1 off, 2 one, 3 all.
            transport.send("set_repeat_mode \(next.rawValue + 1)")
        }
        if var state = playback {
            state.repeatMode = next
            playback = state
        }
    }

    // MARK: System volume

    /// Core Audio publishes output changes through HUDVolumeManager. No script
    /// or synchronous work is needed when the player card appears.
    func refreshSystemVolume(force: Bool = false) {
        let value = Double(HUDVolumeManager.shared.volume)
        if force || systemVolume != value { systemVolume = value }
        refreshPlayerVolume()
        refreshPlayerModes()
    }

    // MARK: Player volume

    /// True when the slider moves the current player's own volume.
    var sliderControlsPlayer: Bool {
        volumeTarget == "player" && !automationPermissionDenied && playback?.scriptPlayerApp != nil
    }

    /// What the slider shows. The Mac's volume stands in until the player's
    /// own is known, which needs Automation access.
    var sliderVolume: Double {
        sliderControlsPlayer ? (playerVolume ?? systemVolume) : systemVolume
    }

    func setSliderVolume(_ value: Double) {
        guard sliderControlsPlayer, let bundleID = playback?.bundleIdentifier else {
            setSystemVolume(value)
            return
        }
        let clamped = min(max(value, 0), 1)
        playerVolume = clamped
        playerVolumeBundleID = bundleID
        volumeReadID = UUID()
        playerVolumeTarget = (bundleID, clamped)
        guard playerVolumeWriter == nil else { return }
        // One write at a time, always the newest value: a script round trip is
        // slower than a drag, and queueing every step would lag behind it.
        playerVolumeWriter = Task { @MainActor [weak self] in
            while let self, let target = self.playerVolumeTarget {
                self.playerVolumeTarget = nil
                guard self.sliderControlsPlayer, self.playback?.bundleIdentifier == target.bundleID else { continue }
                let ok = await self.scriptController.setPlayerVolume(target.value, bundleID: target.bundleID)
                if !ok, self.playerVolumeTarget == nil, self.playerVolumeBundleID == target.bundleID {
                    self.playerVolume = nil
                }
            }
            self?.playerVolumeWriter = nil
            if self?.playerVolumeBundleID != self?.playback?.bundleIdentifier {
                self?.refreshPlayerVolume()
            }
        }
    }

    /// Shows the player's real shuffle and repeat when the player or track
    /// changes, since Spotify doesn't report them.
    func refreshPlayerModes() {
        guard let current = playback, let app = current.scriptPlayerApp else { return }
        Task { @MainActor [weak self] in
            guard let modes = await self?.scriptController.playerModes(bundleID: current.bundleIdentifier),
                  let self, var state = self.playback, current.matchesSourceAndTrack(state),
                  // A click is still reaching the player; don't undo it.
                  Date() >= self.modesSettleUntil else { return }
            var repeatMode = modes.repeatMode
            if app == .spotify {
                // Repeat turned off in Spotify ends Ledge's song loop too.
                if repeatMode == .off { self.spotifyRepeatOne = false }
                if self.spotifyRepeatOne { repeatMode = .one }
            }
            guard state.shuffleMode != modes.shuffle || state.repeatMode != repeatMode else { return }
            state.shuffleMode = modes.shuffle
            state.repeatMode = repeatMode
            self.playback = state
        }
    }

    // MARK: Spotify repeat-one

    /// Loops the current Spotify song by seeking back to the start just before
    /// it ends. Spotify stays on plain repeat underneath.
    private var spotifyRepeatOne = false {
        didSet {
            guard spotifyRepeatOne != oldValue else { return }
            repeatOneTask?.cancel()
            repeatOneTask = nil
            guard spotifyRepeatOne else { return }
            scriptController.setRepeat(.all, in: .spotify)
            repeatOneTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard let self, !Task.isCancelled, self.spotifyRepeatOne else { return }
                    await self.loopSpotifyIfAtEnd()
                }
            }
        }
    }
    private var repeatOneTask: Task<Void, Never>?
    private var modesSettleUntil = Date.distantPast

    private func loopSpotifyIfAtEnd() async {
        guard let state = playback, state.scriptPlayerApp == .spotify,
              state.isPlaying, state.duration > 3 else { return }
        // The estimate is cheap; only near the end is the real position asked.
        guard state.duration - state.extrapolatedElapsed(at: Date()) < 3,
              let position = await scriptController.playerPosition(bundleID: state.bundleIdentifier),
              !Task.isCancelled, spotifyRepeatOne, state.matchesSourceAndTrack(playback),
              playback?.isPlaying == true, state.duration - position < 1.8 else { return }
        scriptController.seek(to: 0, in: .spotify)
        try? await Task.sleep(for: .seconds(2))
    }

    private func refreshPlayerVolume() {
        let readID = UUID()
        volumeReadID = readID
        guard sliderControlsPlayer, let bundleID = playback?.bundleIdentifier else {
            playerVolume = nil
            playerVolumeBundleID = nil
            return
        }
        if playerVolumeBundleID != bundleID { playerVolume = nil }
        guard playerVolumeWriter == nil else { return }
        Task { @MainActor [weak self] in
            guard let value = await self?.scriptController.playerVolume(bundleID: bundleID),
                  let self, self.volumeReadID == readID, self.sliderControlsPlayer, self.playerVolumeWriter == nil,
                  self.playback?.bundleIdentifier == bundleID else { return }
            self.playerVolume = value
            self.playerVolumeBundleID = bundleID
        }
    }

    /// Live slider updates: published immediately, written with a short throttle.
    func setSystemVolume(_ value: Double) {
        guard HUDVolumeManager.shared.canSetVolume else { return }
        let clamped = min(max(value, 0), 1)
        systemVolume = clamped
        pendingVolumeWrite?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                HUDVolumeManager.shared.setVolume(Float(self.systemVolume))
                self.systemVolume = Double(HUDVolumeManager.shared.volume)
            }
        }
        pendingVolumeWrite = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    /// Opens the Automation pane so the user can grant AppleScript consent.
    func openAutomationSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
        if let url { NSWorkspace.shared.open(url) }
    }
}
