import XCTest
@testable import Ledge

final class PlaybackIndicatorTests: XCTestCase {
    func testWaveformFitsClosedWing() {
        let width = 6 * IslandWaveform.barWidth + 5 * IslandWaveform.spacing
        XCTAssertEqual(IslandWaveform.bars, 6)
        XCTAssertEqual(width, 22, accuracy: 0.001)
        XCTAssertEqual(width, ClosedMediaWingMetrics.waveformWidth, accuracy: 0.001)
    }

    func testBothWaveformsStayWithinTheViewport() {
        for index in 0..<IslandWaveform.bars {
            for sample in 0...120 {
                let level = CGFloat(sample) / 100
                let live = IslandWaveform.height(level: level, index: index, maximum: 12)
                let simulated = IslandWaveform.animatedHeight(index: index, time: Double(sample) / 60, maximum: 12)
                XCTAssertTrue((IslandWaveform.barWidth...12).contains(live))
                XCTAssertTrue((IslandWaveform.barWidth...12).contains(simulated))
            }
        }
    }

    func testSilenceAndPauseProduceRoundDots() {
        for index in 0..<IslandWaveform.bars {
            XCTAssertEqual(IslandWaveform.height(level: 0, index: index, maximum: 12), IslandWaveform.barWidth)
            XCTAssertEqual(IslandWaveform.animatedHeight(index: index, time: nil, maximum: 12), IslandWaveform.barWidth)
        }
    }
}
