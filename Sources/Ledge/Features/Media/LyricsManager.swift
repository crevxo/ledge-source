import Combine
import Darwin
import Translation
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

    @Published private(set) var lines: [TimedLyricLine] = [] {
        didSet { prepareTranslation() }
    }
    private var translationLookup: Task<Void, Never>?
    private var track: MediaPlaybackState?
    @Published private(set) var translationJob: LyricTranslationJob?
    @Published private(set) var translations: [String: String] = [:]
    @Published private(set) var missingLanguages: LyricTranslationJob?
    @Published private(set) var translationFailed = false
    @Published private(set) var bilingual = false
    @Published var translationMode: LyricTranslationMode {
        didSet {
            defaults.set(translationMode.rawValue, forKey: "media.translationMode")
            if oldValue == .off || translationMode == .off { prepareTranslation() }
            else { bilingual = translationMode == .sideBySide && !translations.isEmpty }
        }
    }
    @Published var translationTarget: String {
        didSet {
            defaults.set(translationTarget, forKey: "media.translationTarget")
            prepareTranslation()
        }
    }

    func prepareTranslation() {
        translationLookup?.cancel()
        translationLookup = nil
        if missingLanguages != nil { missingLanguages = nil }
        if translationFailed { translationFailed = false }
        if translationJob != nil { translationJob = nil }
        if translationMode != .off, !lines.isEmpty, let saved = cache[loadedIdentity]?.translation,
           saved.target == translationTarget, !saved.lines.isEmpty {
            translations = saved.lines
            let wide = translationMode == .sideBySide
            if bilingual != wide { bilingual = wide }
            return
        }
        if !translations.isEmpty { translations = [:] }
        if bilingual { bilingual = false }
        guard #available(macOS 15, *), translationMode != .off else { return }
        guard let track, !lines.isEmpty else { return }
        let originals = lines, targetID = translationTarget
        translationLookup = Task { [weak self] in
            guard !Task.isCancelled,
                  var job = await Self.detectLanguage(in: originals, target: targetID),
                  !Task.isCancelled else { return }
            let existing = try? await Self.findTranslation(for: track, lines: originals, target: job.target)
            guard !Task.isCancelled else { return }
            if let existing {
                self?.applyTranslation(existing)
                return
            }
            if job.needsNativeScript {
                let native = try? await Self.findNativeScript(title: track.title, artist: track.artist, duration: track.duration, lines: originals, source: job.source)
                guard !Task.isCancelled else { return }
                guard let native, let resolved = LyricTranslationJob(lines: originals, target: job.target, nativeByID: native) else {
                    self?.translationFailed = true
                    return
                }
                job = resolved
            }
            let source = Locale.Language(identifier: job.source)
            let target = Locale.Language(identifier: job.target)
            var status = await LanguageAvailability().status(from: source, to: target)
            var installedSession: TranslationSession?
            // The app and the system can prefer different translation models.
            // Use the same strategy for checking availability and translating.
            if #available(macOS 26.4, *) {
                for strategy in [TranslationSession.Strategy.highFidelity, .lowLatency] {
                    let availability = LanguageAvailability(preferredStrategy: strategy)
                    guard await availability.status(from: source, to: target) == .installed else { continue }
                    installedSession = TranslationSession(installedSource: source, target: target,
                                                          preferredStrategy: strategy)
                    status = .installed
                    break
                }
            }
            guard !Task.isCancelled else { return }
            // Never ask for a language download from a transient notch panel.
            if status == .installed {
                if #available(macOS 26, *) {
                    let session = installedSession ?? TranslationSession(installedSource: source, target: target)
                    let result = try? await job.translate(using: session)
                    guard !Task.isCancelled else { return }
                    self?.applyTranslation(job.translatedLines(originals, result: result ?? [:]))
                } else {
                    self?.translationJob = job
                }
            } else if status == .supported {
                self?.missingLanguages = job
            } else {
                self?.translationFailed = true
            }
        }
    }

    func finishTranslation(_ id: UUID, result: [String: String]) {
        guard let job = translationJob, job.id == id else { return }
        translationJob = nil
        applyTranslation(job.translatedLines(lines, result: result))
    }

    private func applyTranslation(_ result: [String: String]) {
        if !result.isEmpty, cache[loadedIdentity] != nil {
            cache[loadedIdentity]?.translation = CachedTranslation(target: translationTarget, lines: result)
            saveCache()
        }
        translationFailed = result.isEmpty
        translations = result
        bilingual = translationMode == .sideBySide && !result.isEmpty
    }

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

    init(defaults: UserDefaults = .standard, cacheURL: URL? = nil) {
        self.cacheURL = cacheURL ?? AppSupport.directory
            .appendingPathComponent("Lyrics", isDirectory: true)
            .appendingPathComponent("cache.json")
        self.defaults = defaults
        translationMode = LyricTranslationMode(rawValue: defaults.string(forKey: "media.translationMode") ?? "") ?? .off
        translationTarget = defaults.string(forKey: "media.translationTarget") ?? "en"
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
        track = playback
        loadedIdentity = identity
        if let cached = cache[identity], cached.isFresh(at: Date()) {
            if isLoading { isLoading = false }
            apply(cached.result)
            return
        }
        lines = []
        plainLyrics = ""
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
            remember(result, for: identity)
            apply(result)
        } catch {
            guard !Task.isCancelled, loadedIdentity == identity else { return }
            lines = []
            plainLyrics = ""
            status = (error as? LocalizedError)?.errorDescription ?? "Lyrics could not be loaded."
            // A transient failure must not be remembered as "already loaded",
            // or this track never gets another lookup once the network is back.
            if Self.isDefinitiveMiss(error) {
                remember(LyricsResult(syncedLyrics: nil, plainLyrics: nil), for: identity)
            } else {
                loadedIdentity = ""
            }
        }
    }

    /// Searches by title and artist and keeps the synced match whose length is
    /// closest to the playing track. Versions of a song usually share their
    /// opening, so a near match lines up at least until the edits diverge.
    private static func searchFallback(for playback: MediaPlaybackState) async throws -> LyricsResult {
        let candidates = try await search(title: playback.title, artist: playback.artist)
        let title = normalized(playback.title)
        let best = candidates
            .filter { $0.syncedLyrics?.isEmpty == false && normalized($0.trackName) == title }
            .min { abs(($0.duration ?? 0) - playback.duration) < abs(($1.duration ?? 0) - playback.duration) }
        guard let best else { throw LyricsError.notFound }
        return LyricsResult(syncedLyrics: best.syncedLyrics, plainLyrics: best.plainLyrics)
    }

    nonisolated private static func search(title: String, artist: String) async throws -> [SearchResult] {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        components.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
        ]
        guard let url = components.url else { throw LyricsError.invalidRequest }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(AppMetadata.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LyricsError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw LyricsError.server(http.statusCode) }
        return try JSONDecoder().decode([SearchResult].self, from: data)
    }

    // Keep tokenization and language recognition off the playback UI thread.
    nonisolated private static func detectLanguage(in lines: [TimedLyricLine], target: String) async -> LyricTranslationJob? {
        LyricTranslationJob(lines: lines, target: target)
    }

    nonisolated static func findNativeScript(title: String, artist: String, duration: Double,
                                              lines: [TimedLyricLine], source: String) async throws -> [String: String]? {
        guard !artist.isEmpty, !Task.isCancelled else { return nil }
        let candidates = try await search(title: title, artist: artist)
        let artistKey = normalized(artist), titleKey = normalized(title)
        var best: [String: String] = [:]
        var seen = Set<String>()
        for candidate in candidates {
            try Task.checkCancellation()
            guard normalized(candidate.artistName ?? "") == artistKey,
                  normalized(candidate.trackName) == titleKey,
                  duration <= 0 || abs((candidate.duration ?? 0) - duration) <= 3,
                  let text = candidate.syncedLyrics, seen.insert(text).inserted,
                  text.unicodeScalars.contains(where: { $0.value >= 0x370 && CharacterSet.letters.contains($0) })
            else { continue }
            let aligned = LyricTranslationJob.align(lines, with: parse(text), target: source)
            if aligned.count > best.count { best = aligned }
            if best.count == lines.count { break }
        }
        return best.isEmpty ? nil : best
    }

    static func findTranslation(for playback: MediaPlaybackState, lines: [TimedLyricLine],
                                target: String) async throws -> [String: String]? {
        guard !playback.artist.isEmpty, let code = Locale.Language(identifier: target).languageCode?.identifier,
              let language = Locale(identifier: "en").localizedString(forLanguageCode: code) else { return nil }
        let title = playback.title + " " + language
        let candidates = try await search(title: title, artist: playback.artist)
        return matchTranslation(in: candidates, for: playback, lines: lines, target: target, language: language)
    }

    /// Only versions labelled as a translation count: "Idol (English Version)"
    /// is a different recording, with its own words and timing.
    static func matchTranslation(in candidates: [SearchResult], for playback: MediaPlaybackState,
                                 lines: [TimedLyricLine], target: String, language: String) -> [String: String]? {
        let title = playback.title + " " + language
        let allowed = Set([" translation", " translated", " lyrics translation"].map { normalized(title + $0) })
        var best: [String: String] = [:]
        for candidate in candidates {
            guard normalized(candidate.artistName ?? "") == normalized(playback.artist),
                  allowed.contains(normalized(candidate.trackName)),
                  let text = candidate.syncedLyrics, let duration = candidate.duration,
                  playback.duration <= 0 || abs(duration - playback.duration) <= 3 else { continue }
            let aligned = LyricTranslationJob.align(lines, with: parse(text), target: target)
            if aligned.count > best.count { best = aligned }
        }
        return best.isEmpty ? nil : best
    }

    /// "pure fantasy." and "Pure Fantasy" are the same song.
    nonisolated static func normalized(_ title: String) -> String {
        title.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    struct SearchResult: Decodable {
        let artistName: String?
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

    private let cacheURL: URL
    private let cacheLimit = 512
    // Parse a song on first use, never the whole library at startup.
    private var parsed: [String: [TimedLyricLine]] = [:]

    @Published private(set) var cacheBytes: Int64 = 0
    @Published private(set) var isClearingCache = false
    @Published private(set) var cacheClearFailed = false
    private(set) var unreadableCache = false
    var cachedSongCount: Int { cache.count }
    var canClearCache: Bool { !isClearingCache && (!cache.isEmpty || cacheClearFailed || unreadableCache) }

    func clearCache() async {
        guard !isClearingCache else { return }
        isClearingCache = true
        defer { isClearingCache = false }
        cacheClearFailed = false

        // Keep the current song on screen. A lookup already in flight must
        // not write the old entry back after deletion.
        if isLoading {
            prefetchTask?.cancel()
            prefetchTask = nil
            clear(status: "Lyrics cache cleared.")
        }
        cache.removeAll()
        parsed.removeAll()
        let url = cacheURL
        // Serialize deletion behind pending writes. New track lookups can
        // safely enqueue fresh saves after this one.
        cacheClearFailed = await withCheckedContinuation { continuation in
            cacheWriter.async {
                // Only remove a file. Never recursively delete a directory
                // if a damaged cache path points at one.
                let failed = unlink(url.path) != 0 && errno != ENOENT
                continuation.resume(returning: failed)
            }
        }
        if !cacheClearFailed {
            unreadableCache = false
            cacheBytes = 0
        }
    }

    private func remember(_ result: LyricsResult, for identity: String) {
        parsed[identity] = nil
        unreadableCache = false
        cache[identity] = CachedLyrics(result: result, fetchedAt: Date())
        if cache.count > cacheLimit {
            let oldest = cache.sorted { $0.value.fetchedAt < $1.value.fetchedAt }
                .prefix(cache.count - cacheLimit).map(\.key)
            for key in oldest {
                cache.removeValue(forKey: key)
                parsed.removeValue(forKey: key)
            }
        }
        saveCache()
    }

    private func loadCache() {
        guard FileManager.default.fileExists(atPath: cacheURL.path) else { return }
        do {
            let data = try Data(contentsOf: cacheURL)
            cacheBytes = Int64(data.count)
            cache = try JSONDecoder().decode([String: CachedLyrics].self, from: data)
        } catch {
            unreadableCache = true
        }
    }

    private func saveCache() {
        let snapshot = cache
        let url = cacheURL
        cacheWriter.async { [weak self] in
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? data.write(to: url, options: .atomic)) != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.cacheBytes = Int64(data.count) }
        }
    }

    private func apply(_ result: LyricsResult) {
        plainLyrics = result.plainLyrics ?? ""
        if let ready = parsed[loadedIdentity] {
            lines = ready
        } else {
            let timed = Self.parse(result.syncedLyrics ?? "")
            parsed[loadedIdentity] = timed
            lines = timed
        }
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
        track = nil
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

struct LyricsResult: Codable {
    let syncedLyrics: String?
    let plainLyrics: String?
}

struct CachedLyrics: Codable {
    let result: LyricsResult
    let fetchedAt: Date
    var translation: CachedTranslation?

    // Recheck missing or plain-only lyrics in case someone adds timestamps.
    func isFresh(at now: Date) -> Bool {
        result.syncedLyrics?.isEmpty == false || now.timeIntervalSince(fetchedAt) < 86_400
    }
}

struct CachedTranslation: Codable {
    let target: String
    let lines: [String: String]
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
