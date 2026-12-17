import AVFoundation
import AppKit

/// Reads artwork out of the audio file on disk.
///
/// Spotify shows a cover for local files but publishes it nowhere: MediaRemote
/// carries no image and `artwork url of current track` is `missing value`. The
/// picture it is drawing comes from the file's own tags, and those are readable
/// — the track just has to be found first, which Spotlight does by title.
///
/// This is tried before any network lookup. It is offline, exact rather than a
/// guess at the right release, and usually a far larger image than a cover
/// database returns.
enum MediaLocalFileArtwork {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 32
        cache.totalCostLimit = 48 * 1_024 * 1_024
        return cache
    }()
    /// Short-lived misses avoid a Spotlight query on every payload without
    /// treating denied folder access or a new file as a permanent absence.
    private static let missLock = NSLock()
    private static var misses: [String: Date] = [:]
    private static let missLifetime: TimeInterval = 60

    static func artwork(title: String, artist: String) async -> NSImage? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let key = "\(title)\u{1F}\(artist)" as NSString

        if let cached = cache.object(forKey: key) { return cached }
        if hasMissed(key as String) { return nil }

        var match = await locate(title: title, artist: artist)
        if match == nil, !Task.isCancelled {
            for folder in await grantedFolders {
                guard let root = FileManager.default.urls(for: folder.directory, in: .userDomainMask).first else { continue }
                match = await directMatch(in: root, title: title, artist: artist)
                if match != nil || Task.isCancelled { break }
            }
        }
        guard !Task.isCancelled else { return nil }
        guard let url = match else {
            MediaPayloadLog.note("localArtwork: no local match for title=\"\(title)\" artist=\"\(artist)\"")
            recordMiss(key as String)
            return nil
        }
        guard let image = await embeddedArtwork(in: url) else {
            MediaPayloadLog.note("localArtwork: found \(url.path) but no readable artwork (check file access permission)")
            recordMiss(key as String)
            return nil
        }
        MediaPayloadLog.note("localArtwork: \(url.lastPathComponent) -> \(Int(image.size.width))x\(Int(image.size.height))")
        cache.setObject(image, forKey: key, cost: cost(of: image))
        return image
    }

    private static func hasMissed(_ key: String) -> Bool {
        missLock.lock()
        defer { missLock.unlock() }
        guard let expiry = misses[key] else { return false }
        if expiry > Date() { return true }
        misses.removeValue(forKey: key)
        return false
    }

    private static func recordMiss(_ key: String) {
        missLock.lock()
        defer { missLock.unlock() }
        if misses.count >= 256 {
            misses.removeValue(forKey: misses.min(by: { $0.value < $1.value })?.key ?? key)
        }
        misses[key] = Date().addingTimeInterval(missLifetime)
    }

    // MARK: Permission

    enum Folder: String, CaseIterable {
        case music = "Music"
        case downloads = "Downloads"

        var directory: FileManager.SearchPathDirectory {
            self == .music ? .musicDirectory : .downloadsDirectory
        }
    }

    @MainActor private static var grantedFolders = Set<Folder>()
    @MainActor private static var checkedDownloads = false

    @MainActor static func requestDownloadsOnce() async -> Bool {
        guard !checkedDownloads else { return false }
        let allowed = await requestAccess(to: .downloads)
        MediaPayloadLog.note("localArtwork: Downloads readable = \(allowed)")
        return allowed
    }

    /// Open the directory without enumerating its contents.
    @MainActor
    static func requestAccess(to folder: Folder) async -> Bool {
        if folder == .downloads { checkedDownloads = true }
        let granted = await Task.detached(priority: .userInitiated) {
            guard let url = FileManager.default.urls(for: folder.directory, in: .userDomainMask).first,
                  let directory = opendir(url.path) else { return false }
            closedir(directory)
            clearMisses()
            return true
        }.value
        if granted { grantedFolders.insert(folder) }
        else { grantedFolders.remove(folder) }
        return granted
    }

    private static func clearMisses() {
        missLock.lock()
        defer { missLock.unlock() }
        misses.removeAll()
    }

    // MARK: Finding the file

    /// Spotlight can keep hiding a newly granted folder until the app
    /// relaunches. Limit the fallback to audio files with a plausible name
    /// and verify the embedded tags before accepting any cover.
    static func directMatch(in root: URL, title: String, artist: String) async -> URL? {
        let expected = LyricsManager.normalized(title)
        guard !expected.isEmpty else { return nil }
        let candidates = matchingFiles(in: root, title: title)
        for url in candidates {
            guard !Task.isCancelled else { return nil }
            let asset = AVURLAsset(url: url)
            guard let metadata = try? await asset.load(.commonMetadata) else { continue }
            if let tag = metadata.first(where: { $0.commonKey == .commonKeyTitle }),
               let value = try? await tag.load(.stringValue),
               LyricsManager.normalized(value) != expected { continue }
            if !artist.isEmpty {
                guard let tag = metadata.first(where: { $0.commonKey == .commonKeyArtist }),
                      let value = try? await tag.load(.stringValue),
                      LyricsManager.normalized(value) == LyricsManager.normalized(artist) else { continue }
            }
            return url
        }
        return nil
    }

    static func matchingFiles(in root: URL, title: String) -> [URL] {
        let normalizedTitle = LyricsManager.normalized(title)
        guard !normalizedTitle.isEmpty else { return [] }
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let formats: Set<String> = ["mp3", "m4a", "flac", "aif", "aiff", "wav", "alac", "aac"]
        var candidates: [URL] = []
        for case let url as URL in files.prefix(15000) {
            if Task.isCancelled { break }
            guard formats.contains(url.pathExtension.lowercased()) else { continue }
            let name = LyricsManager.normalized(url.deletingPathExtension().lastPathComponent)
            guard name == normalizedTitle || name.hasSuffix(" " + normalizedTitle),
                  (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { continue }
            candidates.append(url)
            if candidates.count == 12 { break }
        }
        return candidates
    }

    /// Spotlight is asked for the title tag and the file name together — a
    /// download often carries one and not the other.
    ///
    /// This uses `NSMetadataQuery` rather than the lower-level `MDQuery`.
    /// `MDQuery` needs a run loop on the calling thread and returns zero
    /// results without one, silently, which reads exactly like "the file is not
    /// on this Mac". `NSMetadataQuery` gathers on its own threads and reports
    /// back here, so it is safe to run from the main actor without blocking.
    @MainActor
    private static func locate(title: String, artist: String) async -> URL? {
        let query = NSMetadataQuery()
        query.predicate = NSPredicate(
            format: "(kMDItemContentTypeTree ==[c] %@) AND ((kMDItemTitle ==[cd] %@) OR (kMDItemFSName BEGINSWITH[cd] %@))",
            "public.audio", title, title
        )
        query.searchScopes = [NSMetadataQueryLocalComputerScope]
        query.operationQueue = .main

        let items = await withCheckedContinuation { (continuation: CheckedContinuation<[NSMetadataItem], Never>) in
            let state = QueryState()
            state.finish = { results in
                guard !state.finished else { return }
                state.finished = true
                state.finish = nil
                if let observer = state.observer { NotificationCenter.default.removeObserver(observer) }
                query.stop()
                continuation.resume(returning: results)
            }
            state.observer = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main
            ) { notification in
                // The notification carries the query, so the closure does not
                // have to capture it across an isolation boundary.
                MainActor.assumeIsolated {
                    guard let finished = notification.object as? NSMetadataQuery else {
                        state.finish?([])
                        return
                    }
                    state.finish?((0..<finished.resultCount).compactMap {
                        finished.result(at: $0) as? NSMetadataItem
                    })
                }
            }
            // Spotlight normally answers in milliseconds. This only exists so a
            // wedged index cannot leave the lookup suspended forever.
            Task { @MainActor [state] in
                try? await Task.sleep(for: .seconds(4))
                state.finish?([])
            }
            query.start()
        }
        return pick(from: items, artist: artist)
    }

    @MainActor
    private final class QueryState {
        var finished = false
        var observer: NSObjectProtocol?
        var finish: (([NSMetadataItem]) -> Void)?
    }

    /// When several files match, the artist tag picks between them.
    private static func pick(from items: [NSMetadataItem], artist: String) -> URL? {
        for item in items {
            guard let path = item.value(forAttribute: NSMetadataItemPathKey as String) as? String else { continue }
            let url = URL(fileURLWithPath: path)
            guard !artist.isEmpty else { return url }
            let authors = (item.value(forAttribute: NSMetadataItemAuthorsKey as String) as? [String]) ?? []
            if authors.contains(where: {
                $0.compare(artist, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                return url
            }
        }
        // Same-title files by a different artist are not evidence of this
        // track's cover. An empty result is better than confidently wrong art.
        return nil
    }

    // MARK: Reading the tag

    private static func embeddedArtwork(in url: URL) async -> NSImage? {
        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
        for item in metadata where item.commonKey == .commonKeyArtwork {
            if let data = try? await item.load(.dataValue), let image = NSImage(data: data) {
                return image
            }
        }
        return nil
    }

    private static func cost(of image: NSImage) -> Int {
        let pixels = image.representations.reduce(0) { result, representation in
            result + max(1, representation.pixelsWide) * max(1, representation.pixelsHigh)
        }
        return max(1, pixels * 4)
    }
}
