import XCTest
@testable import Lunette

final class UpdateManagerTests: XCTestCase {
    func testNormalizesOnlyLeadingVersionPrefix() {
        XCTAssertEqual(UpdateManager.normalizedVersion(" v1.2.3 \n"), "1.2.3")
        XCTAssertEqual(UpdateManager.normalizedVersion("1.2.3"), "1.2.3")
    }

    func testVersionComparisonIsNumeric() {
        XCTAssertEqual(UpdateManager.compareVersions("1.10.0", "1.9.9"), .orderedDescending)
        XCTAssertEqual(UpdateManager.compareVersions("1.2.2", "1.2.10"), .orderedAscending)
    }

    func testVersionPrefixDoesNotCreateFalseUpdate() {
        XCTAssertEqual(UpdateManager.compareVersions("v1.1.3", "1.1.3"), .orderedSame)
    }
}
