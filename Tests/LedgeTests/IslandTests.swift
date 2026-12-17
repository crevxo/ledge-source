import XCTest
@testable import Ledge

final class IslandTests: XCTestCase {
    func testTrackPillHoldsCompactMusicUntilItsReturnCompletes() {
        XCTAssertTrue(IslandCoordinator.hidesCompactMusic(pillStyle: true, alert: .trackChange, returning: false))
        XCTAssertTrue(IslandCoordinator.hidesCompactMusic(pillStyle: true, alert: nil, returning: true))
        XCTAssertTrue(IslandCoordinator.hidesCompactMusic(pillStyle: true, alert: .hud, returning: true))
        XCTAssertFalse(IslandCoordinator.hidesCompactMusic(pillStyle: true, alert: nil, returning: false))
        XCTAssertFalse(IslandCoordinator.hidesCompactMusic(pillStyle: true, alert: .hud, returning: false))
        XCTAssertFalse(IslandCoordinator.hidesCompactMusic(pillStyle: false, alert: .trackChange, returning: false))
    }

    func testElapsedTimeFormat() {
        XCTAssertEqual(ElapsedTime.format(0), "0:00")
        XCTAssertEqual(ElapsedTime.format(65), "1:05")
        XCTAssertEqual(ElapsedTime.format(3_725), "1:02:05")
        XCTAssertEqual(ElapsedTime.format(-4), "0:00")
    }

    private func transfer(_ name: String, done: Int64, total: Int64, fraction: Double = 0) -> FileTransfer {
        FileTransfer(id: ObjectIdentifier(NSObject()), kind: .download, name: name, fileURL: nil,
                     fractionCompleted: fraction, completedBytes: done, totalBytes: total, secondsRemaining: nil)
    }

    /// A tiny finished file must not make one large download look half done.
    func testTransferProgressIsWeightedBySize() {
        let fraction = TransferMath.fraction([
            transfer("small", done: 1_000, total: 1_000, fraction: 1),
            transfer("large", done: 0, total: 99_000, fraction: 0),
        ])
        XCTAssertEqual(fraction, 0.01, accuracy: 0.0001)
    }

    func testTransferProgressFallsBackToFractionsWithoutSizes() {
        let fraction = TransferMath.fraction([
            transfer("a", done: 0, total: 0, fraction: 0.2),
            transfer("b", done: 0, total: 0, fraction: 0.6),
        ])
        XCTAssertEqual(fraction, 0.4, accuracy: 0.0001)
        XCTAssertEqual(TransferMath.fraction([]), 0)
    }

    func testMixedTransferSizesDoNotHideUnfinishedTransfers() {
        let fraction = TransferMath.fraction([
            transfer("known", done: 100, total: 100, fraction: 1),
            transfer("unknown", done: 0, total: 0, fraction: 0),
        ])
        XCTAssertEqual(fraction, 0.5, accuracy: 0.0001)
    }

    /// With room for one number, show the bud that will run out first.
    func testBluetoothHeadlineUsesLowerBud() {
        XCTAssertEqual(BluetoothBattery(left: 72, right: 40, caseLevel: 90, single: nil).headline, 40)
        XCTAssertEqual(BluetoothBattery(left: nil, right: nil, caseLevel: nil, single: 55).headline, 55)
        XCTAssertNil(BluetoothBattery(left: nil, right: nil, caseLevel: 30, single: nil).headline)
    }

    /// A download outranks music, as on iPhone.
    func testActivityPriorityOrder() {
        let download = IslandActivity.transfers([transfer("f", done: 1, total: 2)])
        let sorted = [IslandActivity.nowPlaying, download].sorted { $0.priority > $1.priority }
        XCTAssertEqual(sorted.map(\.id), [download.id, IslandActivity.nowPlaying.id])
    }

    /// Every presentation that shows content must leave room past the six
    /// point bezel flare, and idle must collapse to the bare cutout.
    func testWingWidthsClearTheFlare() {
        XCTAssertEqual(IslandPresentation.idle.wingWidth, 0)
        let presentations: [IslandPresentation] = [
            .compact(.nowPlaying),
            .alert(.capsLock(true)),
            .alert(.hud),
        ]
        for presentation in presentations {
            XCTAssertGreaterThanOrEqual(presentation.wingWidth,
                                        ClosedMediaWingMetrics.flareInset + ClosedMediaWingMetrics.visibleOuterPadding + 20)
        }
    }
}
