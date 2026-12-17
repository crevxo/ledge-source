import AppKit
import CoreServices

/// Fills artwork that MediaRemote omitted without ever prompting for Automation
/// permission during ordinary playback.
enum MediaArtworkBackfill {
    enum Outcome {
        case found(NSImage)
        /// The services answered successfully and have no trustworthy image.
        case notFound
        /// Connectivity, throttling, or a server failure made the result unknown.
        case retryableFailure
    }

    private enum Lookup<Value> {
        case found(Value)
        case notFound
        case retryableFailure
    }

    private static let positiveCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 24 * 1_024 * 1_024
        return cache
    }()
    private static let cacheLock = NSLock()
    private static var negativeCache: [String: Date] = [:]
    private static let negativeCacheLifetime: TimeInterval = 60 * 60
    private static let rateLimiter = MusicBrainzRateLimiter()
    private static let scriptQueue = DispatchQueue(
        label: "com.santiago.ledge.media-artwork-script",
        qos: .utility
    )

    /// Tries a player only when Automation permission already exists, then uses
    /// the optional release lookup. Permission is never requested from here.
    static func artwork(for state: MediaPlaybackState, allowRemote: Bool) async -> Outcome {
        // The DJ's spoken segments are not tracks and have no cover to find.
        guard !isSpotifyDJ(state) else { return .notFound }
        if let local = await playerArtwork(forBundleIdentifier: state.bundleIdentifier) {
            return .found(local)
        }
        // The file on disk, before the network. It is exact rather than a guess
        // at the right release, and it is the only source for a local file:
        // Spotify draws a cover for those and publishes it nowhere.
        if let embedded = await MediaLocalFileArtwork.artwork(title: state.title, artist: state.artist) {
            return .found(embedded)
        }
        // Spotlight silently omits protected folders. Ask only after a miss
        // for a confirmed local track, never for a missing streaming cover.
        guard !Task.isCancelled else { return .notFound }
        if state.bundleIdentifier == "com.spotify.client",
           await spotifyIsPlayingLocalFile(), !Task.isCancelled,
           await MediaLocalFileArtwork.requestDownloadsOnce(), !Task.isCancelled,
           let embedded = await MediaLocalFileArtwork.artwork(title: state.title, artist: state.artist) {
            return .found(embedded)
        }
        guard allowRemote, !Task.isCancelled else { return .notFound }
        return await remoteArtwork(artist: state.artist, album: state.album)
    }

    /// Spotify's DJ reports its voice segments as artist "DJ X" on album "DJ".
    nonisolated static func isSpotifyDJ(_ state: MediaPlaybackState) -> Bool {
        state.bundleIdentifier == "com.spotify.client" && state.album == "DJ"
    }

    private static func playerArtwork(forBundleIdentifier bundleID: String?) async -> NSImage? {
        switch bundleID {
        case "com.spotify.client": return await spotifyArtwork()
        case "com.apple.Music", "com.apple.iTunes": return await appleMusicArtwork()
        default: return nil
        }
    }

    // MARK: Release lookup

    private static func remoteArtwork(artist: String, album: String) async -> Outcome {
        let key = cacheKey(artist: artist, album: album)
        guard !key.isEmpty else { return .notFound }
        if let image = positiveCache.object(forKey: key as NSString) { return .found(image) }
        if isNegativeCacheHit(key) { return .notFound }

        let result = await fetchRemoteArtwork(artist: artist, album: album)
        switch result {
        case .found(let image):
            positiveCache.setObject(image, forKey: key as NSString, cost: estimatedCost(of: image))
            return .found(image)
        case .notFound:
            storeNegativeCacheEntry(key)
            return .notFound
        case .retryableFailure:
            // Never turn an offline or rate-limited request into a remembered miss.
            return .retryableFailure
        }
    }

    private static func fetchRemoteArtwork(artist: String, album: String) async -> Lookup<NSImage> {
        let release: Lookup<String> = await releaseIdentifier(artist: artist, album: album)
        guard case .found(let mbid) = release else {
            switch release {
            case .notFound: return .notFound
            case .retryableFailure: return .retryableFailure
            case .found: preconditionFailure("Handled above")
            }
        }

        guard let url = URL(string: "https://coverartarchive.org/release/\(mbid)/front-500") else {
            return .retryableFailure
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse else { return .retryableFailure }
            if http.statusCode == 404 { return .notFound }
            guard (200..<300).contains(http.statusCode), data.count <= 12 * 1_024 * 1_024,
                  let image = NSImage(data: data) else { return .retryableFailure }
            return .found(image)
        } catch {
            return .retryableFailure
        }
    }

    private static func releaseIdentifier(artist: String, album: String) async -> Lookup<String> {
        guard let url = musicBrainzSearchURL(artist: artist, album: album) else {
            return .retryableFailure
        }
        do {
            try await rateLimiter.waitForTurn()
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            request.setValue(AppMetadata.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .retryableFailure }
            guard (200..<300).contains(http.statusCode) else { return .retryableFailure }
            guard let payload = try? JSONDecoder().decode(MusicBrainzSearch.self, from: data) else {
                return .retryableFailure
            }
            guard let id = payload.releases.first(where: {
                $0.score >= 90 && matches($0, artist: artist, album: album)
            })?.id else {
                return .notFound
            }
            return .found(id)
        } catch {
            return .retryableFailure
        }
    }

    /// Kept internal so URL encoding stays regression-tested. Lucene quotes and
    /// backslashes are escaped before every non-unreserved byte is percent encoded.
    static func musicBrainzSearchURL(artist: String, album: String) -> URL? {
        let query = "artist:\"\(escapeLucenePhrase(artist))\" AND release:\"\(escapeLucenePhrase(album))\""
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/")!
        components.percentEncodedQuery = "query=\(encoded)&fmt=json&limit=3"
        return components.url
    }

    private static func escapeLucenePhrase(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func cacheKey(artist: String, album: String) -> String {
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artist.isEmpty, !album.isEmpty else { return "" }
        return "\(artist)\u{1F}\(album)".folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
    }

    private static func isNegativeCacheHit(_ key: String) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let expiry = negativeCache[key] else { return false }
        if expiry > Date() { return true }
        negativeCache.removeValue(forKey: key)
        return false
    }

    private static func storeNegativeCacheEntry(_ key: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if negativeCache.count >= 64 {
            negativeCache.removeValue(forKey: negativeCache.min(by: { $0.value < $1.value })?.key ?? key)
        }
        negativeCache[key] = Date().addingTimeInterval(negativeCacheLifetime)
    }

    private static func estimatedCost(of image: NSImage) -> Int {
        let pixels = image.representations.reduce(0) { result, representation in
            result + max(1, representation.pixelsWide) * max(1, representation.pixelsHigh)
        }
        return max(1, pixels * 4)
    }

    /// MusicBrainz search is fuzzy: "DJ X" scores 100 against a record by
    /// "DJ X Ray". The score says how well the words matched, not that this is
    /// the release being played, so the title and artist must also be the same.
    private static func matches(_ release: MusicBrainzSearch.Release, artist: String, album: String) -> Bool {
        guard LyricsManager.normalized(release.title) == LyricsManager.normalized(album) else { return false }
        let wanted = Set(
            artist.components(separatedBy: CharacterSet(charactersIn: ",&;"))
                .map(LyricsManager.normalized)
                .filter { !$0.isEmpty }
                + [LyricsManager.normalized(artist)]
        )
        return release.credits.contains { wanted.contains(LyricsManager.normalized($0)) }
    }

    private struct MusicBrainzSearch: Decodable {
        struct Release: Decodable {
            let id: String
            let score: Int
            let title: String
            let credits: [String]

            private enum CodingKeys: String, CodingKey { case id, score, title, artistCredit = "artist-credit" }
            private struct Credit: Decodable { let name: String }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                id = try c.decode(String.self, forKey: .id)
                score = try c.decode(Int.self, forKey: .score)
                title = try c.decode(String.self, forKey: .title)
                credits = ((try? c.decode([Credit].self, forKey: .artistCredit)) ?? []).map(\.name)
            }
        }
        let releases: [Release]
    }

    // MARK: Permission-safe player probes

    private static func spotifyIsPlayingLocalFile() async -> Bool {
        let script = """
        tell application "Spotify"
            if player state is stopped then return ""
            return id of current track
        end tell
        """
        let identifier = await runString(script, targeting: "com.spotify.client")
        let local = identifier?.hasPrefix("spotify:local:") == true
        MediaPayloadLog.note("localArtwork: Spotify local track = \(local)")
        return local
    }

    private static func spotifyArtwork() async -> NSImage? {
        let script = """
        tell application "Spotify"
            if player state is stopped then return ""
            try
                return artwork url of current track
            on error
                return ""
            end try
        end tell
        """
        guard let value = await runString(script, targeting: "com.spotify.client"),
              !value.isEmpty, let url = URL(string: value) else { return nil }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { return nil }
        return NSImage(data: data)
    }

    private static func appleMusicArtwork() async -> NSImage? {
        let script = """
        tell application "Music"
            if player state is stopped then return ""
            try
                return raw data of artwork 1 of current track
            on error
                return ""
            end try
        end tell
        """
        guard let data = await runData(script, targeting: "com.apple.Music"), !data.isEmpty else {
            return nil
        }
        return NSImage(data: data)
    }

    private static func runString(_ source: String, targeting bundleID: String) async -> String? {
        await withCheckedContinuation { continuation in
            scriptQueue.async {
                guard automationPermissionIsAlreadyGranted(to: bundleID),
                      let script = NSAppleScript(source: source) else {
                    continuation.resume(returning: nil)
                    return
                }
                var error: NSDictionary?
                let value = script.executeAndReturnError(&error).stringValue
                continuation.resume(returning: error == nil ? value : nil)
            }
        }
    }

    private static func runData(_ source: String, targeting bundleID: String) async -> Data? {
        await withCheckedContinuation { continuation in
            scriptQueue.async {
                guard automationPermissionIsAlreadyGranted(to: bundleID),
                      let script = NSAppleScript(source: source) else {
                    continuation.resume(returning: nil)
                    return
                }
                var error: NSDictionary?
                let value = script.executeAndReturnError(&error).data
                continuation.resume(returning: error == nil ? value : nil)
            }
        }
    }

    private static func automationPermissionIsAlreadyGranted(to bundleID: String) -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let descriptor = target.aeDesc else { return false }
        return AEDeterminePermissionToAutomateTarget(
            descriptor,
            typeWildCard,
            typeWildCard,
            false
        ) == noErr
    }
}

private actor MusicBrainzRateLimiter {
    private var nextRequest = Date.distantPast

    func waitForTurn() async throws {
        let now = Date()
        let reserved = max(now, nextRequest)
        nextRequest = reserved.addingTimeInterval(1.05)
        let delay = reserved.timeIntervalSince(now)
        if delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    }
}
