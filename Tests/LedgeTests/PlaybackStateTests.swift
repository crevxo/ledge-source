import XCTest
import MediaRemoteAdapter
@testable import Ledge

/// Cases taken from a real Spotify session captured in Ledge-media.log,
/// where every pause/unpause emitted a contradictory transitional payload.
final class PlaybackStateTests: XCTestCase {
    func testSourceFilterAcceptsAnyAppAndMigratesOldValues() {
        let spotifast = MediaSourceFilter(rawValue: "rocks.spotifast.Spotifast")
        XCTAssertTrue(spotifast.allows(bundleIdentifier: "rocks.spotifast.Spotifast"))
        XCTAssertFalse(spotifast.allows(bundleIdentifier: "com.spotify.client"))
        XCTAssertNil(spotifast.scriptPlayer)
        // Values saved when only the three built-ins existed.
        XCTAssertEqual(MediaSourceFilter(rawValue: "spotify"), .spotify)
        XCTAssertEqual(MediaSourceFilter(rawValue: "appleMusic"), .appleMusic)
        XCTAssertEqual(MediaSourceFilter(rawValue: ""), .any)
        XCTAssertNotNil(MediaSourceFilter.spotify.scriptPlayer)
    }

    func testRestrictedSourceRejectsMissingBundleIdentifier() {
        XCTAssertFalse(MediaSourceFilter.spotify.allows(bundleIdentifier: nil))
        XCTAssertFalse(MediaSourceFilter.spotify.allows(bundleIdentifier: "com.apple.Music"))
        XCTAssertTrue(MediaSourceFilter.spotify.allows(bundleIdentifier: "com.spotify.client"))
        XCTAssertTrue(MediaSourceFilter.any.allows(bundleIdentifier: nil))
    }

    private let current = MediaPlaybackState(
        title: "Current", artist: "Artist", album: "Album",
        bundleIdentifier: "com.spotify.client", isPlaying: true, elapsed: 40
    )

    func testGenuinePauseReportsZeroRate() {
        // 15:37:17 — the real pause.
        XCTAssertFalse(MediaPlaybackState.resolvedIsPlaying(flag: false, rate: 0.0))
    }

    func testTransitionalPausedFlagWithRunningRateIsTreatedAsPlaying() {
        // 15:37:10 / :15 / :16 — emitted on every play/pause change. Trusting
        // the flag here leaves the player stuck on "paused" while audio plays.
        XCTAssertTrue(MediaPlaybackState.resolvedIsPlaying(flag: false, rate: 1.0))
    }

    func testPlayingIsUnchangedByRate() {
        XCTAssertTrue(MediaPlaybackState.resolvedIsPlaying(flag: true, rate: 1.0))
        XCTAssertTrue(MediaPlaybackState.resolvedIsPlaying(flag: true, rate: 0.0))
    }

    func testMissingFieldsDefaultToNotPlaying() {
        XCTAssertFalse(MediaPlaybackState.resolvedIsPlaying(flag: nil, rate: nil))
        XCTAssertFalse(MediaPlaybackState.resolvedIsPlaying(flag: nil, rate: 0.0))
    }

    func testNegativeOrReverseRateDoesNotForcePlaying() {
        XCTAssertFalse(MediaPlaybackState.resolvedIsPlaying(flag: false, rate: -1.0))
    }

    func testConfirmedSpotifyTrackBypassesQueueProtection() {
        let candidate = MediaPlaybackState(
            title: "Next", artist: "Artist", album: "Album",
            bundleIdentifier: "com.spotify.client", isPlaying: true, elapsed: 0
        )
        XCTAssertFalse(MusicManager.shouldHoldUnconfirmedSpotifyTrack(
            candidate,
            current: current,
            confirmedIdentity: candidate.trackIdentity,
            confirmedAt: Date()
        ))
    }

    func testUnconfirmedSpotifyZeroPositionStillProtectsAgainstDJQueueBursts() {
        let candidate = MediaPlaybackState(
            title: "Queued", artist: "Artist", album: "Album",
            bundleIdentifier: "com.spotify.client", isPlaying: true, elapsed: 0
        )
        XCTAssertTrue(MusicManager.shouldHoldUnconfirmedSpotifyTrack(
            candidate,
            current: current,
            confirmedIdentity: nil,
            confirmedAt: .distantPast
        ))
    }

    func testAppleMusicTrackIsNeverDelayedBySpotifyQueueProtection() {
        let candidate = MediaPlaybackState(
            title: "Next", artist: "Artist", album: "Album",
            bundleIdentifier: "com.apple.Music", isPlaying: true, elapsed: 0
        )
        XCTAssertFalse(MusicManager.shouldHoldUnconfirmedSpotifyTrack(
            candidate,
            current: current,
            confirmedIdentity: nil,
            confirmedAt: .distantPast
        ))
    }

    func testMetadataOnlyDiffPreservesPositionTimestamp() {
        let sampled = Date(timeIntervalSince1970: 1_000)
        var state = current
        state.timestamp = sampled
        let payload = TrackInfo.Payload(
            timestampEpochMicros: 2_000_000_000,
            shuffleMode: .songs
        )

        let merged = state.merging(payload: payload)

        XCTAssertEqual(merged.elapsed, state.elapsed)
        XCTAssertEqual(merged.timestamp, sampled)
    }
}
