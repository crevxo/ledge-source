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

    @AppStorage("media.lyricsEnabled") var lyricsEnabled = false
    private var loadedIdentity = ""
    private var cache: [String: CachedLyrics] = [:]
    private var trackObserver: AnyCancellable?
    private var prefetchTask: Task<Void, Never>?

    private init() { loadCache() }

    /// Fetches as soon as the track changes rather than when the media card
    /// happens to appear. Opening the notch mid-song used to start the lookup
    /// from scratch, which is the whole of the perceived delay.
    func startPrefetching() {
        guard trackObserver == nil else { return }
        trackObserver = MusicManager.shared.$playback
            .map { $0?.trackIdentity ?? "" }
            .removeDuplicates()
            .debounce(for: .milliseconds(350), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.prefetchTask?.cancel()
                self?.prefetchTask = Task { @MainActor [weak self] in
                    await self?.load(for: MusicManager.shared.playback)
                }
            }
    }

    func load(for playback: MediaPlaybackState?) async {
        guard lyricsEnabled, let playback, playback.hasContent else {
            clear(status: "Lyrics are off.")
            return
        }
        let identity = playback.trackIdentity
        guard identity != loadedIdentity else { return }
        loadedIdentity = identity
        isLoading = false
        lines = []
        plainLyrics = ""
        if let cached = cache[identity] {
            apply(cached.result)
            return
        }

        isLoading = true
        status = "Looking up lyrics…"
        defer {
            // An older request must not clear the loading state of the track
            // that replaced it while the network operation was in flight.
            if loadedIdentity == identity { isLoading = false }
        }
        do {
            var components = URLComponents(string: "https://lrclib.net/api/get")!
            var items = [
                URLQueryItem(name: "artist_name", value: playback.artist),
                URLQueryItem(name: "track_name", value: playback.title),
            ]
            if playback.duration > 0 {
                items.append(URLQueryItem(name: "duration", value: String(Int(playback.duration.rounded()))))
            }
            components.queryItems = items
            guard let url = components.url else { throw LyricsError.invalidRequest }
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            request.setValue(AppMetadata.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled, loadedIdentity == identity,
                  MusicManager.shared.playback?.trackIdentity == identity else { return }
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
            guard loadedIdentity == identity,
                  MusicManager.shared.playback?.trackIdentity == identity else { return }
            cache[identity] = CachedLyrics(result: result, fetchedAt: Date())
            trimCache()
            saveCache()
            apply(result)
        } catch {
            // A newer track superseded this lookup (SwiftUI cancels the old
            // `.task`); leave the UI to the request that replaced it.
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                if loadedIdentity == identity { loadedIdentity = "" }
                return
            }
            guard loadedIdentity == identity,
                  MusicManager.shared.playback?.trackIdentity == identity else { return }
            lines = []
            plainLyrics = ""
            status = (error as? LocalizedError)?.errorDescription ?? "Lyrics could not be loaded."
            // A transient failure must not be remembered as "already loaded",
            // or this track never gets another lookup once the network is back.
            if !Self.isDefinitiveMiss(error) { loadedIdentity = "" }
        }
    }

    /// A 404 is the service's real answer for this track; anything else
    /// (timeout, offline, 5xx) is worth retrying.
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
        Task.detached(priority: .utility) {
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
        let pattern = #"\[(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?\]\s*(.*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = String(raw)
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = regex.firstMatch(in: line, range: range), match.numberOfRanges == 5,
                  let minuteRange = Range(match.range(at: 1), in: line),
                  let secondRange = Range(match.range(at: 2), in: line),
                  let textRange = Range(match.range(at: 4), in: line),
                  let minutes = Double(line[minuteRange]),
                  let seconds = Double(line[secondRange]) else { return nil }
            var fraction = 0.0
            if let fractionRange = Range(match.range(at: 3), in: line) {
                let rawFraction = String(line[fractionRange])
                fraction = (Double(rawFraction) ?? 0) / pow(10, Double(rawFraction.count))
            }
            let content = String(line[textRange]).trimmingCharacters(in: .whitespaces)
            guard !content.isEmpty else { return nil }
            return TimedLyricLine(time: minutes * 60 + seconds + fraction, text: content)
        }.sorted { $0.time < $1.time }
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
