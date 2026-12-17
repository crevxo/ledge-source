import XCTest
import Combine
@testable import Ledge

final class LyricsCacheTests: XCTestCase {
    func testOnlyUnsyncedResultsExpireAfterOneDay() {
        let date = Date()
        for plain in [nil, "Plain lyrics"] {
            let entry = CachedLyrics(result: LyricsResult(syncedLyrics: nil, plainLyrics: plain), fetchedAt: date)
            XCTAssertTrue(entry.isFresh(at: date.addingTimeInterval(86399)))
            XCTAssertFalse(entry.isFresh(at: date.addingTimeInterval(86400)))
        }
        let timed = CachedLyrics(result: LyricsResult(syncedLyrics: "[00:01]Line", plainLyrics: nil), fetchedAt: date)
        XCTAssertTrue(timed.isFresh(at: date.addingTimeInterval(86400)))
    }

    @MainActor
    func testClearPreservesCurrentLyricsAndPreferencesButRemovesSavedEntries() async throws {
        let name = UUID().uuidString
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            try? FileManager.default.removeItem(at: url)
            defaults.removePersistentDomain(forName: name)
        }
        defaults.set(true, forKey: "media.lyricsEnabled")
        defaults.set("translatedOnly", forKey: "media.translationMode")
        let song = MediaPlaybackState(title: "Song", artist: "Artist", album: "Album")
        let line = TimedLyricLine(time: 1, text: "Una mañana")
        let entry = CachedLyrics(result: LyricsResult(syncedLyrics: "[00:01]Una mañana", plainLyrics: nil),
            fetchedAt: Date(), translation: CachedTranslation(target: "en", lines: [line.id: "One morning"]))
        try JSONEncoder().encode([song.trackIdentity: entry]).write(to: url)
        let manager = LyricsManager(defaults: defaults, cacheURL: url)
        manager.schedule(for: song)
        XCTAssertEqual(manager.cachedSongCount, 1)
        XCTAssertEqual(manager.cacheBytes, Int64(try Data(contentsOf: url).count))
        await manager.clearCache()
        XCTAssertFalse(manager.cacheClearFailed)
        XCTAssertEqual(manager.cachedSongCount, 0)
        XCTAssertEqual(manager.cacheBytes, 0)
        XCTAssertEqual(manager.lines.first?.text, line.text)
        XCTAssertEqual(manager.translations[line.id], "One morning")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let reopened = LyricsManager(defaults: defaults, cacheURL: url)
        XCTAssertEqual(reopened.cachedSongCount, 0)
        XCTAssertTrue(reopened.lyricsEnabled)
        XCTAssertEqual(reopened.translationMode, .translatedOnly)
        manager.schedule(for: nil)
        manager.schedule(for: song)
        XCTAssertTrue(manager.isLoading)
        XCTAssertTrue(manager.lines.isEmpty)
        await manager.clearCache()
        XCTAssertFalse(manager.isLoading)
        XCTAssertFalse(manager.cacheClearFailed)
    }

    @MainActor
    func testUnreadableCacheCanBeCleared() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("invalid json".utf8).write(to: url)
        let manager = LyricsManager(cacheURL: url)
        XCTAssertTrue(manager.unreadableCache)
        XCTAssertTrue(manager.canClearCache)
        await manager.clearCache()
        XCTAssertFalse(manager.canClearCache)
        XCTAssertFalse(manager.unreadableCache)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    func testCacheClearRefusesDirectoryAndSupportsRetry() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let manager = LyricsManager(cacheURL: url)
        await manager.clearCache()
        XCTAssertTrue(manager.cacheClearFailed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        try FileManager.default.removeItem(at: url)
        await manager.clearCache()
        XCTAssertFalse(manager.cacheClearFailed)
    }

    @MainActor
    func testCachedSkipsNeverPublishAnEmptyIntermediateLayout() async throws {
        let name = UUID().uuidString
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            try? FileManager.default.removeItem(at: url)
            defaults.removePersistentDomain(forName: name)
        }
        defaults.set(true, forKey: "media.lyricsEnabled")
        defaults.set("sideBySide", forKey: "media.translationMode")
        let first = MediaPlaybackState(title: "First", artist: "Singer", album: "Test")
        let second = MediaPlaybackState(title: "Second", artist: "Singer", album: "Test")
        let missing = MediaPlaybackState(title: "Missing", artist: "Singer", album: "Test")
        let firstID = TimedLyricLine(time: 1, text: "Una mañana").id
        let entries = [
            first.trackIdentity: CachedLyrics(result: LyricsResult(syncedLyrics: "[00:01]Una mañana", plainLyrics: nil),
                fetchedAt: Date(), translation: CachedTranslation(target: "en", lines: [firstID: "One morning"])),
            second.trackIdentity: CachedLyrics(result: LyricsResult(syncedLyrics: "[00:01]Another song in English", plainLyrics: nil), fetchedAt: Date()),
            missing.trackIdentity: CachedLyrics(result: LyricsResult(syncedLyrics: nil, plainLyrics: nil), fetchedAt: Date())
        ]
        try JSONEncoder().encode(entries).write(to: url)
        let manager = LyricsManager(defaults: defaults, cacheURL: url)
        var updates = [Int]()
        let observer = manager.$lines.dropFirst().sink { updates.append($0.count) }
        defer { observer.cancel() }
        manager.schedule(for: missing)
        XCTAssertFalse(manager.isLoading)
        manager.schedule(for: first)
        XCTAssertTrue(manager.bilingual)
        manager.schedule(for: second)
        XCTAssertFalse(manager.bilingual)
        manager.schedule(for: first)
        XCTAssertEqual(manager.translations[firstID], "One morning")
        XCTAssertEqual(updates, [0, 1, 1, 1])
        XCTAssertFalse(manager.isLoading)
    }
}
