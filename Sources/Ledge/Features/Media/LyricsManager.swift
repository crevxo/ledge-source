import Combine
import Foundation
import SwiftUI

struct TimedLyricLine: Identifiable, Sendable {
    let time: TimeInterval
    let text: String
    var id: String { "\(time)-\(text)" }
}

@MainActor
final class LyricsManager: ObservableObject {
    static let shared = LyricsManager()

    /// Set only by the website renderer, so a still never shows a song's words.
    static var hiddenForRender = false

    @Published private(set) var lines: [TimedLyricLine] = []
    @Published private(set) var plainLyrics = ""
    @Published private(set) var status = "Lyrics have not been loaded."
    @Published private(set) var isLoading = false

    private let defaults: UserDefaults
    @Published var lyricsEnabled: Bool {
        didSet {
            guard oldValue != lyricsEnabled else { return }
            defaults.set(lyricsEnabled, forKey: "media.lyricsEnabled")
            schedule(for: MusicManager.shared.playback)
        }
    }
    private let cacheWriter = DispatchQueue(label: "Ledge.lyrics.cache", qos: .utility)
    private var loadedIdentity = ""
    private var cache: [String: CachedLyrics] = [:]
    private var trackObserver: AnyCancellable?
    private var prefetchTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        lyricsEnabled = defaults.bool(forKey: "media.lyricsEnabled")
        loadCache()
    }

    // One task per track, independent of how many displays show the card.
    func startPrefetching() {
        guard trackObserver == nil else { return }
        trackObserver = MusicManager.shared.$playback
            .removeDuplicates { $0?.trackIdentity == $1?.trackIdentity }
            .sink { [weak self] playback in self?.schedule(for: playback) }
    }

    func schedule(for playback: MediaPlaybackState?) {
        guard lyricsEnabled, !Self.hiddenForRender, let playback, playback.hasContent else {
            prefetchTask?.cancel()
            prefetchTask = nil
            clear(status: lyricsEnabled ? "No track playing." : "Lyrics are off.")
            return
        }
        let identity = playback.trackIdentity
        guard identity != loadedIdentity else { return }
        prefetchTask?.cancel()
        prefetchTask = nil
        loadedIdentity = identity
        lines = []
        plainLyrics = ""
        isLoading = false
        if let cached = cache[identity] {
            apply(cached.result)
            return
        }
        isLoading = true
        status = "Looking up lyrics…"
        prefetchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.load(playback)
        }
    }

    private func load(_ playback: MediaPlaybackState) async {
        let identity = playback.trackIdentity
        defer {
            if !Task.isCancelled, loadedIdentity == identity { isLoading = false }
        }
        do {
            var components = URLComponents(string: "https://lrclib.net/api/get")!
            var items = [
                URLQueryItem(name: "artist_name", value: playback.artist),
                URLQueryItem(name: "track_name", value: playback.title),
            ]
            if playback.duration > 0, let seconds = Int(exactly: playback.duration.rounded()) {
                items.append(URLQueryItem(name: "duration", value: String(seconds)))
            }
            components.queryItems = items
            guard let url = components.url else { throw LyricsError.invalidRequest }
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            request.setValue(AppMetadata.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled, loadedIdentity == identity else { return }
            guard let http = response as? HTTPURLResponse else { throw LyricsError.invalidResponse }
            let result: LyricsResult
            if http.statusCode == 404 {
                // The exact lookup also requires the length to match within a
                // couple of seconds, so a radio edit or a version Spotify cut
                // differently finds nothing. Search by name instead.
                result = try await Self.searchFallback(for: playback)
            } else {
                guard (200..<300).contains(http.statusCode) else { throw LyricsError.server(http.statusCode) }
                result = try JSONDecoder().decode(LyricsResult.self, from: data)
            }
            guard !Task.isCancelled, loadedIdentity == identity else { return }
            cache[identity] = CachedLyrics(result: result, fetchedAt: Date())
            trimCache()
            saveCache()
            apply(result)
        } catch {
            guard !Task.isCancelled, loadedIdentity == identity else { return }
            lines = []
            plainLyrics = ""
            status = (error as? LocalizedError)?.errorDescription ?? "Lyrics could not be loaded."
            // A transient failure must not be remembered as "already loaded",
            // or this track never gets another lookup once the network is back.
            if !Self.isDefinitiveMiss(error) { loadedIdentity = "" }
        }
    }

    /// Searches by title and artist and keeps the synced match whose length is
    /// closest to the playing track. Versions of a song usually share their
    /// opening, so a near match lines up at least until the edits diverge.
    private static func searchFallback(for playback: MediaPlaybackState) async throws -> LyricsResult {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        components.queryItems = [
            URLQueryItem(name: "track_name", value: playback.title),
            URLQueryItem(name: "artist_name", value: playback.artist),
        ]
        guard let url = components.url else { throw LyricsError.invalidRequest }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(AppMetadata.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw LyricsError.server(http.statusCode) }
        let candidates = try JSONDecoder().decode([SearchResult].self, from: data)
        let title = normalized(playback.title)
        let best = candidates
            .filter { $0.syncedLyrics?.isEmpty == false && normalized($0.trackName) == title }
            .min { abs(($0.duration ?? 0) - playback.duration) < abs(($1.duration ?? 0) - playback.duration) }
        guard let best else { throw LyricsError.notFound }
        return LyricsResult(syncedLyrics: best.syncedLyrics, plainLyrics: best.plainLyrics)
    }

    /// "pure fantasy." and "Pure Fantasy" are the same song.
    nonisolated static func normalized(_ title: String) -> String {
        title.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private struct SearchResult: Decodable {
        let trackName: String
        let duration: Double?
        let syncedLyrics: String?
        let plainLyrics: String?
    }

    private static func isDefinitiveMiss(_ error: Error) -> Bool {
        if case LyricsError.notFound = error { return true }
        return false
    }

    // MARK: Cache
    //
    // Kept on disk so replaying a song is instant across launches, and evicted
    // oldest-first (a dictionary has no insertion order to rely on).

    private static let cacheURL = AppSupport.directory
        .appendingPathComponent("Lyrics", isDirectory: true)
        .appendingPathComponent("cache.json")

    private func trimCache() {
        guard cache.count > 128 else { return }
        let oldest = cache.sorted { $0.value.fetchedAt < $1.value.fetchedAt }
            .prefix(cache.count - 128)
            .map(\.key)
        for key in oldest { cache.removeValue(forKey: key) }
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let decoded = try? JSONDecoder().decode([String: CachedLyrics].self, from: data)
        else { return }
        cache = decoded
    }

    private func saveCache() {
        let snapshot = cache
        let url = Self.cacheURL
        cacheWriter.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private func apply(_ result: LyricsResult) {
        plainLyrics = result.plainLyrics ?? ""
        lines = Self.parse(result.syncedLyrics ?? "")
        if !lines.isEmpty {
            status = "Synced by LRCLIB."
        } else if !plainLyrics.isEmpty {
            status = "Unsynced lyrics from LRCLIB."
        } else {
            status = "LRCLIB returned no lyrics for this track."
        }
    }

    private func clear(status: String) {
        loadedIdentity = ""
        isLoading = false
        lines = []
        plainLyrics = ""
        self.status = status
    }

    nonisolated static func parse(_ text: String) -> [TimedLyricLine] {
        let pattern = #"\[(\d{1,3}):([0-5]\d)(?:\.(\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var lines: [TimedLyricLine] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            var rest = line[...]
            var times: [Double] = []
            // LRC can reuse one line at several timestamps, e.g. a chorus.
            while let match = regex.firstMatch(in: line, options: .anchored, range: NSRange(rest.startIndex..., in: line)),
                  let minutes = Range(match.range(at: 1), in: line).flatMap({ Double(line[$0]) }),
                  let seconds = Range(match.range(at: 2), in: line).flatMap({ Double(line[$0]) }),
                  let span = Range(match.range, in: line) {
                let fraction = Range(match.range(at: 3), in: line).flatMap { Double("0." + line[$0]) } ?? 0
                times.append(minutes * 60 + seconds + fraction)
                rest = line[span.upperBound...].drop(while: \.isWhitespace)
            }
            guard !rest.isEmpty else { continue }
            for time in times { lines.append(TimedLyricLine(time: time, text: String(rest))) }
        }
        return lines.sorted { $0.time < $1.time }
    }
}

private struct LyricsResult: Codable {
    let syncedLyrics: String?
    let plainLyrics: String?
}

private struct CachedLyrics: Codable {
    let result: LyricsResult
    let fetchedAt: Date
}

private enum LyricsError: LocalizedError {
    case invalidRequest, invalidResponse, notFound, server(Int)
    var errorDescription: String? {
        switch self {
        case .invalidRequest: return "The lyrics request could not be created."
        case .invalidResponse: return "The lyrics service returned an invalid response."
        case .notFound: return "No verified lyrics were found for this track."
        case .server(let status): return "The lyrics service returned HTTP \(status)."
        }
    }
}

struct SyncedLyricsView: View {
    let playback: MediaPlaybackState
    @ObservedObject private var manager = LyricsManager.shared

    var body: some View {
        VStack(spacing: 4) {
            if !manager.lines.isEmpty {
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    let elapsed = playback.extrapolatedElapsed(at: context.date)
                    // `lines` can empty out between a track-change mutation and
                    // the re-render that removes this view, so never index blind.
                    let index = manager.lines.lastIndex(where: { $0.time <= elapsed }) ?? 0
                    Text(manager.lines.indices.contains(index) ? manager.lines[index].text : "")
                        .font(.system(size: 13, weight: .semibold))
                        .multilineTextAlignment(.center)
                        // Never truncate a lyric. Three lines of room, and the
                        // text shrinks to fit rather than losing words — a
                        // clipped line is worse than a slightly smaller one.
                        .lineLimit(3)
                        .minimumScaleFactor(0.62)
                        .frame(maxWidth: .infinity)
                }
            } else if manager.isLoading {
                ProgressView().controlSize(.small)
            }
        }
        // A fixed slot, so the card does not jump as lines change length.
        .frame(maxWidth: .infinity)
        .frame(height: manager.isLoading || !manager.lines.isEmpty ? 42 : 0)
    }
}
