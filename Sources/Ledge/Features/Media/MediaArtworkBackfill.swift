import AppKit

/// Asks the playing app for artwork when MediaRemote does not supply any.
///
/// MediaRemote carries artwork for ordinary streamed tracks, but not for every
/// item — a local file added to a Spotify library arrives with title, artist
/// and album and no image at all. The player itself still knows, so this asks
/// it directly. Used only to top up a payload that is otherwise good; the
/// script fallback in `MediaScriptControllers` is for when the adapter is dead.
@MainActor
enum MediaArtworkBackfill {
    /// Tries the player first — it is instant and offline — then the release
    /// databases, which only run when the user has enabled the lookup.
    static func artwork(for state: MediaPlaybackState) async -> NSImage? {
        if let local = await playerArtwork(forBundleIdentifier: state.bundleIdentifier) {
            return local
        }
        guard UserDefaults.standard.bool(forKey: "media.remoteArtwork") else { return nil }
        return await remoteArtwork(artist: state.artist, album: state.album)
    }

    private static func playerArtwork(forBundleIdentifier bundleID: String?) async -> NSImage? {
        switch bundleID {
        case "com.spotify.client": return await spotifyArtwork()
        case "com.apple.Music", "com.apple.iTunes": return appleMusicArtwork()
        default: return nil
        }
    }

    // MARK: Release databases
    //
    // Spotify keeps artwork for local files to itself: it renders the cover in
    // its own window but publishes it neither to MediaRemote nor through
    // `artwork url`. Looking the release up by artist and album is the only
    // remaining route.

    /// Negative results are cached too, so an album nobody has art for is not
    /// looked up again on every play.
    private static var cache: [String: NSImage?] = [:]

    private static func remoteArtwork(artist: String, album: String) async -> NSImage? {
        let key = "\(artist)|\(album)".lowercased()
        if let cached = cache[key] { return cached }
        guard !artist.isEmpty, !album.isEmpty else { return nil }

        let image = await fetchRemoteArtwork(artist: artist, album: album)
        if cache.count > 128 { cache.removeAll() }
        cache[key] = image
        return image
    }

    private static func fetchRemoteArtwork(artist: String, album: String) async -> NSImage? {
        guard let mbid = await releaseIdentifier(artist: artist, album: album) else { return nil }
        // Cover Art Archive redirects to the image host.
        guard let url = URL(string: "https://coverartarchive.org/release/\(mbid)/front-500") else { return nil }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { return nil }
        return NSImage(data: data)
    }

    private static func releaseIdentifier(artist: String, album: String) async -> String? {
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/")!
        components.queryItems = [
            URLQueryItem(name: "query", value: "artist:\"\(artist)\" AND release:\"\(album)\""),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "3"),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        // MusicBrainz requires an identifying User-Agent and blocks generic ones.
        request.setValue("Ledge/1.1 ( https://github.com/crevxo/ledge )",
                         forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let payload = try? JSONDecoder().decode(MusicBrainzSearch.self, from: data)
        else { return nil }
        // Only a confident match: a loose one puts the wrong cover on the track.
        return payload.releases.first(where: { $0.score >= 90 })?.id
    }

    private struct MusicBrainzSearch: Decodable {
        struct Release: Decodable {
            let id: String
            let score: Int
        }
        let releases: [Release]
    }

    /// Spotify exposes a URL rather than the bytes.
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
        guard let value = run(script), !value.isEmpty, let url = URL(string: value) else { return nil }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return NSImage(data: data)
    }

    /// Music hands back the raw bytes, so this stays on the main thread.
    private static func appleMusicArtwork() -> NSImage? {
        let script = """
        tell application "Music"
            if player state is stopped then return ""
            try
                set d to raw data of artwork 1 of current track
                return d
            on error
                return ""
            end try
        end tell
        """
        guard let descriptor = runDescriptor(script) else { return nil }
        guard let data = descriptor.data as Data?, !data.isEmpty else { return nil }
        return NSImage(data: data)
    }

    private static func run(_ source: String) -> String? {
        runDescriptor(source)?.stringValue
    }

    private static func runDescriptor(_ source: String) -> NSAppleEventDescriptor? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        // A denied Automation prompt lands here; treat it as "no artwork"
        // rather than surfacing an error the user cannot act on mid-track.
        guard error == nil else { return nil }
        return result
    }
}
