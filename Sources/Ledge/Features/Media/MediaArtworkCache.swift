import AppKit

/// Covers Ledge has already seen, so a track change
/// can show the right cover the moment the new title arrives, before the
/// player sends its artwork.
///
/// Two keys per cover: the exact track, and its album. Most skips stay on the
/// same album, and every track on an album shares a cover.
final class MediaArtworkCache: @unchecked Sendable {
    static let shared = MediaArtworkCache()

    private let byTrack: NSCache<NSString, NSImage>
    private let byAlbum: NSCache<NSString, NSImage>

    init(limit: Int = 40) {
        byTrack = NSCache()
        byTrack.countLimit = limit
        byAlbum = NSCache()
        byAlbum.countLimit = limit
    }

    func store(_ image: NSImage, title: String, artist: String, album: String) {
        if let key = Self.trackKey(title: title, artist: artist, album: album) {
            byTrack.setObject(image, forKey: key as NSString)
        }
        if let key = Self.albumKey(artist: artist, album: album) {
            byAlbum.setObject(image, forKey: key as NSString)
        }
    }

    func image(title: String, artist: String, album: String) -> NSImage? {
        if let key = Self.trackKey(title: title, artist: artist, album: album),
           let image = byTrack.object(forKey: key as NSString) {
            return image
        }
        if let key = Self.albumKey(artist: artist, album: album) {
            return byAlbum.object(forKey: key as NSString)
        }
        return nil
    }

    func removeAll() {
        byTrack.removeAllObjects()
        byAlbum.removeAllObjects()
    }

    // MARK: Keys

    static func trackKey(title: String, artist: String, album: String) -> String? {
        let parts = [title, artist, album].map(normalize)
        guard !parts[0].isEmpty else { return nil }
        return parts.joined(separator: "\u{1F}")
    }

    /// Nil when the album can't identify a cover on its own: no album, or a
    /// single whose "album" is just the title.
    static func albumKey(artist: String, album: String) -> String? {
        let a = normalize(artist), b = normalize(album)
        guard !a.isEmpty, !b.isEmpty else { return nil }
        return a + "\u{1F}" + b
    }

    private static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
