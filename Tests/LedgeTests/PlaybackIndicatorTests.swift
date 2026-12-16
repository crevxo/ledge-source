import XCTest
@testable import Ledge

final class PlaybackIndicatorTests: XCTestCase {
    func testWaveformFitsClosedWing() {
        let width = 6 * IslandWaveform.barWidth + 5 * IslandWaveform.spacing
        XCTAssertEqual(IslandWaveform.bars, 6)
        XCTAssertEqual(width, 22, accuracy: 0.001)
        XCTAssertEqual(width, ClosedMediaWingMetrics.waveformWidth, accuracy: 0.001)
    }

    func testSilenceAndPauseProduceRoundDots() {
        for index in 0..<IslandWaveform.bars {
            XCTAssertEqual(IslandWaveform.height(level: 0, index: index, maximum: 12), IslandWaveform.barWidth)
            XCTAssertEqual(IslandWaveform.animatedHeight(index: index, time: nil, maximum: 12), IslandWaveform.barWidth)
        }
    }
}
