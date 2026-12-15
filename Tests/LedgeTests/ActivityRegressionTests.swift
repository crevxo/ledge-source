import XCTest
@testable import Ledge

final class ActivityRegressionTests: XCTestCase {
    func testIncompleteOrCancelledDownloadNeverAnnouncesCompletion() {
        let progress = Progress(totalUnitCount: 10_000)
        progress.completedUnitCount = 9_999
        XCTAssertFalse(TransferMonitor.completed(progress))
        progress.completedUnitCount = 10_000
        XCTAssertTrue(TransferMonitor.completed(progress))
        progress.cancel()
        XCTAssertFalse(TransferMonitor.completed(progress))
    }

    func testUnknownTransferSizeIsNotCompletion() {
        XCTAssertFalse(TransferMonitor.completed(Progress(totalUnitCount: -1)))
    }

    func testPlaybackResponsesBelongToBothTrackAndPlayer() {
        let original = MediaPlaybackState(title: "Song", bundleIdentifier: "com.spotify.client")
        var current = original
        current.elapsed = 12
        XCTAssertTrue(original.matchesSourceAndTrack(current))
        current.bundleIdentifier = "com.apple.Music"
        XCTAssertFalse(original.matchesSourceAndTrack(current))
        current = original
        current.title = "Next"
        XCTAssertFalse(original.matchesSourceAndTrack(current))
        XCTAssertFalse(original.matchesSourceAndTrack(nil))
    }

    func testInvalidTimeDoesNotCrashTimers() {
        for value in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude, -1] {
            XCTAssertEqual(MediaPlaybackState.formatTime(value), "0:00")
            XCTAssertEqual(ElapsedTime.format(value), "0:00")
        }
        XCTAssertEqual(MediaPlaybackState(elapsed: .infinity).extrapolatedElapsed(), 0)
    }

    func testRepeatedLyricTimestampsAreExpandedAndOrdered() {
        let lines = LyricsManager.parse("[00:23.123] [00:04.5] Chorus 🎵\n[00:17]Verse\n[00:62]Invalid")
        XCTAssertEqual(lines.map(\.text), ["Chorus 🎵", "Verse", "Chorus 🎵"])
        XCTAssertEqual(lines.map(\.time), [4.5, 17, 23.123])
    }

    @MainActor
    func testTurningOffLyricsCancelsRapidTrackChanges() async throws {
        let suite = "LedgeTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "media.lyricsEnabled")
        let manager = LyricsManager(defaults: defaults)
        let first = MediaPlaybackState(title: UUID().uuidString)
        manager.schedule(for: first)
        manager.schedule(for: MediaPlaybackState(title: UUID().uuidString))
        manager.schedule(for: first)
        XCTAssertTrue(manager.isLoading)
        manager.lyricsEnabled = false
        await Task.yield()
        XCTAssertFalse(manager.isLoading)
        XCTAssertTrue(manager.lines.isEmpty)
        XCTAssertFalse(defaults.bool(forKey: "media.lyricsEnabled"))
        XCTAssertEqual(manager.status, "Lyrics are off.")
    }

    @MainActor
    func testQueuedAlertRespectsCurrentPreferences() async {
        let settings = SettingsStore.shared
        let saved = (settings.liveActivitiesEnabled, settings.lowBatteryAlerts, settings.batteryLiveActivity)
        defer {
            settings.liveActivitiesEnabled = saved.0
            settings.lowBatteryAlerts = saved.1
            settings.batteryLiveActivity = saved.2
        }
        let low = IslandAlert.battery(.lowBattery(percentage: 8))
        settings.liveActivitiesEnabled = true
        settings.batteryLiveActivity = true
        settings.lowBatteryAlerts = false
        XCTAssertFalse(low.isEnabled(in: settings))
        XCTAssertTrue(IslandAlert.battery(.chargedFull).isEnabled(in: settings))
        settings.lowBatteryAlerts = true
        XCTAssertTrue(low.isEnabled(in: settings))
        settings.liveActivitiesEnabled = false
        XCTAssertFalse(low.isEnabled(in: settings))
        XCTAssertFalse(IslandAlert.hud.isEnabled(in: settings))
    }
}
