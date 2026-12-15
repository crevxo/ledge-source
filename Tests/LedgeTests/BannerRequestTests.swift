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
        XCTAssertNil(BannerRequestWatcher.kind(of: ["Team video call", "Invitation from Sam"]))
        XCTAssertEqual(BannerRequestWatcher.kind(of: ["Aixa Rodriguez", "is calling"]), .call)
    }

    func testAirDropOfferReadsSenderAndFile() {
        let named = BannerRequestWatcher.airDropOffer(["AirDrop", "Aixa Rodriguez would like to share “Portfolio Final.pdf”."])
        XCTAssertEqual(named.sender, "Aixa Rodriguez")
        XCTAssertEqual(named.file, "Portfolio Final.pdf")
        let photo = BannerRequestWatcher.airDropOffer(["AirDrop", "Sam would like to share a photo."])
        XCTAssertEqual(photo.sender, "Sam")
        XCTAssertEqual(photo.file, "a photo")
        let bare = BannerRequestWatcher.airDropOffer(["AirDrop", "From Sam"])
        XCTAssertEqual(bare.sender, "Sam")
        XCTAssertEqual(bare.file, "")
    }
}
