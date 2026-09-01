import XCTest
@testable import Lunette

/// Cases taken from a real Spotify session captured in Lunette-media.log,
/// where every pause/unpause emitted a contradictory transitional payload.
final class PlaybackStateTests: XCTestCase {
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
}
