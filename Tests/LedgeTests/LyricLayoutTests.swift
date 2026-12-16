import SwiftUI
import XCTest
@testable import Ledge

final class LyricLayoutTests: XCTestCase {
    @MainActor
    func testLyricHeightIsIndependentOfWidthTextAndPosition() async {
        for width: CGFloat in [120, 185, 300] {
            for text in ["", "A short line", String(repeating: "A very long line ", count: 9)] {
                for progress: CGFloat in [0, 0.5, 1] {
                    let host = NSHostingView(rootView: LyricViewport(text: text, progress: progress)
                        .frame(width: width).fixedSize(horizontal: false, vertical: true))
                    XCTAssertEqual(host.fittingSize, CGSize(width: width, height: LyricLayout.height))
                }
            }
        }
    }

    @MainActor
    func testShortLyricsHaveBalancedVerticalMargins() async throws {
        for text in ["Short", "First line\nSecond line"] {
            let renderer = ImageRenderer(content: LyricViewport(text: text, progress: 0)
                .frame(width: 185).foregroundStyle(.white))
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            let rows = (0..<bitmap.pixelsHigh).filter { y in
                (0..<bitmap.pixelsWide).contains { x in
                    (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1
                }
            }
            let top = try XCTUnwrap(rows.first)
            let bottom = bitmap.pixelsHigh - 1 - (try XCTUnwrap(rows.last))
            XCTAssertLessThanOrEqual(abs(top - bottom), 8)
        }
    }

    @MainActor
    func testTrackInfoStaysCoverHeightWhenLyricsArriveOrDisappear() async {
        var track = MediaPlaybackState(title: "Interlude", artist: "Artist", album: "Album")
        func height(_ lines: [TimedLyricLine]) -> CGFloat {
            let host = NSHostingView(rootView: PlayerTrackInfo(playback: track, lines: lines)
                .frame(width: 180).fixedSize(horizontal: false, vertical: true))
            return host.fittingSize.height
        }

        XCTAssertEqual(height([]), LyricLayout.coverSize)
        let lines = [TimedLyricLine(time: 20, text: "Short"),
                     TimedLyricLine(time: 25, text: String(repeating: "Long line ", count: 8))]
        for position in [0.0, 21, 27] {
            track.elapsed = position
            XCTAssertEqual(height(lines), LyricLayout.coverSize)
        }
        XCTAssertEqual(height([]), LyricLayout.coverSize)
        track.artist = ""
        track.album = ""
        XCTAssertEqual(height(lines), LyricLayout.coverSize)
        XCTAssertEqual(height([]), LyricLayout.coverSize)
    }

    func testReducedMotionPagesLongLyricsWithoutScrollingShortLines() {
        let height = LyricLayout.height
        XCTAssertEqual(LyricLayout.scrollDistance(textHeight: 20, progress: 1, reduceMotion: false), 0)
        XCTAssertEqual(LyricLayout.scrollDistance(textHeight: height + 30, progress: 0.4, reduceMotion: false), 12)
        XCTAssertEqual(LyricLayout.scrollDistance(textHeight: height + 30, progress: 0.4, reduceMotion: true), 0)
        XCTAssertEqual(LyricLayout.scrollDistance(textHeight: height + 30, progress: 0.6, reduceMotion: true), 30)
        XCTAssertEqual(LyricLayout.scrollDistance(textHeight: height + 100, progress: 1, reduceMotion: true), 100)
    }

    func testLongLineScrollFollowsPlaybackWithTimeToReadBothEnds() {
        XCTAssertEqual(LyricLayout.progress(elapsed: 0.3, duration: 4), 0)
        XCTAssertEqual(LyricLayout.progress(elapsed: 2, duration: 4), 0.5, accuracy: 0.001)
        XCTAssertEqual(LyricLayout.progress(elapsed: 3.9, duration: 4), 1)
        XCTAssertEqual(LyricLayout.progress(elapsed: -1, duration: 4), 0)
        XCTAssertEqual(LyricLayout.progress(elapsed: 10, duration: 0), 0)
    }
}
