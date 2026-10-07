import XCTest
@testable import Ledge

final class MediaArtworkBackfillTests: XCTestCase {
    func testMusicBrainzQueryPercentEncodesPlusLiterally() throws {
        let url = try XCTUnwrap(MediaArtworkBackfill.musicBrainzSearchURL(
            artist: "A+B",
            album: "One + One"
        ))
        XCTAssertTrue(url.absoluteString.contains("A%2BB"))
        XCTAssertTrue(url.absoluteString.contains("One%20%2B%20One"))
        XCTAssertFalse(url.absoluteString.contains("A+B"))
    }

    func testMusicBrainzQueryEscapesQuotesAndBackslashesForLucene() throws {
        let url = try XCTUnwrap(MediaArtworkBackfill.musicBrainzSearchURL(
            artist: "The \"Quoted\" Band",
            album: "A\\B"
        ))
        XCTAssertTrue(url.absoluteString.contains("The%20%5C%22Quoted%5C%22%20Band"))
        XCTAssertTrue(url.absoluteString.contains("A%5C%5CB"))
    }

    func testMusicBrainzQueryDoesNotLetAmpersandCreateAnotherParameter() throws {
        let url = try XCTUnwrap(MediaArtworkBackfill.musicBrainzSearchURL(
            artist: "A & B",
            album: "C&D"
        ))
        let query = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery
        )
        XCTAssertTrue(query.contains("A%20%26%20B"))
        XCTAssertTrue(query.contains("C%26D"))
        XCTAssertEqual(query.components(separatedBy: "&").count, 3)
    }

    func testSpotifyDJSegmentsAreRecognised() {
        var dj = MediaPlaybackState(title: "Up next", artist: "DJ X", album: "DJ",
                                    bundleIdentifier: "com.spotify.client", isPlaying: true, elapsed: 2)
        XCTAssertTrue(MediaArtworkBackfill.isSpotifyDJ(dj))
        dj.album = "Icon"
        XCTAssertFalse(MediaArtworkBackfill.isSpotifyDJ(dj))
    }
}
