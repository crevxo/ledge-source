import XCTest
@testable import Ledge

final class BannerRequestTests: XCTestCase {
    func testActionTitleReadsCustomActions() {
        XCTAssertEqual(BannerRequestWatcher.actionTitle("Name:Accept\nTarget:0x0\nSelector:(null)"), "accept")
        XCTAssertEqual(BannerRequestWatcher.actionTitle("Decline"), "decline")
        XCTAssertEqual(BannerRequestWatcher.actionTitle("AXPress"), "axpress")
    }

    func testKindTakesAirDropAndCallsOnly() {
        XCTAssertEqual(BannerRequestWatcher.kind(of: ["AirDrop", "From Aixa Rodriguez"]), .airDrop)
        XCTAssertEqual(BannerRequestWatcher.kind(of: ["Aixa Rodriguez", "FaceTime Audio"]), .call)
        XCTAssertNil(BannerRequestWatcher.kind(of: ["Team sync", "Invitation from Sam"]))
    }
}
