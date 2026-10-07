import XCTest
@testable import Ledge

final class LyricsParserTests: XCTestCase {
    func testParsesAndOrdersTimestampedLyrics() {
        let lines = LyricsManager.parse("[01:02.50]Second\n[00:03.1]First\nmetadata")
        XCTAssertEqual(lines.map(\.text), ["First", "Second"])
        XCTAssertEqual(lines[0].time, 3.1, accuracy: 0.001)
        XCTAssertEqual(lines[1].time, 62.5, accuracy: 0.001)
    }

    func testSkipsEmptyAndMalformedLines() {
        let lines = LyricsManager.parse("[00:01.00]   \nnot timed\n[00:02]Visible")
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines.first?.text, "Visible")
    }
}

final class LyricsTitleMatchTests: XCTestCase {
    func testTitlesMatchIgnoringCaseAndPunctuation() {
        XCTAssertEqual(LyricsManager.normalized("pure fantasy."), LyricsManager.normalized("Pure Fantasy"))
        XCTAssertNotEqual(LyricsManager.normalized("pure fantasy"), LyricsManager.normalized("pure fantasy remix"))
    }
}
