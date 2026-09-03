import XCTest
@testable import Ledge

final class NotchRenderingTests: XCTestCase {
    func testPhysicalNotchReservesOffscreenRenderMargin() {
        let physical = NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1_440, height: 900),
            notchSize: CGSize(width: 200, height: 32.5),
            hasHardwareNotch: true
        )
        let external = NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1_920, height: 1_080),
            notchSize: CGSize(width: 196, height: 24),
            hasHardwareNotch: false
        )

        XCTAssertEqual(physical.topEdgeRenderMargin, 4)
        XCTAssertEqual(external.topEdgeRenderMargin, 0)
    }

    func testTopFlareRetreatsImmediatelyBelowBezel() {
        let rect = CGRect(x: 0, y: 0, width: 260, height: 32.5)
        let curved = NotchShape(topCornerRadius: 6, bottomCornerRadius: 13).path(in: rect)
        let square = NotchShape(topCornerRadius: 0, bottomCornerRadius: 13).path(in: rect)

        // A square edge still occupies the outer wing immediately below the
        // bezel. The flare touches at y=0, then retreats inward on the very
        // first visible pixel row.
        XCTAssertTrue(square.contains(CGPoint(x: 0.5, y: 0.5)))
        XCTAssertFalse(curved.contains(CGPoint(x: 0.5, y: 0.5)))
        XCTAssertTrue(curved.contains(CGPoint(x: 5, y: 0.5)))
    }

    func testClosedMediaWingInsetsLeaveVisiblePaddingAfterFlare() {
        let artworkWidth = ClosedMediaWingMetrics.artworkOuterInset
            + ClosedMediaWingMetrics.artworkSize
            + ClosedMediaWingMetrics.artworkInnerInset
        let waveformWidth = ClosedMediaWingMetrics.waveformInnerInset
            + ClosedMediaWingMetrics.waveformWidth
            + ClosedMediaWingMetrics.waveformOuterInset

        XCTAssertEqual(artworkWidth, ClosedMediaWingMetrics.width)
        XCTAssertEqual(waveformWidth, ClosedMediaWingMetrics.width)
        XCTAssertGreaterThanOrEqual(
            ClosedMediaWingMetrics.artworkOuterInset - ClosedMediaWingMetrics.flareInset,
            ClosedMediaWingMetrics.visibleOuterPadding
        )
        XCTAssertGreaterThanOrEqual(
            ClosedMediaWingMetrics.waveformOuterInset - ClosedMediaWingMetrics.flareInset,
            ClosedMediaWingMetrics.visibleOuterPadding
        )
    }
}
