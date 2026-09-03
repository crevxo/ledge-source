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
    static func artwork(forBundleIdentifier bundleID: String?) async -> NSImage? {
        switch bundleID {
        case "com.spotify.client": return await spotifyArtwork()
        case "com.apple.Music", "com.apple.iTunes": return appleMusicArtwork()
        default: return nil
        }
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
