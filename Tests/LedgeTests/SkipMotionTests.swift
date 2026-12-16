import XCTest
@testable import Ledge

final class SkipMotionTests: XCTestCase {
    func testTriangleExchangeAndSettle() {
        let exchange = SkipMotion(phase: 13.0 / 32)
        XCTAssertEqual(exchange.outgoing, 0)
        XCTAssertEqual(exchange.travel, 1)
        XCTAssertEqual(exchange.incoming, 1)
        XCTAssertLessThan(exchange.opacity, 1)
        let peak = SkipMotion(phase: 18.0 / 32)
        XCTAssertEqual(peak.travel, 1.08, accuracy: 0.001)
        let end = SkipMotion(phase: 1)
        XCTAssertEqual(end.travel, 1)
        XCTAssertEqual(end.incoming, 1)
        XCTAssertEqual(end.opacity, 1)
        XCTAssertEqual(end.outgoing, 0)
    }

    func testFadesStayMonotonicAtHighRefreshRates() {
        var previous = SkipMotion(phase: 0)
        XCTAssertEqual(previous.outgoing, 1)
        XCTAssertEqual(previous.incoming, 0)
        XCTAssertEqual(previous.travel, 0)
        for sample in 1...128 {
            let pose = SkipMotion(phase: CGFloat(sample) / 128)
            XCTAssertGreaterThanOrEqual(pose.opacity, previous.opacity)
            XCTAssertLessThanOrEqual(pose.outgoing, previous.outgoing)
            XCTAssertTrue((0...1.08).contains(pose.travel))
            previous = pose
        }
    }
}
