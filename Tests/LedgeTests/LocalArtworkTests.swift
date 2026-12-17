import XCTest
@testable import Ledge

final class LocalArtworkTests: XCTestCase {
    func testFolderFallbackFindsNumberedTracksAndSkipsUnrelatedFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let album = root.appendingPathComponent("Local music/Album", isDirectory: true)
        try fm.createDirectory(at: album, withIntermediateDirectories: true)
        let track = album.appendingPathComponent("15 Dawn + Dusk.MP3")
        try Data().write(to: track)
        for name in ["Dawn + Dusk.jpg", "Dawn + Dusk Remix.mp3", ".Dawn + Dusk.mp3"] {
            try Data().write(to: album.appendingPathComponent(name))
        }
        try fm.createSymbolicLink(at: root.appendingPathComponent("Dawn + Dusk.mp3"), withDestinationURL: track)
        let result = MediaLocalFileArtwork.matchingFiles(in: root, title: "Dawn + Dusk")
        XCTAssertEqual(result.map(\.lastPathComponent), [track.lastPathComponent])
    }
}
