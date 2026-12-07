import AppKit
import XCTest
@testable import Ledge

final class MediaArtworkCacheTests: XCTestCase {
    private func image() -> NSImage { NSImage(size: NSSize(width: 4, height: 4)) }

    func testExactTrackHit() {
        let cache = MediaArtworkCache()
        let cover = image()
        cache.store(cover, title: "Song", artist: "Artist", album: "Album")
        XCTAssertTrue(cache.image(title: "Song", artist: "Artist", album: "Album") === cover)
    }

    func testOtherTrackOnSameAlbumUsesAlbumCover() {
        let cache = MediaArtworkCache()
        let cover = image()
        cache.store(cover, title: "Track 1", artist: "Artist", album: "Album")
        XCTAssertTrue(cache.image(title: "Track 2", artist: "artist", album: "ALBUM") === cover)
    }

    func testNoAlbumMeansNoAlbumFallback() {
        let cache = MediaArtworkCache()
        cache.store(image(), title: "Track 1", artist: "Artist", album: "")
        XCTAssertNil(cache.image(title: "Track 2", artist: "Artist", album: ""))
    }

    func testDifferentAlbumMisses() {
        let cache = MediaArtworkCache()
        cache.store(image(), title: "Song", artist: "Artist", album: "First")
        XCTAssertNil(cache.image(title: "Other", artist: "Artist", album: "Second"))
    }
}
